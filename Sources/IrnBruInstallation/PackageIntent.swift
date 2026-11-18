import Foundation
import Darwin

extension InstallationStore {
    // Called under the store lock, before committing changes to public links.
    func explicitPackages() throws -> Set<String> {
        var info = stat()
        if fstatat(root, ".explicit-packages.json", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }
            let inventory = try installedBottles()
            let inferred = Set(inventory.packages.compactMap { $0["name"] }).subtracting(inventory.dependencies)
            try saveExplicitPackages(inferred)
            return inferred
        }
        let data = try treeRead(".explicit-packages.json", parent: root, size: nil, mode: 0o400, limit: 1024 * 1024)
        let names = try JSONDecoder().decode([String].self, from: data)
        guard names.count <= 2048, names.allSatisfy(BottlePlan.validName), Set(names).count == names.count else { throw BottlePlan.invalid() }
        return Set(names)
    }
    func saveExplicitPackages(_ names: Set<String>) throws {
        guard names.count <= 2048, names.allSatisfy(BottlePlan.validName) else { throw BottlePlan.invalid() }
        let temporary = ".package-intent-" + UUID().uuidString
        try treeWrite(temporary, parent: root, bytes: JSONEncoder().encode(names.sorted()), mode: 0o400)
        defer { unlinkat(root, temporary, 0) }
        guard renameat(root, temporary, root, ".explicit-packages.json") == 0, fsync(root) == 0 else { throw Self.failure() }
    }
    // Metadata only: cannot publish files, change permissions, or promote an absent package.
    public func promoteInstalledBottle(_ name: String) throws -> BottleReview? {
        guard BottlePlan.validName(name) else { throw BottlePlan.invalid() }
        return try locked {
            let inventory = try installedBottles()
            guard inventory.packages.contains(where: { $0["name"] == name }) else { return nil }
            var explicit = try explicitPackages()
            if explicit.insert(name).inserted { try saveExplicitPackages(explicit) }
            return BottleReview(current: true, upgrading: false, previous: [], job: UUID(), requested: name,
                packages: [], preparationNotices: nil, removedDestinations: [], destinations: [], state: "", digest: "")
        }
    }
}
