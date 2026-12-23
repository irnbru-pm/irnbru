import Darwin
import Foundation

// The installer builds and retains this selection. The caller supplies only package names.
public struct GenerationCleanup: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Sendable {
        let name: String
        let active: String
        let directory: String
        let version: String
        let receiptHash: String
        let device: dev_t
        let inode: ino_t
        var path: String { "pkg/" + name + "/" + directory }
    }
    let requested: [String]
    let items: [Item]

    public func review(job: UUID) throws -> BottleReview {
        struct Binding: Encodable { let operation = "cleanup"; let job: UUID; let plan: GenerationCleanup }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let state = TreeManifest.hash(try encoder.encode(self))
        return BottleReview(cleaning: true, current: items.isEmpty, upgrading: false, previous: [], job: job,
            requested: requested.isEmpty ? "Inactive versions" : requested.joined(separator: ", "),
            packages: items.map {
                .init(name: $0.name, version: $0.version, generation: $0.directory, bottleDigest: $0.receiptHash)
            }, preparationNotices: ["Only the listed inactive versions will be deleted for all users. Active versions, public links and settings stay in place."],
            removedDestinations: items.map { "/opt/bru/" + $0.path }, destinations: [], state: state,
            digest: TreeManifest.hash(try encoder.encode(Binding(job: job, plan: self))))
    }
}

extension InstallationStore {
    public func cleanupPlan(_ requested: [String]) throws -> GenerationCleanup {
        try locked { try cleanupSnapshot(requested, isRunning: Self.hasRunningProcesses) }
    }

