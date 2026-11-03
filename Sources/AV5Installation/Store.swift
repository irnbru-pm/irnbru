import Foundation
import Darwin

// All mutations are serialized by the daemon. The process-wide flock also excludes
// a second daemon generation; directory descriptors prevent symlink redirection.
public final class InstallationStore {
    private let root: Int32
    private let base: URL
    private let owner: uid_t
    private let catalog: Catalog
    private let verify: (URL) throws -> Void

    public convenience init(catalog: Catalog) throws {
        guard geteuid() == 0 else { throw InstallError.message("Installer must run as root.") }
        try self.init(base: URL(fileURLWithPath: "/opt/av/av5"), owner: 0, catalog: catalog,
                      verify: Catalog.verifySignature)
    }

    // Internal initializer for unprivileged filesystem tests; never exposed over IPC.
    init(base: URL, owner: uid_t, catalog: Catalog, verify: @escaping (URL) throws -> Void) throws {
        self.base = base; self.owner = owner; self.catalog = catalog
        self.verify = verify
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw InstallError.message("Cannot open installation root.") }
        do {
            for component in base.pathComponents.dropFirst() {
                if mkdirat(parent, component, 0o755) != 0 && errno != EEXIST { throw Self.failure() }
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
        try locked {
            let gh = try directory("gh", at: root)
            defer { close(gh) }
            let bin = try directory("bin", at: root)
            defer { close(bin) }
            let generation = openat(gh, catalog.digest, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if generation < 0 {
                guard errno == ENOENT else { throw Self.failure() }
                return "Not installed"
            }
            defer { close(generation) }
            try validateGeneration(generation)
            var commandInfo = stat()
            if fstatat(bin, "gh", &commandInfo, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw Self.failure() }
                return "Not installed" // A verified generation can be published on retry.
            }
            guard commandInfo.st_uid == owner, commandInfo.st_mode & S_IFMT == S_IFLNK else {
                throw InstallError.message("Unsafe managed command.")
            }
            let command = base.appendingPathComponent("bin/gh").path
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: command)
            guard target == "../gh/\(catalog.digest)/gh" else {
                throw InstallError.message("The managed command points to an unexpected generation.")
            }
            return "Installed · \(catalog.version)"
        }
    }

    public func install(_ data: Data, digest: String) throws -> String {
        try catalog.validate(data, requestedDigest: digest)
        return try locked {
            let gh = try directory("gh", at: root)
            defer { close(gh) }
            let bin = try directory("bin", at: root)
            defer { close(bin) }
            var existing = stat()
            guard fstatat(bin, "gh", &existing, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT else {
                throw InstallError.message("The managed gh command already exists; refusing replacement.")
            }
            if fstatat(gh, digest, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
                let generation = openat(gh, digest, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard generation >= 0 else { throw Self.failure() }
                defer { close(generation) }
                try validateGeneration(generation)
                guard symlinkat("../gh/\(digest)/gh", bin, "gh") == 0 else { throw Self.failure() }
                return "Installed · \(catalog.version)"
            }
            guard errno == ENOENT else { throw Self.failure() }
            let stage = ".stage-" + UUID().uuidString
            guard mkdirat(gh, stage, 0o700) == 0 else { throw Self.failure() }
            let stageFD = openat(gh, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard stageFD >= 0 else { throw Self.failure() }
            var published = false
            defer {
                close(stageFD)
                if !published {
                    _ = unlinkat(gh, "\(stage)/gh", 0)
                    _ = unlinkat(gh, stage, AT_REMOVEDIR)
                }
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
                try verify(base.appendingPathComponent("gh/\(stage)/gh"))
                guard fchmod(file, 0o555) == 0, fchmod(stageFD, 0o755) == 0 else { throw Self.failure() }
                close(file)
            } catch { close(file); throw error }
            guard renameat(gh, stage, gh, digest) == 0 else { throw Self.failure() }
            published = true
            let target = "../gh/\(digest)/gh"
            guard symlinkat(target, bin, "gh") == 0 else {
                // Preserve published executable files: direct execution may already
                // have begun. A retry validates and publishes this exact generation.
                throw Self.failure()
            }
            _ = fsync(gh); _ = fsync(bin)
            return "Installed · \(catalog.version)"
        }
    }

    public func remove(digest: String) throws -> String {
        throw InstallError.message("Removal is disabled pending race-free running-tool enforcement.")
    }

    private func validateGeneration(_ fd: Int32) throws {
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
        try verify(base.appendingPathComponent("gh/\(catalog.digest)/gh"))
    }

    private func locked<T>(_ action: () throws -> T) throws -> T {
        let fd = openat(root, ".installer-lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o077 == 0, Self.hasNoACL(fd), flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw InstallError.message("Installer is busy or its lock is unsafe.")
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try action()
    }
    private func directory(_ name: String, at parent: Int32) throws -> Int32 {
        if mkdirat(parent, name, 0o755) != 0 && errno != EEXIST { throw Self.failure() }
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_mode & 0o022 == 0, Self.hasNoACL(fd) else {
            close(fd); throw InstallError.message("Unsafe installation directory.")
        }
        return fd
    }
    private static func hasNoACL(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == -1 && errno == EINVAL
    }
    private static func failure() -> InstallError { .message(String(cString: strerror(errno))) }
}
