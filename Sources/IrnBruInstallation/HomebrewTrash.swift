import Darwin
import Foundation

public enum HomebrewTrash {
    public static func move(for uid: uid_t, expectedInode: UInt64) throws {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16384)
        let home = try buffer.withUnsafeMutableBufferPointer { bytes -> String in
            guard uid != 0, getpwuid_r(uid, &record, bytes.baseAddress!, bytes.count, &result) == 0,
                  result != nil, let directory = record.pw_dir else {
                throw InstallError.message("Could not identify the requesting user’s Trash.")
            }
            return String(cString: directory)
        }
        try move(parent: "/opt", home: home, uid: uid, expectedInode: expectedInode)
    }

    static func move(parent: String, home: String, uid: uid_t, expectedInode: UInt64) throws {
        let flags = O_SEARCH | O_NOFOLLOW_ANY | O_CLOEXEC
        let opt = open(parent, flags)
        guard opt >= 0 else { throw InstallError.message("Could not open /opt.") }
        defer { close(opt) }
        var info = stat()
        guard fstat(opt, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o022 == 0,
              fstatat(opt, "homebrew", &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_ino == expectedInode,
              info.st_uid == uid || info.st_uid == 0 else {
            throw InstallError.message("The Homebrew directory changed or belongs to another user.")
        }
        let brew = openat(opt, "homebrew/bin/brew", O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard brew >= 0 else { throw InstallError.message("Could not verify Homebrew.") }
        defer { close(brew) }
        guard fstat(brew, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == uid else {
            throw InstallError.message("The Homebrew installation belongs to another user.")
        }

        let trash = open(home + "/.Trash", flags)
        guard trash >= 0 else { throw InstallError.message("Could not open your Trash.") }
        defer { close(trash) }
        guard fstat(trash, &info) == 0, info.st_uid == uid else {
            throw InstallError.message("Could not verify your Trash.")
        }
        // Never overwrite an older installation or fall back to copy-and-delete.
        for name in ["homebrew", "homebrew " + UUID().uuidString] {
            if renameatx_np(opt, "homebrew", trash, name, UInt32(RENAME_EXCL)) == 0 { return }
            if errno != EEXIST { break }
        }
        throw InstallError.message(String(cString: strerror(errno)))
    }
}