    func cleanupSnapshot(_ requested: [String], isRunning: (URL) throws -> Bool) throws -> GenerationCleanup {
        guard requested.count <= 32, requested.allSatisfy(BottlePlan.validName), !requested.contains("bru") else {
            throw InstallError.message("Select up to 32 installed formulae, casks or awscli.")
        }
        let names = Set(requested)
        let inventory = try installedBottles()
        var protected = inventory.dependencies
        var candidates = [GenerationCleanup.Item]()
        var installed = Set<String>()
        for package in inventory.packages {
            guard let name = package["name"], let path = package["path"], name != "bru",
                  let source = package["source"], source == "homebrew/core" || source == "homebrew/cask" || name.hasPrefix("formula.") else { continue }
            installed.insert(name)
            let active = (path as NSString).lastPathComponent
            let rack = try packageDirectory(name, create: false)
            defer { close(rack) }
            let entries = try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("pkg/" + name).path)
            guard entries.contains(active) else { throw BottlePlan.invalid() }
            for directory in entries.sorted() where directory != active && !directory.hasPrefix(".") {
                guard PreparedGeneration.component(directory) else { throw BottlePlan.invalid() }
                let fd = try treeParent([directory, "entry"], root: rack, create: false, protected: true)
                defer { close(fd) }
                let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
                guard identity.name == name, try manifest.directory == directory else { throw BottlePlan.invalid() }
                // Even an inactive consumer can be running. Versioned kegs record dependency names,
                // so a name alone cannot prove which version is safe to remove.
                protected.formUnion(identity.dependencies.map(\.name))
                guard names.isEmpty || names.contains(name),
                      identity.recipe.hasPrefix("full-bottle-") || identity.recipe == "binary-cask-v1" || identity.recipe == "homebrew-formula-v1" else { continue }
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw Self.failure() }
                candidates.append(.init(name: name, active: active, directory: directory, version: identity.version,
                    receiptHash: TreeManifest.hash(data), device: info.st_dev, inode: info.st_ino))
            }
        }
        // AWS uses bin/aws as its active pointer and has a vendor manifest
        // instead of a bottle receipt. Apply the same link and liveness filters.
        if names.isEmpty || names.contains("awscli") {
            let bin = try directory("bin", at: root); defer { close(bin) }
            if let active = try awsActive(bin, ignoringUnmanaged: true) {
                installed.insert("awscli")
                let rack = try packageDirectory("awscli", create: false); defer { close(rack) }
                _ = try awsCleanupCatalog(active, tree: rack)
                let entries = try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("pkg/awscli").path)
                for directory in entries.sorted() where directory != active && !directory.hasPrefix(".") {
                    let catalog = try awsCleanupCatalog(directory, tree: rack)
                    var info = stat()
                    guard fstatat(rack, directory, &info, AT_SYMLINK_NOFOLLOW) == 0,
                          info.st_mode & S_IFMT == S_IFDIR else { throw BottlePlan.invalid() }
                    candidates.append(.init(name: "awscli", active: active, directory: directory, version: catalog.version,
                        receiptHash: catalog.digest, device: info.st_dev, inode: info.st_ino))
                }
            }
        }
        guard names.isSubset(of: installed) else {
            throw InstallError.message("Cleanup requires an installed formula, cask or awscli: " + names.subtracting(installed).sorted().joined(separator: ", "))
        }
        candidates.removeAll { protected.contains($0.name) }
        if !candidates.isEmpty {
            let linked = try linkedGenerations()
            candidates = try candidates.filter { item in
                guard !linked.contains(item.path.lowercased()) else { return false }
                return try !isRunning(base.appendingPathComponent(item.path))
            }
        }
        return GenerationCleanup(requested: names.sorted(), items: candidates)
    }

    // Preserve direct exports and immutable relocation aliases, including links outside
    // the current receipt's ownership. Never descend through a symlink.
    private func linkedGenerations() throws -> Set<String> {
        var linked = Set<String>()
        let files = FileManager.default
        let prefix = base.standardizedFileURL.path.lowercased() + "/pkg/"
        for rootName in BottlePlan.publicRoots.union(["pkg", "opt"]) {
            var info = stat()
            if fstatat(root, rootName, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                if errno == ENOENT { continue }
                throw Self.failure()
            }
            let parent = try treeParent([rootName, "entry"], root: root, create: false, protected: true)
            defer { close(parent) }
            var failure: Error?
            guard let entries = files.enumerator(at: base.appendingPathComponent(rootName),
                includingPropertiesForKeys: [.isSymbolicLinkKey], options: rootName == "pkg" ? [.skipsSubdirectoryDescendants] : [],
                errorHandler: { _, error in failure = error; return false }) else { throw BottlePlan.invalid() }
            for case let url as URL in entries {
                guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true else { continue }
                let target = try files.destinationOfSymbolicLink(atPath: url.path)
                let absolute = target.hasPrefix("/") ? target : url.deletingLastPathComponent().path + "/" + target
                let path = URL(fileURLWithPath: absolute).standardizedFileURL.path.lowercased()
                guard path.hasPrefix(prefix) else { continue }
                let components = path.dropFirst(prefix.count).split(separator: "/")
                if components.count >= 2 { linked.insert("pkg/" + components.prefix(2).joined(separator: "/")) }
            }
            if let failure { throw failure }
        }
        return linked
    }

    public func clean(_ plan: GenerationCleanup, connected: () -> Bool) throws -> String {
        try clean(plan, connected: connected, isRunning: Self.hasRunningProcesses)
    }

    func clean(_ plan: GenerationCleanup, connected: () -> Bool, isRunning: (URL) throws -> Bool,
               afterDetach: () throws -> Void = {}) throws -> String {
        try locked {
            guard !plan.items.isEmpty, try cleanupSnapshot(plan.requested, isRunning: isRunning) == plan else {
                throw InstallError.message("Cleanup candidates changed. Review the inactive versions again.")
            }
            for item in plan.items {
                let rack = try packageDirectory(item.name, create: false)
                defer { close(rack) }
                let fd = try treeParent([item.directory, "entry"], root: rack, create: false, protected: true)
                defer { close(fd) }
                let expected: Set<String>
                if item.name == "awscli" {
                    expected = try awsCleanupPaths(item.directory, tree: rack, digest: item.receiptHash)
                } else {
                    let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                    guard TreeManifest.hash(data) == item.receiptHash else { throw BottlePlan.invalid() }
                    let manifest = try PreparedGeneration.decode(data)
                    try verifyPreparedGeneration(fd, data: data, manifest: manifest)
                    expected = Set(manifest.entries.map(\.path)).union([".irnbru-receipt.json"])
                }
                let contents = try FileManager.default.subpathsOfDirectory(atPath: base.appendingPathComponent(item.path).path)
                guard contents.count == expected.count, Set(contents) == expected else {
                    throw InstallError.message("Unexpected files in " + item.path + ". Cleanup stopped.")
                }
            }
            for item in plan.items {
                let rack = try packageDirectory(item.name, create: false)
                defer { close(rack) }
                var info = stat()
                let pointer = item.name == "awscli" ? "bin/aws" : "opt/" + item.name
                let target = "../pkg/" + item.name + "/" + item.active + (item.name == "awscli" ? "/bin/aws" : "")
                guard connected(), try publicLink(pointer) == target,
                      item.active != item.directory,
                      fstatat(rack, item.directory, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR,
                      info.st_ino == item.inode, info.st_dev == item.device,
                      try !isRunning(base.appendingPathComponent(item.path)) else {
                    throw InstallError.message("Cleanup stopped. Check inactive versions before retrying.")
                }
                // Commit each generation independently. Recovery never moves or deletes a live rack path.
                guard fstatat(root, ".cleanup-trash", &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT else {
                    throw InstallError.message("Cleanup staging directory is occupied.")
                }
                let temporary = ".cleanup-" + UUID().uuidString
                try treeWrite(temporary, parent: root, bytes: JSONEncoder().encode(item), mode: 0o400)
                guard renameatx_np(root, temporary, root, ".cleanup.json", UInt32(RENAME_EXCL)) == 0,
                      fsync(root) == 0 else { throw Self.failure() }
                guard renameatx_np(rack, item.directory, root, ".cleanup-trash", UInt32(RENAME_EXCL)) == 0,
                      fsync(rack) == 0, fsync(root) == 0 else { throw Self.failure() }
                try afterDetach()
                try recoverCleanup()
            }
            return "Removed \(plan.items.count) inactive package version\(plan.items.count == 1 ? "" : "s")."
        }
    }

    func recoverCleanup() throws {
        var info = stat()
        if fstatat(root, ".cleanup.json", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }
            return
        }
        let data = try treeRead(".cleanup.json", parent: root, size: nil, mode: 0o400)
        let item = try JSONDecoder().decode(GenerationCleanup.Item.self, from: data)
        if fstatat(root, ".cleanup-trash", &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFDIR, info.st_dev == item.device, info.st_ino == item.inode,
                  removefileat(root, ".cleanup-trash", nil, UInt32(REMOVEFILE_RECURSIVE)) == 0, fsync(root) == 0 else { throw Self.failure() }
        } else if errno != ENOENT { throw Self.failure() }
        guard unlinkat(root, ".cleanup.json", 0) == 0, fsync(root) == 0 else { throw Self.failure() }
    }
}
