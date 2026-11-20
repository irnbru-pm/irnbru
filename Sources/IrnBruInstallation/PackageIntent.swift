import Foundation
import Darwin

extension BottleReview {
    public static func alreadyInstalled(_ names: String) -> Self {
        Self(current: true, upgrading: false, previous: [], job: UUID(), requested: names,
             packages: [], preparationNotices: nil, removedDestinations: [], destinations: [], state: "", digest: "")
    }
}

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
