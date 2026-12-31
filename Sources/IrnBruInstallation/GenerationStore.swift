import Foundation
import Darwin
import CryptoKit
import Synchronization

extension InstallationStore {
    // Select under the store lock. A sealed directory is reusable only for the same receipt.
    func selectInstallDirectory(version: String, inspect: (String) throws -> Bool?) throws -> String {
        guard PreparedGeneration.component(version) else { throw BottlePlan.invalid() }
        for revision in 1...10_000 {
            let directory = revision == 1 ? version : "\(version)_\(revision)"
            guard PreparedGeneration.component(directory) else { throw BottlePlan.invalid() }
            if try inspect(directory) != false { return directory }
        }
        throw InstallError.message("No install revision is available for \(version).")
    }

    func installDirectoryExists(_ directory: String, in rack: Int32) throws -> Bool {
        var info = stat()
        if fstatat(rack, directory, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { throw BottlePlan.invalid() }
            return true
        }
        guard errno == ENOENT else { throw Self.failure() }
        return false
    }

    func selectBottleDirectories(_ plan: BottlePlan) throws -> BottlePlan {
        guard plan.generations.contains(where: { $0.identity.usesInstallRevision }) else { return plan }
        let packages = try directory("pkg", at: root)
        defer { close(packages) }
        let manifests = try plan.generations.map { item -> Data in
            guard item.identity.usesInstallRevision else { return item.data }
            guard item.manifest.installDirectory == nil else { throw BottlePlan.invalid() }
            let rack = openat(packages, item.identity.name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if rack < 0 && errno != ENOENT { throw Self.failure() }
            defer { if rack >= 0 { close(rack) } }
            if rack >= 0 { try validateDirectory(rack) }
            // Add the installer-selected path without discarding unrecognized receipt fields.
            guard var receipt = try JSONSerialization.jsonObject(with: item.data) as? [String: Any] else { throw BottlePlan.invalid() }
            func encoded(_ directory: String) throws -> Data {
                if item.identity.isVersioned && directory == item.identity.version { return item.data }
                receipt["installDirectory"] = directory
                return try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
            }
            func matches(_ candidate: String) throws -> Bool? {
                guard rack >= 0 else { return nil }
                let fd = openat(rack, candidate, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if fd < 0 && errno == ENOENT { return nil }
                guard fd >= 0 else { throw Self.failure() }
                defer { close(fd) }
                try validateDirectory(fd)
                let existing = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                return try PreparedGeneration.reusableReceipt(existing, for: encoded(candidate))
            }
            // Cleanup can leave a hole before the active revision. A retained
            // worker receipt has no staged files to copy into that hole.
            if item.identity.isVersioned, let link = try publicLink("opt/" + item.identity.name),
               let active = link.components(separatedBy: "/").last,
               PreparedGeneration.isInstallDirectory(active, version: item.identity.version),
               try matches(active) == true {
                return try encoded(active)
            }
            return try encoded(selectInstallDirectory(version: item.identity.version, inspect: matches))
        }
        return try BottlePlan(requested: plan.requested, manifests: manifests, upgrading: plan.upgrading)
    }

    // Keep one parent per tree for adjacent siblings only. A miss walks every
    // component with the original no-follow and ownership checks. Each pass
    // starts fresh, including the verification after the journal commit.
    private struct GenerationParent: ~Copyable {
        private var path: ArraySlice<String> = []
        private var fd: Int32 = -1
        let root: Int32
        let protected: Bool

        init(root: Int32, protected: Bool) {
            self.root = root
            self.protected = protected
        }

        mutating func parent(of parts: [String], in store: InstallationStore) throws -> Int32 {
            let next = parts.dropLast()
            if fd < 0 || !path.elementsEqual(next, by: { $0.utf8.elementsEqual($1.utf8) }) {
                let opened = try store.treeParent(parts, root: root, create: false, protected: protected)
                if fd >= 0 { close(fd) }
                fd = opened
                path = next
            }
            return fd
        }

        deinit {
            if fd >= 0 { close(fd) }
        }
    }

    // Internal preparation/publication primitive, deliberately absent from IPC.
    // Enabling it requires independently authenticated preparation and Approval.
    func sealPreparedGeneration(source: URL, manifest data: Data) throws -> (directory: URL, receipt: Data) {
        let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
        return try locked {
            let packages = try directory("pkg", at: root); defer { close(packages) }
            let rack = try directory(identity.name, at: packages); defer { close(rack) }
            let generation = try manifest.directory
            let result = base.appendingPathComponent("pkg/\(identity.name)/\(generation)", isDirectory: true)
            var info = stat()
            if fstatat(rack, generation, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                let existing = openat(rack, generation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard existing >= 0 else { throw Self.failure() }; defer { close(existing) }
                let receipt = try treeRead(".irnbru-receipt.json", parent: existing, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                guard try PreparedGeneration.reusableReceipt(receipt, for: data) else {
                    throw InstallError.message("\(identity.name) \(identity.version) already has different prepared contents; same-version replacement is unsupported.")
                }
                try verifyPreparedGeneration(existing, data: receipt, manifest: manifest)
                return (result, receipt)
            }
            guard errno == ENOENT else { throw Self.failure() }
            let stage = ".generation-" + UUID().uuidString
            guard mkdirat(rack, stage, 0o700) == 0 else { throw Self.failure() }
            let output = openat(rack, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard output >= 0 else { throw Self.failure() }
            var published = false
            defer { if !published { _ = fchmod(output, 0o700) }; close(output) }
            let filesystem = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard filesystem >= 0 else { throw Self.failure() }; defer { close(filesystem) }
            // Every source ancestor is no-follow, not merely the generation leaf.
            let input = try treeParent(Array(source.pathComponents.dropFirst()) + ["unused"], root: filesystem, create: false, protected: false)
            defer { close(input) }
            var sourceParent = GenerationParent(root: input, protected: false)
            var destinationParent = GenerationParent(root: output, protected: true)
            var remaining = manifest.entries.sorted(by: { $0.path < $1.path })[...]
            while let entry = remaining.popFirst() {
                let parts = entry.path.components(separatedBy: "/"), name = parts.last!
                let from = try sourceParent.parent(of: parts, in: self)
                let to = try destinationParent.parent(of: parts, in: self)
                switch entry.kind {
                case "directory":
                    let sourceDirectory = openat(from, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard sourceDirectory >= 0 else { throw Self.failure() }; close(sourceDirectory)
                    let directory = try directory(name, at: to); close(directory)
                case "file":
                    // Borrow both parent descriptors only until the synchronous join.
                    // Never cross a directory boundary or reorder links and directories.
                    var files = [(entry, name)]
                    while files.count < 4, let next = remaining.first, next.kind == "file" {
                        let path = next.path.components(separatedBy: "/")
                        guard path.dropLast().elementsEqual(parts.dropLast(), by: { $0.utf8.elementsEqual($1.utf8) }) else { break }
                        files.append((remaining.removeFirst(), path.last!))
                    }
                    try Self.sealFiles(files, owner: owner, source: from, destination: to)
                case "symlink":
                    guard try generationLink(name, parent: from, protected: false) == entry.target else { throw InstallError.message("Prepared symlink changed.") }
                    guard symlinkat(entry.target!, to, name) == 0 else { throw Self.failure() }
                default: throw InstallError.message("Unsupported generation entry.")
                }
            }
            try treeWrite(".irnbru-receipt.json", parent: output, bytes: data, mode: 0o444)
            for entry in manifest.entries where entry.kind == "directory" {
                let parts = entry.path.components(separatedBy: "/") + ["unused"]
                let directory = try treeParent(parts, root: output, create: false, protected: true)
                defer { close(directory) }
                guard fsync(directory) == 0 else { throw Self.failure() }
            }
            guard fchmod(output, 0o755) == 0, fsync(output) == 0,
                  renameat(rack, stage, rack, generation) == 0 else { throw Self.failure() }
            published = true
            guard fsync(rack) == 0 else { throw Self.failure() }
            return (result, data)
        }
    }
    func verifyPreparedGeneration(_ root: Int32, data: Data, manifest: PreparedGeneration) throws {
        try validateDirectory(root)
        let receipt = try treeRead(".irnbru-receipt.json", parent: root, size: data.count, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
        guard receipt == data else { throw InstallError.message("Installed generation receipt changed.") }
        let identity = try manifest.descriptor()
        let isSoftnet = identity.recipe == "homebrew-formula-v1" && identity.name == "formula.openai.tools.softnet"
        var parents = GenerationParent(root: root, protected: true)
        for entry in manifest.entries {
            let parts = entry.path.components(separatedBy: "/"), name = parts.last!
            let parent = try parents.parent(of: parts, in: self)
            switch entry.kind {
            case "file":
                // An administrator may have enabled setuid for Tart networking.
                // Accept it only on the installed helper. Sealing never grants or copies it.
                try Self.verifyGenerationFile(owner: owner, entry, name: name, source: parent, destination: nil,
                                         allowSetUID: isSoftnet && entry.path == "bin/softnet")
            case "directory":
                let directory = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard directory >= 0 else { throw Self.failure() }; defer { close(directory) }
                try validateDirectory(directory)
            case "symlink":
                guard try generationLink(name, parent: parent, protected: true) == entry.target else { throw InstallError.message("Installed generation link changed.") }
            default: throw InstallError.message("Invalid installed generation.")
            }
        }
    }
    private static func sealFiles(_ files: [(PreparedGeneration.Entry, String)], owner: uid_t,
                                  source: Int32, destination: Int32) throws {
        let failure = Mutex<(Int, Error)?>(nil)
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            let (entry, name) = files[index]
            do {
                try verifyGenerationFile(owner: owner, entry, name: name, source: source, destination: destination)
            } catch {
                failure.withLock { if index < ($0?.0 ?? Int.max) { $0 = (index, error) } }
            }
        }
        if let error = failure.withLock({ $0?.1 }) { throw error }
    }

    // Hash exactly the bytes copied into the private stage, or re-read the sealed file.
    private static func verifyGenerationFile(owner: uid_t, _ entry: PreparedGeneration.Entry, name: String, source: Int32, destination: Int32?, allowSetUID: Bool = false) throws {
        let (input, length) = try Self.openTreeFile(owner: owner, name, parent: source, size: entry.size!,
                                              mode: destination == nil ? entry.sealedMode : nil, allowSetUID: allowSetUID)
        var output: FileHandle?
        if let destination {
            let fd = openat(destination, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Self.failure() }
            output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        var verified = false
        defer {
            if !verified, output != nil, let destination { _ = unlinkat(destination, name, 0) }
        }
        guard try Self.treeDigest(input, length: length, copyingTo: output) == entry.digest else {
            throw InstallError.message("Generation file changed: " + entry.path)
        }
        if let output {
            guard fchmod(output.fileDescriptor, entry.sealedMode) == 0 else { throw Self.failure() }
            try output.synchronize()
        }
        verified = true
    }
    static func treeDigest(_ input: FileHandle, length: Int, copyingTo output: FileHandle? = nil) throws -> String {
        var digest = SHA256(), remaining = length
        while let chunk = try input.read(upToCount: min(1 << 20, remaining + 1)), !chunk.isEmpty {
            guard chunk.count <= remaining else { throw InstallError.message("File grew during verification.") }
            digest.update(data: chunk)
            try output?.write(contentsOf: chunk)
            remaining -= chunk.count
        }
        guard remaining == 0 else { throw InstallError.message("File changed during verification.") }
        let digits = Array("0123456789abcdef".utf8)
        var hex = [UInt8]()
        hex.reserveCapacity(64)
        for byte in digest.finalize() {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 15)])
        }
        return String(decoding: hex, as: UTF8.self)
    }
    private func generationLink(_ name: String, parent: Int32, protected: Bool) throws -> String {
        var info = stat(), bytes = [UInt8](repeating: 0, count: 1025)
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFLNK,
              !protected || info.st_uid == owner else { throw InstallError.message("Unsafe generation symlink.") }
        let count = readlinkat(parent, name, &bytes, bytes.count)
        guard count > 0, count < bytes.count, let target = String(bytes: bytes.prefix(count), encoding: .utf8) else { throw Self.failure() }
        return target
    }
}
