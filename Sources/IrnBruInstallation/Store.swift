import Foundation
import Darwin

// All mutations are serialized by the daemon. The process-wide flock also excludes
// a second daemon generation; directory descriptors prevent symlink redirection.
public final class InstallationStore {
    let root: Int32
    let base: URL
    let owner: uid_t
    private let catalog: Catalog
    private let verify: (URL) throws -> Void

    public convenience init(catalog: Catalog) throws {
        guard geteuid() == 0 else { throw InstallError.message("Installer must run as root.") }
        try self.init(base: URL(fileURLWithPath: "/opt/bru"), owner: 0, catalog: catalog,
                      verify: Catalog.verifySignature)
    }

    // Internal initializer for unprivileged filesystem tests; never exposed over IPC.
    init(base: URL, owner: uid_t, catalog: Catalog, verify: @escaping (URL) throws -> Void, create: Bool = true) throws {
        self.base = base; self.owner = owner; self.catalog = catalog
        self.verify = verify
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw InstallError.message("Cannot open installation root.") }
        do {
            for component in base.pathComponents.dropFirst() {
                if create && mkdirat(parent, component, 0o755) != 0 && errno != EEXIST { throw Self.failure() }
                let next = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw InstallError.message("Cannot open ancestor \(component) in \(base.path): \(String(cString: strerror(errno)))") }
                close(parent); parent = next
                var info = stat()
                guard fstat(parent, &info) == 0,
                      (info.st_uid == 0 || info.st_uid == owner), info.st_mode & 0o022 == 0, Self.hasNoACL(parent) else {
                    throw InstallError.message("Installation ancestor is writable by another user.")
                }
            }
            root = parent
        } catch { close(parent); throw error }
    }
    deinit { close(root) }

    public func status() throws -> String {
        if let installed = try state().installed { return "Installed · \(installed.version)" }
        return "Not installed"
    }
    public func state() throws -> InstallationState {
        try locked {
            let gh = try packageDirectory("gh"); defer { close(gh) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            let directory = try activeGHDirectory(bin)
            let installed = try directory.map { try installedCatalog($0, at: gh) }
            var state = InstallationState(installed: installed, candidate: catalog)
            if let directory {
                state.installedDirectory = base.appendingPathComponent("pkg/gh/" + directory).path
                var info = stat()
                if fstatat(gh, directory, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                    state.installedAt = Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec))
                }
            }
            return state
        }
    }
    // Inspection never creates files, requests privileges, or trusts a caller's path.
    public static func validateManagedExecutable(_ path: String) throws {
        let prefix = "/opt/bru/pkg/gh/"
        guard path.hasPrefix(prefix), path.hasSuffix("/gh") else { throw InstallError.message("Not a managed gh Target.") }
        let directory = String(path.dropFirst(prefix.count).dropLast(3))
        guard PreparedGeneration.component(directory) else { throw InstallError.message("Invalid managed generation path.") }
        let store = try InstallationStore(base: URL(fileURLWithPath: "/opt/bru"), owner: 0,
            catalog: .current, verify: Catalog.verifySignature, create: false)
        let gh = try store.packageDirectory("gh", create: false)
        guard gh >= 0 else { throw Self.failure() }; defer { close(gh) }
        guard try store.publicLink("bin/gh") == "../pkg/gh/" + directory + "/gh" else {
            throw InstallError.message("The active GitHub CLI changed.")
        }
        try store.validateDirectory(gh)
        let generation = try store.treeParent([directory, "gh"], root: gh, create: false, protected: true)
        defer { close(generation) }
        let file = openat(generation, "gh", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw Self.failure() }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o7777 == 0o555, info.st_nlink == 1, Self.hasNoACL(file) else {
            throw InstallError.message("Unsafe installed gh executable.")
        }
    }
    public static func validateCLIExecutable(_ path: String) throws {
        let store = try InstallationStore(base: URL(fileURLWithPath: "/opt/bru"), owner: 0,
            catalog: .current, verify: Catalog.verifySignature, create: false)
        try store.validateRunner(at: path)
    }

    func validateRunner(at path: String) throws {
        if path == base.path + "/bin/bru" { return try validatePublicCLI() }
        let prefix = base.path + "/pkg/bru/", suffix = "/bru"
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { throw InstallError.message("Not an installed bru runner.") }
        let digest = String(path.dropFirst(prefix.count).dropLast(suffix.count))
        try validateCLIExecutable(digest: digest)
    }
    // Live signature and execution identity are checked separately by the helper.
    func validateCLIExecutable(digest: String) throws {
        guard Catalog.validDigest(digest) else { throw InstallError.message("Invalid bru generation digest.") }
        let parent = try packageDirectory("bru", create: false)
        defer { close(parent) }
        let generation = openat(parent, digest, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard generation >= 0 else { throw Self.failure() }
        defer { close(generation) }
        try validateDirectory(generation)
        let file = openat(generation, "bru", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw Self.failure() }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_uid == owner, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o777 == 0o555, info.st_nlink == 1, info.st_size > 0,
              info.st_size <= 64 * 1024 * 1024, Self.hasNoACL(file) else { throw InstallError.message("Unsafe bru executable.") }
        let data = try FileHandle(fileDescriptor: file, closeOnDealloc: false).read(upToCount: 64 * 1024 * 1024 + 1) ?? Data()
        guard data.count == info.st_size, TreeManifest.hash(data) == digest else { throw InstallError.message("bru generation bytes changed.") }
    }
    func activeGHDirectory(_ bin: Int32) throws -> String? {
        var info = stat()
        if fstatat(bin, "gh", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return nil
        }
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.message("Unsafe managed command.") }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = readlinkat(bin, "gh", &bytes, bytes.count)
        guard count > 0, count < bytes.count else { throw InstallError.message("Invalid managed command link.") }
        let target = String(decoding: bytes.prefix(count), as: UTF8.self)
        let directory = String(target.dropFirst("../pkg/gh/".count).dropLast(3))
        guard PreparedGeneration.component(directory), target == "../pkg/gh/\(directory)/gh" else { throw InstallError.message("Unexpected managed command target.") }
        return directory
    }
    func installedCatalog(_ directory: String, at gh: Int32) throws -> Catalog {
        let generation = openat(gh, directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard generation >= 0 else { throw Self.failure() }; defer { close(generation) }
        try validateDirectory(generation)
        let receipt = openat(generation, "receipt.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        let installed: Catalog
        if receipt < 0 {
            guard errno == ENOENT, directory == Catalog.legacy.digest else { throw InstallError.message("Missing protected generation receipt.") }
            installed = .legacy
        } else {
            defer { close(receipt) }
            var info = stat()
            guard fstat(receipt, &info) == 0, info.st_uid == owner, info.st_mode & S_IFMT == S_IFREG,
                info.st_mode & 0o777 == 0o444, info.st_nlink == 1, info.st_size > 0, info.st_size <= 4096,
                Self.hasNoACL(receipt) else { throw InstallError.message("Unsafe generation receipt.") }
            let data = try FileHandle(fileDescriptor: receipt, closeOnDealloc: false).readToEnd() ?? Data()
            let record = try JSONDecoder().decode(GenerationReceipt.self, from: data)
            guard record.format == 1, record.catalog.matchesInstallDirectory(directory), record.catalog.size > 0,
                  record.catalog.size <= 128 * 1024 * 1024, !record.catalog.version.isEmpty,
                  record.catalog.version.utf8.count <= 64,
                  !record.catalog.version.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw InstallError.message("Invalid generation receipt.")
            }
            installed = record.catalog
        }
        try validateGeneration(generation, directory: directory, catalog: installed)
        return installed
    }
    public func install(_ data: Data, digest: String) throws -> String {
        try publish(data, digest: digest, replacing: nil, isRunning: { _ in false })
    }
    public func update(_ data: Data, digest: String, replacing previous: String, isRunning: (String) throws -> Bool) throws -> String {
        guard Catalog.validDigest(previous), previous != digest else { throw InstallError.message("Invalid or unchanged update selection.") }
        return try publish(data, digest: digest, replacing: previous, isRunning: isRunning)
    }
    private func publish(_ data: Data, digest: String, replacing previous: String?, isRunning: (String) throws -> Bool) throws -> String {
        try catalog.validate(data, requestedDigest: digest)
        return try locked {
            let gh = try packageDirectory("gh")
            defer { close(gh) }
            let bin = try directory("bin", at: root)
            defer { close(bin) }
            let active = try activeGHDirectory(bin)
            let installed = try active.map { try installedCatalog($0, at: gh) }
            guard installed?.digest == previous, owner != 0 || installed.map({ ManagedPackage.gh.canReplace($0, with: catalog) }) ?? true else { throw InstallError.message("The managed command changed; refresh before retrying.") }
            if let active {
                guard try !isRunning(base.appendingPathComponent("pkg/gh/" + active).path) else { throw InstallError.message("Update deferred while GitHub CLI is running.") }
            }
            let directory = try selectInstallDirectory(version: catalog.version) { candidate in
                guard try installDirectoryExists(candidate, in: gh) else { return nil }
                return try installedCatalog(candidate, at: gh) == catalog
            }
            func activate() throws -> String {
                if let active {
                    guard try !isRunning(base.appendingPathComponent("pkg/gh/" + active).path) else { throw InstallError.message("Update deferred while GitHub CLI is running.") }
                }
                guard try activeGHDirectory(bin) == active else { throw InstallError.message("The managed command changed during preparation.") }
                let target = "../pkg/gh/\(directory)/gh"
                if previous == nil {
                    guard symlinkat(target, bin, "gh") == 0 else { throw Self.failure() }
                } else {
                    let next = ".gh-next-" + UUID().uuidString
                    guard symlinkat(target, bin, next) == 0 else { throw Self.failure() }
                    defer { _ = unlinkat(bin, next, 0) }
                    guard renameat(bin, next, bin, "gh") == 0 else { throw Self.failure() }
                }
                _ = fsync(bin)
                return "Installed · \(catalog.version)"
            }
            if try installDirectoryExists(directory, in: gh) {
                return try activate()
            }
            let stage = ".stage-" + UUID().uuidString
            guard mkdirat(gh, stage, 0o700) == 0 else { throw Self.failure() }
            let stageFD = openat(gh, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard stageFD >= 0 else { throw Self.failure() }
            var published = false
            defer {
                if !published {
                    _ = unlinkat(stageFD, "receipt.json", 0)
                    _ = unlinkat(gh, "\(stage)/gh", 0)
                    _ = unlinkat(gh, stage, AT_REMOVEDIR)
                }
                close(stageFD)
            }
            let file = openat(stageFD, "gh", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw Self.failure() }
            do {
                try data.withUnsafeBytes { bytes in
                    var offset = 0
                    while offset < bytes.count {
                        let count = write(file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw Self.failure() }
                        offset += count
                    }
                }
                guard fsync(file) == 0 else { throw Self.failure() }
                try verify(base.appendingPathComponent("pkg/gh/\(stage)/gh"))
                guard fchmod(file, 0o555) == 0, fchmod(stageFD, 0o755) == 0 else { throw Self.failure() }
                close(file)
            } catch { close(file); throw error }
            let receipt = openat(stageFD, "receipt.json", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard receipt >= 0 else { throw Self.failure() }
            do {
                let data = try JSONEncoder().encode(GenerationReceipt(catalog: catalog))
                try FileHandle(fileDescriptor: receipt, closeOnDealloc: false).write(contentsOf: data)
                guard fchmod(receipt, 0o444) == 0, fsync(receipt) == 0, fsync(stageFD) == 0 else { throw Self.failure() }
                close(receipt)
            } catch { close(receipt); throw error }
            guard renameat(gh, stage, gh, directory) == 0 else { throw Self.failure() }
            published = true
            _ = fsync(gh)
            return try activate()
        }
    }

    public func remove(digest: String) throws -> String {
        throw InstallError.message("This legacy removal operation is disabled; use reviewed link removal. Installed package files are kept for running processes.")
    }

    private func validateGeneration(_ fd: Int32, directory: String, catalog: Catalog) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_mode & 0o022 == 0, Self.hasNoACL(fd) else {
            throw InstallError.message("Unsafe installed generation.")
        }
        let file = openat(fd, "gh", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard file >= 0 else { throw Self.failure() }
        defer { close(file) }
        guard fstat(file, &info) == 0, info.st_uid == owner,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o777 == 0o555,
              info.st_nlink == 1, info.st_size == catalog.size, Self.hasNoACL(file) else {
            throw InstallError.message("Unsafe installed executable.")
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: false)
        let data = try handle.readToEnd() ?? Data()
        try catalog.validate(data, requestedDigest: catalog.digest)
        try verify(base.appendingPathComponent("pkg/gh/\(directory)/gh"))
    }

    // Walk each protected component separately; O_NOFOLLOW on a slash-separated
    // path would protect only its final component.
    func packageDirectory(_ name: String, create: Bool = true) throws -> Int32 {
        try treeParent(["pkg", name, "entry"], root: root, create: create, protected: true)
    }

    func locked<T>(name: String = ".installer-lock", _ action: () throws -> T) throws -> T {
        let fd = openat(root, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, Self.hasNoACL(fd), flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw InstallError.message("Installer is busy or its lock is unsafe.")
        }
        defer { _ = flock(fd, LOCK_UN) }
        try recoverBottles()
        try recoverRemoval()
        try recoverCleanup()
        return try action()
    }
    func validateDirectory(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o022 == 0, Self.hasNoACL(fd) else { throw InstallError.message("Unsafe installation directory.") }
    }
    func directory(_ name: String, at parent: Int32) throws -> Int32 {
        if mkdirat(parent, name, 0o755) != 0 && errno != EEXIST { throw Self.failure() }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_mode & 0o022 == 0, Self.hasNoACL(fd) else {
            close(fd); throw InstallError.message("Unsafe installation directory.")
        }
        return fd
    }
    static func hasNoACL(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == -1 && errno == EINVAL
    }
    static func failure() -> InstallError { .message(String(cString: strerror(errno))) }
}
