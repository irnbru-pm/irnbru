import Foundation
import Darwin

extension BottleReview {
    public static func alreadyInstalled(_ names: String) -> Self {
        Self(current: true, upgrading: false, previous: [], job: UUID(), requested: names,
             packages: [], preparationNotices: nil, removedDestinations: [], destinations: [], state: "", digest: "")
    }
}

extension InstallationStore {
    // The transaction graph limit does not bound the number of packages installed over time.
    private static let maximumExplicitBytes = 1024 * 1024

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
        let data = try treeRead(".explicit-packages.json", parent: root, size: nil, mode: 0o400, limit: Self.maximumExplicitBytes)
        let names = try JSONDecoder().decode([String].self, from: data)
        guard names.allSatisfy(BottlePlan.validName), Set(names).count == names.count else { throw BottlePlan.invalid() }
        return Set(names)
    }
    private func encodedExplicitPackages(_ names: Set<String>) throws -> Data {
        guard names.allSatisfy(BottlePlan.validName) else { throw BottlePlan.invalid() }
        let data = try JSONEncoder().encode(names.sorted())
        guard data.count <= Self.maximumExplicitBytes else {
            throw InstallError.message("The list of explicitly installed packages would exceed 1 MiB.")
        }
        return data
    }

    func explicitPackages(after plan: BottlePlan) throws -> Set<String> {
        let current = try explicitPackages()
        guard !plan.upgrading else { return current }
        let updated = current.union(plan.requestedNames)
        _ = try encodedExplicitPackages(updated)
        return updated
    }

    func saveExplicitPackages(_ names: Set<String>) throws {
        let data = try encodedExplicitPackages(names)
        let temporary = ".package-intent-" + UUID().uuidString
        try treeWrite(temporary, parent: root, bytes: data, mode: 0o400)
        defer { unlinkat(root, temporary, 0) }
        guard renameat(root, temporary, root, ".explicit-packages.json") == 0, fsync(root) == 0 else { throw Self.failure() }
    }
    // Metadata only: cannot publish files, change permissions, or promote an absent package.
    public func promoteInstalledBottle(_ name: String) throws -> BottleReview? {
        guard try missingBottles([name], keepingInstalledListed: true).isEmpty else { return nil }
        return .alreadyInstalled(name)
    }

    public func missingBottles(_ names: [String], keepingInstalledListed: Bool) throws -> [String] {
        guard !names.isEmpty, names.count <= BottlePlan.maximumResolvedPackages, names.allSatisfy(BottlePlan.validName) else { throw BottlePlan.invalid() }
        return try locked {
            try recoverBottles()
            let inventory = try installedBottles()
            let installed = Set(inventory.packages.compactMap { $0["name"] })
            let promoting = installed.intersection(names)
            let explicit = try explicitPackages()
            let selections = try commandSelections(adding: [], requesting: promoting)
            if !keepingInstalledListed {
                // Check all requested roots, including dependencies being promoted, before resolution.
                _ = try encodedExplicitPackages(explicit.union(names))
                // A command switch goes through normal install review, including already-installed variants.
                let variants = Set(names.filter(BottlePlan.managesVariantCommands))
                let reviewVariants = selections.contains(where: \.changed) || !explicit.isSuperset(of: variants)
                return names.filter { !installed.contains($0) || (reviewVariants && variants.contains($0)) }
            }
            if selections.contains(where: \.changed) {
                throw InstallError.message("Run bru install " + promoting.filter(BottlePlan.managesVariantCommands).sorted().joined(separator: " ") + " to review the command change.")
            }
            let updated = explicit.union(promoting)
            if explicit != updated { try saveExplicitPackages(updated) }
            return names.filter { !installed.contains($0) }
        }
    }
}
