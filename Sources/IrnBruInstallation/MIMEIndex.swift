import Darwin
import Foundation

enum MIMEIndex {
    static let archive = ".irnbru-mime-index"
    static let pending = ".irnbru-mime-next"
    static let directory = "share/mime"
    static let filenames: Set<String> = [
        "XMLnamespaces", "aliases", "generic-icons", "globs", "globs2", "icons", "magic",
        "mime.cache", "subclasses", "treemagic", "types", "version"
    ]

    static func target(_ name: String) -> String { "../../" + archive + "/" + name }

    static func reserves(_ path: String) -> Bool {
        path.hasPrefix(directory + "/") && !path.hasPrefix(directory + "/packages/")
    }

    static func validType(_ type: String) -> Bool {
        let parts = type.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
                    "!#$&^_.+-".utf8.contains($0)
            }
        }
    }

    static func output(_ path: String) -> Bool {
        if filenames.contains(path) { return true }
        let parts = path.components(separatedBy: "/")
        return parts.count == 2 && parts[0] != "packages" && !filenames.contains(parts[0]) &&
            parts.allSatisfy(PreparedGeneration.component) && parts[1].hasSuffix(".xml") && validType(path)
    }

    static func decode(_ data: Data) throws -> [String: Data] {
        if data.isEmpty { return [:] }
        guard data.count <= SharedIndex.limit else { throw BottlePlan.invalid() }
        let files = try PropertyListDecoder().decode([String: Data].self, from: data)
        guard files.count <= 4096, files.keys.allSatisfy(output), let cache = files["mime.cache"],
              cache.count >= 40, cache.prefix(2).elementsEqual([0, 1]) else { throw BottlePlan.invalid() }
        let canonical = files.keys.map { $0.lowercased() }
        let top = exports(files)
        guard Set(canonical).count == files.count, Set(top.map { $0.lowercased() }).count == top.count else {
            throw BottlePlan.invalid()
        }
        return files
    }

    static func exports(_ files: [String: Data]) -> Set<String> {
        Set(files.keys.map { String($0.split(separator: "/")[0]) })
    }
}

extension InstallationStore {
    func collectMIMEIndex(in scratch: String, fd: Int32) throws -> Data {
        var files: [String: Data] = [:]
        var remaining = SharedIndex.limit
        func read(_ name: String, at parent: Int32, path: String) throws {
            guard MIMEIndex.output(path), files.count < 4096 else { throw BottlePlan.invalid() }
            let bytes = try treeRead(name, parent: parent, size: nil, mode: nil, limit: remaining)
            remaining -= bytes.count
            files[path] = bytes
        }
        let manager = FileManager.default
        for name in try manager.contentsOfDirectory(atPath: scratch) where name != "packages" {
            if MIMEIndex.filenames.contains(name) {
                try read(name, at: fd, path: name)
            } else {
                guard PreparedGeneration.component(name) else { throw BottlePlan.invalid() }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw Self.failure() }
                defer { close(child) }
                for leaf in try manager.contentsOfDirectory(atPath: scratch + "/" + name) {
                    try read(leaf, at: child, path: name + "/" + leaf)
                }
            }
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(files)
        _ = try MIMEIndex.decode(bytes)
        _ = try mimePublicationLinks(next: MIMEIndex.exports(files))
        return bytes
    }

    // Check all destinations before the activation journal commits. Also used on replay.
    func mimePublicationLinks(next: Set<String>) throws -> (installed: Set<String>, linked: Set<String>) {
        let fd = openat(root, MIMEIndex.archive, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        let installed: Set<String>
        if fd < 0 {
            guard errno == ENOENT else { throw Self.failure() }
            installed = []
        } else {
            defer { close(fd) }
            try validateDirectory(fd)
            installed = Set(try FileManager.default.contentsOfDirectory(atPath: base.path + "/" + MIMEIndex.archive))
            guard !installed.isEmpty else { throw BottlePlan.invalid() }
        }
        var linked = Set<String>()
        for name in installed.union(next) {
            guard MIMEIndex.filenames.contains(name) || (name != "packages" && PreparedGeneration.component(name)) else {
                throw BottlePlan.invalid()
            }
            if let link = try publicLink(MIMEIndex.directory + "/" + name) {
                guard link == MIMEIndex.target(name) else { throw BottlePlan.invalid() }
                linked.insert(name)
            }
        }
        return (installed, linked)
    }

    func publishMIMEIndex(_ bytes: Data) throws {
        let files = try MIMEIndex.decode(bytes)
        let next = MIMEIndex.exports(files)
        let (installed, linked) = try mimePublicationLinks(next: next)
        func discard(_ name: String) throws {
            let fd = openat(root, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd < 0 {
                guard errno == ENOENT else { throw Self.failure() }
                return
            }
            defer { close(fd) }
            try validateDirectory(fd)
            try FileManager.default.removeItem(atPath: base.path + "/" + name)
        }
        func unlinkStale() throws {
            for stale in linked.subtracting(next).sorted() {
                try replacePublicLink(MIMEIndex.directory + "/" + stale, target: nil)
            }
        }
        try discard(MIMEIndex.pending)
        if files.isEmpty {
            try unlinkStale()
            try discard(MIMEIndex.archive)
        } else {
            let fd = try directory(MIMEIndex.pending, at: root)
            defer { close(fd) }
            for (path, data) in files {
                let parts = path.components(separatedBy: "/")
                let parent = try treeParent(parts, root: fd, create: true, protected: true)
                defer { close(parent) }
                try treeWrite(parts.last!, parent: parent, bytes: data, mode: 0o444)
            }
            for name in next.sorted() {
                if !MIMEIndex.filenames.contains(name) {
                    let child = try treeParent([name, "unused"], root: fd, create: false, protected: true)
                    defer { close(child) }
                    guard fsync(child) == 0 else { throw Self.failure() }
                }
            }
            guard fsync(fd) == 0 else { throw Self.failure() }
            try unlinkStale()
            for name in next.subtracting(linked).sorted() {
                try replacePublicLink(MIMEIndex.directory + "/" + name, target: MIMEIndex.target(name))
            }
            let flags = installed.isEmpty ? RENAME_EXCL : RENAME_SWAP
            guard renameatx_np(root, MIMEIndex.pending, root, MIMEIndex.archive, UInt32(flags)) == 0,
                  fsync(root) == 0 else { throw Self.failure() }
            try discard(MIMEIndex.pending)
        }
        guard fsync(root) == 0 else { throw Self.failure() }
    }
}
