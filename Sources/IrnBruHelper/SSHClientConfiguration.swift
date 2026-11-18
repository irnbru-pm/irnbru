import Foundation
import Darwin
import IrnBruAuthorization

/// Routing only: the socket still enforces each key's Authorization Gate.
enum SSHClientConfiguration {
    static let block = Data("""
    # BEGIN IrnBru SSH Agent
    IdentityAgent "~/.local/share/irnbru/ssh-agent.sock"
    # END IrnBru SSH Agent

    """.utf8)

    static func contents(_ original: Data, enabled: Bool) throws -> Data {
        let legacyBlock = Data(String(decoding: block, as: UTF8.self)
            .replacingOccurrences(of: ".local/share/irnbru/", with: ".local/share/automic-vault5/").utf8)
        let matched = [block, legacyBlock].first { original.starts(with: $0) }
        let remainder = matched.map { Data(original.dropFirst($0.count)) } ?? original
        for marker in ["# BEGIN IrnBru SSH Agent", "# END IrnBru SSH Agent"] {
            guard remainder.range(of: Data(marker.utf8)) == nil else {
                throw AuthorizationFailure("The IrnBru block in ~/.ssh/config was edited or moved. Restore or remove it before changing the agent setting.")
            }
        }
        return enabled ? block + remainder : remainder
    }

    static func update(enabled: Bool, directory: String = NSHomeDirectory() + "/.ssh", commit: () throws -> Void) throws {
        if mkdir(directory, 0o700) != 0 && errno != EEXIST { throw AuthorizationFailure("Cannot create ~/.ssh.") }
        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw AuthorizationFailure("Cannot safely open ~/.ssh.") }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
            throw AuthorizationFailure("~/.ssh must be owned by you and not writable by others.")
        }
        let lock = openat(dir, ".irnbru-config.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw AuthorizationFailure("Cannot lock SSH configuration.") }
        defer { close(lock) }
        guard fstat(lock, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & 0o077 == 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw AuthorizationFailure("SSH configuration is busy or its lock is unsafe.")
        }
        defer { flock(lock, LOCK_UN) }
        func read() throws -> Data? {
            let fd = openat(dir, "config", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            if fd < 0 && errno == ENOENT { return nil }
            guard fd >= 0 else { throw AuthorizationFailure("Cannot safely read ~/.ssh/config; symbolic links are not supported.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
                  info.st_mode & 0o022 == 0, info.st_size <= 1024 * 1024 else { throw AuthorizationFailure("SSH configuration has unsafe ownership, permissions, or size.") }
            let data = try handle.read(upToCount: 1024 * 1024 + 1) ?? Data()
            guard data.count <= 1024 * 1024 else { throw AuthorizationFailure("SSH configuration is too large.") }
            return data
        }
        func write(_ data: Data, name: String) throws {
            let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw AuthorizationFailure("Cannot write SSH configuration.") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
        }
        func replace(_ data: Data?, expected: Data?) throws {
            let temporary = ".irnbru-config." + UUID().uuidString
            defer { unlinkat(dir, temporary, 0) }
            if let data { try write(data, name: temporary) }
            guard try read() == expected else { throw AuthorizationFailure("SSH configuration changed; try again. Its backup is in ~/.ssh.") }
            // Editors do not share our lock. The exact backup protects their previous
            // bytes; a same-user editor can still race the final atomic rename.
            let result = data == nil ? unlinkat(dir, "config", 0) : renameat(dir, temporary, dir, "config")
            guard result == 0 else { throw AuthorizationFailure("Cannot replace SSH configuration.") }
            _ = fsync(dir)
        }
        let original = try read()
        let updated = try contents(original ?? Data(), enabled: enabled)
        guard updated.count <= 1024 * 1024 else { throw AuthorizationFailure("SSH configuration is too large.") }
        guard updated != (original ?? Data()) else { try commit(); return }
        if let original { try write(original, name: ".config.irnbru-backup." + UUID().uuidString) }
        try replace(updated, expected: original)
        do { try commit() }
        catch {
            do { try replace(original, expected: updated) }
            catch { throw AuthorizationFailure("Saving the agent setting failed and SSH configuration could not be restored. Review ~/.ssh/config and its IrnBru backup.") }
            throw error
        }
    }
}
