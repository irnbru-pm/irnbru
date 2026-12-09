import Darwin
import Foundation

enum ProtectedLauncher {
    static func isInstalledTool(_ path: String, formula: String, executable: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let parts = url.pathComponents
        let package = parts.count == 8 && parts[1...4].elementsEqual(["opt", "bru", "pkg", formula])
            && parts[6] == "bin" && parts[7] == executable
        return (package || path == "/opt/bru/bin/" + executable) && accepts(url)
    }

    static func key(for path: String) -> String {
        "bru-path:" + path
    }

    // Walk from / using pinned directories. Each component must be root-owned,
    // free of extended ACLs, and writable only by root.
    static func accepts(_ url: URL) -> Bool {
        guard url.path.hasPrefix("/opt/bru/") else { return false }
        let components = url.pathComponents.dropFirst()
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        for index in components.indices {
            let name = components[index]
            guard name != ".", name != ".." else { return false }
            let last = index == components.index(before: components.endIndex)
            let next = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (last ? 0 : O_DIRECTORY))
            guard next >= 0 else { return false }
            close(fd)
            fd = next
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
                  hasNoACL(fd) else { return false }
            if last {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o111 != 0 else { return false }
            }
        }
        return true
    }

    private static func hasNoACL(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == -1 && errno == EINVAL
    }
}
