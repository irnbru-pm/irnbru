import Darwin

extension InstallationStore {
    enum PythonAliasState: String { case absent, managed, unmanaged }

    // A private hard link to the symlink itself distinguishes our alias even
    // from a user-created symlink with exactly the same target.
    private static let pythonAliasMarker = ".bru-python-alias"

    func pythonAliasState() throws -> PythonAliasState {
        let bin = try directory("bin", at: root); defer { close(bin) }
        var alias = stat(), marker = stat()
        if fstatat(bin, "python", &alias, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }
            return .absent
        }
        if fstatat(root, Self.pythonAliasMarker, &marker, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }
            return .unmanaged
        }
        return marker.st_mode & S_IFMT == S_IFLNK && alias.st_dev == marker.st_dev && alias.st_ino == marker.st_ino ? .managed : .unmanaged
    }

    func publishPythonAlias(_ enabled: Bool) throws {
        let bin = try directory("bin", at: root); defer { close(bin) }
        let state = try pythonAliasState()
        if enabled {
            guard state == .absent else { return }
            if symlinkat("python3", root, Self.pythonAliasMarker) != 0 {
                guard errno == EEXIST, try publicLink(Self.pythonAliasMarker) == "python3" else { throw Self.failure() }
            }
            guard fsync(root) == 0 else { throw Self.failure() }
            if linkat(root, Self.pythonAliasMarker, bin, "python", 0) != 0 && errno != EEXIST { throw Self.failure() }
        } else {
            if state == .managed && unlinkat(bin, "python", 0) != 0 { throw Self.failure() }
            guard fsync(bin) == 0 else { throw Self.failure() }
            if unlinkat(root, Self.pythonAliasMarker, 0) != 0 && errno != ENOENT { throw Self.failure() }
            guard fsync(root) == 0 else { throw Self.failure() }
        }
        guard fsync(bin) == 0 else { throw Self.failure() }
    }
}
