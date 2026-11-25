import Darwin
import Foundation

extension InstallationStore {
    /// The worker keeps its lock through approval and publication. Take it first
    /// so it can still acquire the installer lock to finish an approved job.
    public static func whenPackageWorkFinishes(connected: () -> Bool, _ retire: () throws -> Void) throws {
        let workers = try InstallationStore(base: URL(fileURLWithPath: "/private/var/lib/irnbru"), owner: 0,
                                           catalog: .current, verify: Catalog.verifySignature)
        let publisher = try InstallationStore(catalog: .current)
        try workers.withRetirementLock(".worker-lock", connected: connected) {
            try publisher.withRetirementLock(".installer-lock", connected: connected, retire)
        }
    }

    func withRetirementLock(_ name: String, connected: () -> Bool, _ action: () throws -> Void) throws {
        let fd = openat(root, name, O_RDONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner, info.st_nlink == 1,
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o7777 == 0o600, Self.hasNoACL(fd) else {
            throw InstallError.message("Unsafe installer update lock.")
        }
        while connected() {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                guard connected() else { break }
                return try action()
            }
            guard errno == EINTR || errno == EWOULDBLOCK else { throw Self.failure() }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw InstallError.message("Installer update canceled.")
    }
}
