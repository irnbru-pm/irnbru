import Foundation
import Darwin

extension InstallationStore {
    public func bottleInventory() throws -> Data {
        try locked {
            try recoverBottles()
            let opt = try directory("opt", at: root); defer { close(opt) }
            let paths = try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("opt").path)
            var packages: [[String: String]] = []
            for name in paths.sorted() {
                guard BottlePlan.validName(name), let link = try publicLink("opt/" + name) else { throw BottlePlan.invalid() }
                let parts = link.components(separatedBy: "/")
                guard parts.count == 4, parts[0] == "..", parts[1] == "pkg", parts[2] == name,
                      Catalog.validDigest(parts[3]) else { throw BottlePlan.invalid() }
                let parent = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true); defer { close(parent) }
                let data = try treeRead(".irnbru-receipt.json", parent: parent, size: nil, mode: 0o444, limit: 8 * 1024 * 1024)
                let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
                guard manifest.generation == parts[3], identity.name == name else { throw BottlePlan.invalid() }
                packages.append(["name": name, "version": identity.version, "path": "/opt/bru/pkg/" + name + "/" + parts[3]])
            }
            return try JSONSerialization.data(withJSONObject: ["packages": packages], options: [.sortedKeys])
        }
    }
    private struct Activation: Codable {
        let format: Int
        let manifests: [Data]
        let requested: String
        let links: [String: String]
    }
    // A snapshot binds all relevant links. Existing links are reusable only when
    // they already select the same immutable generation; initial installs never replace.
    public func bottleState(for plan: BottlePlan) throws -> String {
        try locked {
            try recoverBottles()
            return try bottleSnapshot(plan)
        }
    }
    private func bottleSnapshot(_ plan: BottlePlan) throws -> String {
        var snapshot: [String: String] = [:]
        for (path, target) in plan.links {
            let existing = try publicLink(path)
            guard existing == nil || existing == target else { throw InstallError.message("Installation conflicts with /opt/bru/\(path). Updates are not enabled.") }
            snapshot[path] = existing ?? "absent"
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return TreeManifest.hash(try encoder.encode(snapshot))
    }
    public func publishBottle(_ plan: BottlePlan, source: URL, expectedState: String, connected: () -> Bool) throws -> String {
        guard connected() else { throw InstallError.message("Installation requester disconnected.") }
        // No links change during sealing. Retained generations are safe if later
        // checks fail; activation checks every dependency receipt again under lock.
        for item in plan.generations {
            guard connected() else { throw InstallError.message("Installation requester disconnected.") }
            _ = try sealPreparedGeneration(source: source.appendingPathComponent("pkg/\(item.identity.name)/\(item.manifest.generation)"), manifest: item.data)
        }
        return try locked {
            try recoverBottles()
            guard connected(), try bottleSnapshot(plan) == expectedState else { throw InstallError.message("Installation state changed; approval expired.") }
            try verifyBottleGenerations(plan)
            let record = Activation(format: 1, manifests: plan.generations.map(\.data), requested: plan.requested, links: plan.links)
            let data = try JSONEncoder().encode(record)
            // Durable approval commit point. Recovery only rolls this exact plan forward.
            guard connected() else { throw InstallError.message("Installation approval was withdrawn before activation.") }
            let temporary = ".bottle-approval-" + UUID().uuidString
            try treeWrite(temporary, parent: root, bytes: data, mode: 0o400)
            guard renameat(root, temporary, root, ".bottle-activation.json") == 0,
                  fsync(root) == 0 else { throw Self.failure() }
            try recoverBottles()
            return "Installed \(plan.requested) and its protected dependency generations."
        }
    }
    private func verifyBottleGenerations(_ plan: BottlePlan) throws {
        for item in plan.generations {
            let parts = ["pkg", item.identity.name, item.manifest.generation, "unused"]
            let fd = try treeParent(parts, root: root, create: false, protected: true); defer { close(fd) }
            try verifyPreparedGeneration(fd, data: item.data, manifest: item.manifest)
        }
    }
    private func recoverBottles() throws {
        var info = stat()
        guard fstatat(root, ".bottle-activation.json", &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            guard errno == ENOENT else { throw Self.failure() }; return
        }
        let data = try treeRead(".bottle-activation.json", parent: root, size: nil, mode: 0o400, limit: 64 * 1024 * 1024)
        let journal = try JSONDecoder().decode(Activation.self, from: data)
        let plan = try BottlePlan(requested: journal.requested, manifests: journal.manifests)
        guard journal.format == 1, journal.links == plan.links else { throw BottlePlan.invalid() }
        try verifyBottleGenerations(plan)
        _ = try bottleSnapshot(plan)
        for (path, target) in plan.links.sorted(by: { $0.key < $1.key }) {
            let parts = path.components(separatedBy: "/")
            let parent = try treeParent(parts, root: root, create: true, protected: true); defer { close(parent) }
            if try publicLink(path) == nil {
                guard symlinkat(target, parent, parts.last!) == 0 else { throw Self.failure() }
            }
            guard fsync(parent) == 0 else { throw Self.failure() }
        }
        guard unlinkat(root, ".bottle-activation.json", 0) == 0, fsync(root) == 0 else { throw Self.failure() }
    }
    private func publicLink(_ path: String) throws -> String? {
        let parts = path.components(separatedBy: "/")
        var parent = dup(root)
        guard parent >= 0 else { throw Self.failure() }; defer { close(parent) }
        for part in parts.dropLast() {
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 { guard errno == ENOENT else { throw InstallError.message("Unsafe public package directory.") }; return nil }
            close(parent); parent = next; try validateDirectory(parent)
        }
        var info = stat()
        if fstatat(parent, parts.last!, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return nil
        }
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.message("Existing unmanaged path: /opt/bru/\(path)") }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = readlinkat(parent, parts.last!, &buffer, buffer.count)
        guard count > 0, count < buffer.count, let target = String(bytes: buffer.prefix(count), encoding: .utf8) else { throw Self.failure() }
        return target
    }
}
