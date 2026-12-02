import Darwin
import Foundation
import CProcessInfo

// The sealed keg retains the shipped default for comparison on the next upgrade.
struct BottleConfiguration {
    let source: [String]
    let kind: String
    let digest: String?
    let target: String?
    let owner: String
    let size: Int?
    let executable: Bool

    func matches(_ other: Self) -> Bool {
        kind == other.kind && digest == other.digest && target == other.target
    }
}

extension BottlePlan {
    static func configuration(for generations: [Generation], validateReferences: Bool = true) throws -> [String: BottleConfiguration] {
        var files: [String: BottleConfiguration] = [:]
        var provided: [String: Set<String>] = [:]
        var spellings: [String: String] = [:]
        for item in generations {
            let manifest = item.manifest, name = item.identity.name
            let entries = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.path, $0) })
            let generation = try manifest.directory
            let prefix = entries["etc"] != nil ? "etc/" : "etc.example/"
            var available = Set<String>()
            for dependency in item.identity.dependencies { available.formUnion(provided[dependency.name] ?? []) }
            var references = Set<String>()
            for entry in manifest.entries {
                var resolved: String?
                if entry.kind == "symlink" {
                    resolved = try manifest.resolve(entry.path, paths: entries, name: name)
                    if let resolved, resolved.hasPrefix("/opt/bru/etc/") {
                        references.insert(String(resolved.dropFirst("/opt/bru/".count)))
                    }
                }
                guard entry.path.hasPrefix(prefix) else { continue }
                let path = "etc/" + entry.path.dropFirst(prefix.count)
                let canonical = path.precomposedStringWithCanonicalMapping.lowercased()
                if let prior = spellings.updateValue(path, forKey: canonical), prior != path { throw invalid() }
                var target: String?
                if let resolved {
                    if resolved.hasPrefix("/opt/bru/etc/") { target = resolved }
                    else if resolved.hasPrefix(prefix) { target = "/opt/bru/etc/" + resolved.dropFirst(prefix.count) }
                    else { target = "/opt/bru/pkg/\(name)/\(generation)/" + resolved }
                }
                let file = BottleConfiguration(source: ["pkg", name, generation] + entry.path.components(separatedBy: "/"),
                    kind: entry.kind, digest: entry.digest, target: target, owner: name, size: entry.size, executable: entry.executable == true)
                // Older receipts can include a staged copy of a dependency's configuration.
                if let existing = files[path] {
                    guard existing.matches(file) || (available.contains(path) && file.kind == "file" && existing.kind == "file") else {
                        throw InstallError.message("Conflicting supplied configuration at /opt/bru/\(path).")
                    }
                } else { files[path] = file }
                available.insert(path)
            }
            if validateReferences, let missing = references.subtracting(available).sorted().first {
                throw InstallError.message("\(name) references missing dependency configuration /opt/bru/\(missing).")
            }
            provided[name] = available
        }
        if validateReferences {
            for file in files.values where file.target != nil {
                var next = file.target, visited = Set<String>()
                while let target = next, target.hasPrefix("/opt/bru/etc/") {
                    let path = String(target.dropFirst("/opt/bru/".count))
                    guard visited.insert(path).inserted, visited.count <= 40, let destination = files[path] else { throw invalid() }
                    next = destination.target
                }
            }
        }
        return files
    }
}

extension InstallationStore {
    private func configurationParent(_ parts: [String], create: Bool) throws -> Int32? {
        if create { return try treeParent(parts, root: root, create: true, protected: true) }
        var fd = dup(root)
        guard fd >= 0 else { throw Self.failure() }
        do {
            for part in parts.dropLast() {
                let next = openat(fd, part, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
                if next < 0 && errno == ENOENT { close(fd); return nil }
                guard next >= 0 else { throw Self.failure() }
                close(fd); fd = next
                try validateDirectory(fd)
            }
            return fd
        } catch { close(fd); throw error }
    }

    private func configValue(_ name: String, parent: Int32) throws -> String? {
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return nil
        }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            let fd = openat(parent, name, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure() }; defer { close(fd) }
            try validateDirectory(fd)
            return "directory"
        case S_IFREG:
            return TreeManifest.hash(try treeRead(name, parent: parent, size: nil, mode: nil, limit: Int(IRNBRU_MAX_BOTTLE_FILE_BYTES)))
        case S_IFLNK:
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = readlinkat(parent, name, &buffer, buffer.count)
            guard count > 0, count < buffer.count, let target = String(bytes: buffer.prefix(count), encoding: .utf8) else { throw Self.failure() }
            return "link:" + target
        default: throw InstallError.message("Unsupported configuration file: \(name)")
        }
    }

    func installConfiguration(_ plan: BottlePlan, previous: [BottlePlan.Generation], publish: Bool) throws {
        let old = try BottlePlan.configuration(for: previous, validateReferences: false)
        for (path, file) in plan.configuration.sorted(by: { $0.key < $1.key }) {
            let parts = path.components(separatedBy: "/")
            guard let parent = try configurationParent(parts, create: publish) else { continue }
            defer { close(parent) }
            let name = parts.last!
            let live = try configValue(name, parent: parent)
            if file.kind == "directory" {
                guard live == nil || live == "directory" else { throw InstallError.message("Expected configuration directory: \(path)") }
                if publish && live == nil { close(try directory(name, at: parent)) }
                continue
            }
            let desired = file.target.map { "link:" + $0 } ?? file.digest!
            if live == desired { continue }
            let prior = old[path]
            let original = prior?.target.map { "link:" + $0 } ?? prior?.digest
            let destination = live == nil || (prior?.owner == file.owner && live == original) ? name : name + ".default"
            if destination != name {
                guard plan.configuration[path + ".default"] == nil else { throw InstallError.message("Conflicting configuration default at \(path).default") }
                let existing = try configValue(destination, parent: parent)
                if existing == desired { continue }
                guard existing != "directory" else { throw InstallError.message("Expected configuration file: \(path).default") }
            }
            guard publish else { continue }
            let temporary = ".bru-config-" + UUID().uuidString
            defer { _ = unlinkat(parent, temporary, 0) }
            if let target = file.target {
                guard symlinkat(target, parent, temporary) == 0 else { throw Self.failure() }
            } else {
                let source = try treeParent(file.source, root: root, create: false, protected: true)
                defer { close(source) }
                let bytes = try treeRead(file.source.last!, parent: source, size: file.size, mode: nil)
                guard TreeManifest.hash(bytes) == file.digest else { throw BottlePlan.invalid() }
                try treeWrite(temporary, parent: parent, bytes: bytes, mode: file.executable ? 0o755 : 0o644)
            }
            guard renameat(parent, temporary, parent, destination) == 0, fsync(parent) == 0 else { throw Self.failure() }
        }
    }
}
