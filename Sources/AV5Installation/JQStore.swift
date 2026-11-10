import Foundation
import Darwin

extension InstallationStore {
    public func jqState() throws -> InstallationState {
        try locked {
            let tree = try directory("bottles", at: root); defer { close(tree) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            let installed = try jqActive(bin).map { digest in
                let manifest = try jqManifest(digest, tree: tree)
                return Catalog(digest: digest, version: manifest.version, size: manifest.files.reduce(0) { $0 + $1.size })
            }
            return InstallationState(installed: installed, candidate: JQCatalog.candidate)
        }
    }
    public func installJQ(source: URL, manifest: Data, candidate: String) throws -> String {
        guard candidate == JQCatalog.digest else { throw InstallError.message("jq candidate changed; refresh before installing.") }
        return try installJQ(source: source, data: manifest, digest: JQCatalog.digest)
    }
    // Internal digest injection permits isolated filesystem tests, never IPC callers.
    func installJQ(source: URL, data: Data, digest: String) throws -> String {
        let manifest = try TreeManifest.decode(data, digest: digest, entryPoint: "jq")
        return try locked {
            let tree = try directory("bottles", at: root); defer { close(tree) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            guard try jqActive(bin) == nil else { throw InstallError.message("jq is already installed. Updates and removal are disabled.") }
            var info = stat()
            if fstatat(tree, digest, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard try jqManifest(digest, tree: tree) == manifest else { throw InstallError.message("Retained jq generation differs from the candidate.") }
            } else {
                guard errno == ENOENT else { throw Self.failure() }
                let stage = ".jq-stage-" + UUID().uuidString
                guard mkdirat(tree, stage, 0o700) == 0 else { throw Self.failure() }
                let destination = openat(tree, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard destination >= 0 else { throw Self.failure() }; defer { close(destination) }
                let sourceFD = open(source.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard sourceFD >= 0 else { throw Self.failure() }; defer { close(sourceFD) }
                for file in manifest.files {
                    let parts = file.path.split(separator: "/").map(String.init)
                    let input = try treeParent(parts, root: sourceFD, create: false, protected: false)
                    defer { close(input) }
                    let bytes = try treeRead(parts.last!, parent: input, size: file.size, mode: nil)
                    guard TreeManifest.hash(bytes) == file.digest else { throw InstallError.message("jq payload failed integrity verification: \(file.path)") }
                    let output = try treeParent(parts, root: destination, create: true, protected: true)
                    defer { close(output) }
                    try treeWrite(parts.last!, parent: output, bytes: bytes, mode: file.executable ? 0o555 : 0o444)
                }
                try treeWrite("receipt.json", parent: destination, bytes: data, mode: 0o444)
                guard fchmod(destination, 0o755) == 0, fsync(destination) == 0,
                      renameat(tree, stage, tree, digest) == 0 else { throw Self.failure() }
                _ = fsync(tree)
            }
            guard try jqActive(bin) == nil else { throw InstallError.message("jq command changed during publication.") }
            // Initial publication only. symlinkat never replaces an existing command.
            guard symlinkat("../bottles/\(digest)/jq", bin, "jq") == 0 else { throw Self.failure() }
            _ = fsync(bin)
            return "Installed · \(manifest.version)"
        }
    }
    private func jqActive(_ bin: Int32) throws -> String? {
        var info = stat()
        if fstatat(bin, "jq", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return nil
        }
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.message("Unmanaged jq command.") }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = readlinkat(bin, "jq", &bytes, bytes.count)
        guard count > 0, count < bytes.count else { throw Self.failure() }
        let link = String(decoding: bytes.prefix(count), as: UTF8.self)
        let digest = String(link.dropFirst("../bottles/".count).dropLast(3))
        guard Catalog.validDigest(digest), link == "../bottles/\(digest)/jq" else { throw InstallError.message("Unmanaged jq command link.") }
        return digest
    }
    private func jqManifest(_ digest: String, tree: Int32) throws -> TreeManifest {
        let generation = openat(tree, digest, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard generation >= 0 else { throw Self.failure() }; defer { close(generation) }
        try validateDirectory(generation)
        let data = try treeRead("receipt.json", parent: generation, size: nil, mode: 0o444)
        let manifest = try TreeManifest.decode(data, digest: digest, entryPoint: "jq")
        for file in manifest.files {
            let parts = file.path.split(separator: "/").map(String.init)
            let parent = try treeParent(parts, root: generation, create: false, protected: true)
            defer { close(parent) }
            let bytes = try treeRead(parts.last!, parent: parent, size: file.size, mode: file.executable ? 0o555 : 0o444)
            guard TreeManifest.hash(bytes) == file.digest else { throw InstallError.message("jq generation integrity failed.") }
        }
        return manifest
    }
}
