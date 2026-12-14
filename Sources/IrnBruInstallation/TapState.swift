import Darwin
import Foundation

extension BottlePlan {
    // SandboxedFormula validates that var contains only directories under this store name.
    var tapStateDirectories: [String: [String]] {
        var result: [String: [String]] = [:]
        for item in generations where item.identity.recipe == "homebrew-formula-v1" {
            let prefix = "var/" + item.identity.name
            for entry in item.manifest.entries where entry.path == prefix || entry.path.hasPrefix(prefix + "/") {
                result[item.identity.name, default: []].append(entry.path)
            }
        }
        return result
    }
}

extension InstallationStore {
    // Initialize once. Never descend into user-owned state during upgrades or recovery.
    func installTapState(_ plan: BottlePlan, user: uid_t, publish: Bool) throws {
        for (store, paths) in plan.tapStateDirectories {
            guard let parent = try configurationParent(["var", store], create: publish) else { continue }
            defer { close(parent) }
            var info = stat()
            if fstatat(parent, store, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR else { throw InstallError.message("Expected runtime directory for " + store) }
                continue
            }
            guard errno == ENOENT else { throw Self.failure() }
            guard publish else { continue }

            // A private, installer-owned parent prevents access until the entire
            // directory skeleton has been handed off to the approving user.
            let temporary = ".state-" + UUID().uuidString
            guard mkdirat(parent, temporary, 0o700) == 0 else { throw Self.failure() }
            let staging = try directory(temporary, at: parent)
            defer { close(staging); unlinkat(parent, temporary, AT_REMOVEDIR) }
            for path in paths.sorted(by: >) {
                let parts = path.components(separatedBy: "/").dropFirst()
                let fd = try treeParent(Array(parts) + [""], root: staging, create: true, protected: true)
                defer { close(fd) }
                guard fchmod(fd, 0o700) == 0, fchown(fd, user, gid_t.max) == 0 else { throw Self.failure() }
            }
            guard renameatx_np(staging, store, parent, store, UInt32(RENAME_EXCL)) == 0 else { throw Self.failure() }
        }
    }
}
