import Foundation
import Darwin
import CProcessInfo

// Derived from protected receipts by the publisher, never accepted from the CLI.
public struct RemovalPlan: Codable, Sendable {
    struct Item: Codable, Sendable {
        let name: String
        let generation: String
        let version: String
        let receipt: Data?
        var goPackagePath: String? = nil
        var artifactDigest: String? = nil

        var signedPackage: SignedCLIPackage? {
            guard receipt == nil, let package = ManagedPackage(installName: name), package.packageName == name else { return nil }
            return SignedCLIPackage(rawValue: package.rawValue)
        }
        var storageName: String { signedPackage?.rawValue ?? name }
    }
    let format: Int
    let names: [String]
    let items: [Item]
    var relocationAliases: [String: String]? = nil
    var magick: LegacyMagickSelection? = nil
    var selections: [CommandSelection]? = nil
    var commandChanges: [CommandSelection] { get throws { try CommandSelection.restoring(selections, legacy: magick) } }
    var removePythonAlias: Bool? = nil
    var pixbufCache: Data? = nil
    var glibIndexes: [SharedIndex: Data]? = nil // Journal key predates the GTK index.
    let state: String
    var links: [String: String] {
        get throws {
            let changes = try commandChanges
            var links: [String: String] = [:]
            for item in items {
                let next: [String: String]
                if let data = item.receipt {
                    let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
                    guard identity.name == item.name, try manifest.directory == item.generation, identity.version == item.version else { throw BottlePlan.invalid() }
                    next = try BottlePlan.publicLinks([.init(data: data, manifest: manifest, identity: identity)], removing: true)
                } else if item.name == "gh" {
                    next = ["bin/gh": "../pkg/gh/\(item.generation)/gh"]
                } else if let package = item.signedPackage {
                    var bundleLinks = ["bin/" + package.rawValue: package.link(item.generation)]
                    if let alias = package.alias { bundleLinks["bin/" + alias] = package.rawValue }
                    next = bundleLinks
                } else if item.name == "awscli" {
                    next = ["bin/aws": "../pkg/awscli/\(item.generation)/bin/aws"]
                } else { throw BottlePlan.invalid() }
                for (path, target) in next {
                    if changes.contains(where: { $0.family.paths.contains(path) }) { continue }
                    guard links.updateValue(target, forKey: path) == nil else { throw BottlePlan.invalid() }
                }
            }
            return links
        }
    }
    public func review(job: UUID) throws -> BottleReview {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        struct Binding: Encodable { let operation = "uninstall"; let job: UUID; let plan: RemovalPlan }
        var removed = try links.keys.sorted().map { "/opt/bru/" + $0 }
        if format == 3 {
            removed += items.map { "/opt/bru/pkg/" + $0.storageName }
            removed += (relocationAliases ?? [:]).keys.sorted().map { "/opt/bru/" + $0 }
        }
        if removePythonAlias == true { removed.append("/opt/bru/bin/python") }
        var destinations: [String] = []
        for selection in try commandChanges where selection.changed {
            if let winner = selection.winner { destinations += selection.family.destinations(winner) }
            else { removed += selection.family.paths.map { "/opt/bru/" + $0 } }
        }
        return BottleReview(removalPlanDigest: TreeManifest.hash(try encoder.encode(self)), removing: true, current: items.isEmpty, upgrading: false, previous: [], job: job,
            requested: names.joined(separator: ", "), packages: items.map {
                .init(name: $0.name, version: $0.version, generation: $0.generation, goPackagePath: $0.goPackagePath, bottleDigest: $0.artifactDigest ?? $0.generation)
            }, preparationNotices: ["All installed versions of the selected packages and their public links will be removed. Separately installed dependencies, shared configuration and credentials are kept."],
            removedDestinations: removed, destinations: destinations, state: state,
            digest: TreeManifest.hash(try encoder.encode(Binding(job: job, plan: self))))
    }
}

extension InstallationStore {
    public func removalPlan(_ requested: [String]) throws -> RemovalPlan {
        try locked { try removalSnapshot(requested) }
    }
    private func removalSnapshot(_ requested: [String]) throws -> RemovalPlan {
        guard !requested.isEmpty, requested.count <= 32, requested.allSatisfy(BottlePlan.validName), !requested.contains("bru") else {
            throw InstallError.message("Select up to 32 packages. Removing bru itself is not supported.")
        }
        let names = Set(requested.map { ManagedPackage(installName: $0)?.packageName ?? $0 }).sorted()
        let opt = try directory("opt", at: root); defer { close(opt) }
        let entries = try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("opt").path).sorted()
        guard entries.count <= 2048 else { throw BottlePlan.invalid() }
        let activeSelection = Set(entries).intersection(names)
        var all: [RemovalPlan.Item] = []
        var receiptBytes = 0
        for name in entries {
            guard BottlePlan.validName(name), let link = try publicLink("opt/" + name) else { throw BottlePlan.invalid() }
            let parts = link.components(separatedBy: "/")
            guard parts.count == 4, parts.prefix(3).elementsEqual(["..", "pkg", name]), PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
            let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true); defer { close(fd) }
            let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
            if names.contains(name) { receiptBytes += data.count }
            guard receiptBytes <= BottlePlan.maximumManifestBytes else { throw BottlePlan.invalid() }
            let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
            guard identity.name == name, try manifest.directory == parts[3] else { throw BottlePlan.invalid() }
            if !names.contains(name), identity.dependencies.contains(where: { activeSelection.contains($0.name) }) {
                throw InstallError.message("Cannot uninstall: \(name) depends on a selected package. Include it explicitly or keep its dependencies installed.")
            }
            all.append(.init(name: name, generation: parts[3], version: identity.version, receipt: names.contains(name) ? data : nil, goPackagePath: identity.goPackagePath))
        }
        let bin = try directory("bin", at: root); defer { close(bin) }
        if names.contains("gh"), let directory = try activeGHDirectory(bin) {
            let fd = try packageDirectory("gh", create: false); defer { close(fd) }
            let value = try installedCatalog(directory, at: fd)
            all.append(.init(name: "gh", generation: directory, version: value.version, receipt: nil, artifactDigest: value.digest))
        }
        if names.contains("awscli"), let directory = try awsActive(bin) {
            let fd = try packageDirectory("awscli", create: false); defer { close(fd) }
            let value = try awsInstalledCatalog(directory, tree: fd)
            all.append(.init(name: "awscli", generation: directory, version: value.version, receipt: nil, artifactDigest: value.digest))
        }
        for name in names where !activeSelection.contains(name) {
            guard let managed = ManagedPackage(installName: name),
                  let package = SignedCLIPackage(rawValue: managed.rawValue),
                  let active = try activeBundleLocation(package) else { continue }
            all.append(.init(name: name, generation: active.directory, version: active.catalog.version, receipt: nil, artifactDigest: active.catalog.digest))
        }
        let selected = all.filter { names.contains($0.name) }
        let selections = try commandSelections(adding: [], requesting: [], removing: Set(selected.map(\.name)))
        let format = 3
        let provisional = RemovalPlan(format: format, names: names, items: selected, selections: selections, state: "")
        for (path, target) in try provisional.links {
            let existing = try publicLink(path)
            guard existing == target || existing == BottlePlan.publishedTarget(target) else { throw InstallError.message("Managed links changed; refresh before uninstalling.") }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var plan = RemovalPlan(format: format, names: names, items: selected, selections: selections, state: TreeManifest.hash(try encoder.encode(all)))
        if try provisional.links["bin/python3"] != nil { plan.removePythonAlias = try pythonAliasState() == .managed }
        let selectedNames = Set(selected.map(\.storageName))
        if !selectedNames.isEmpty {
            let paths = try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("pkg").path)
            var aliases: [String: String] = [:]
            for name in paths where name.hasPrefix(".") && name.utf8.count == 12 {
                let path = "pkg/" + name
                guard let target = try? publicLink(path), let owner = target.split(separator: "/").first,
                      selectedNames.contains(String(owner)), BottlePlan.relocationAlias("/opt/bru/pkg/" + target) == path else { continue }
                aliases[path] = target
            }
            plan.relocationAliases = aliases
        }
        return plan
    }
    public func uninstall(_ plan: RemovalPlan, connected: () -> Bool) throws -> String {
        try uninstall(plan, connected: connected, isRunning: { name in
            av_process_running_under(self.base.appendingPathComponent("pkg/" + name).path) != 0
        })
    }
    func uninstall(_ plan: RemovalPlan, connected: () -> Bool, isRunning: (String) throws -> Bool,
                   afterUnlink: () throws -> Void = {}) throws -> String {
        try locked {
            let fresh = try removalSnapshot(plan.names)
            guard connected(), fresh.format == plan.format, fresh.relocationAliases == plan.relocationAliases, fresh.state == plan.state, fresh.removePythonAlias == plan.removePythonAlias, try fresh.commandChanges == plan.commandChanges, try fresh.links == plan.links else {
                throw InstallError.message("Uninstall state changed or requester disconnected; review again.")
            }
            if fresh.items.isEmpty { return "Already uninstalled." }
            try verifyRemoval(fresh)
            for item in fresh.items {
                guard try !isRunning(item.storageName) else { throw InstallError.message("\(item.name) is running or cannot be inspected; uninstall deferred.") }
            }
            _ = try explicitPackages()
            var record = fresh
            record.pixbufCache = try pixbufCache(installing: [], removing: Set(fresh.items.map(\.name)))
            record.glibIndexes = try sharedIndexes(installing: [], removing: Set(fresh.items.map(\.name)), changes: Set(fresh.links.keys))
            let data = try JSONEncoder().encode(record)
            guard data.count <= BottlePlan.maximumJournalBytes, connected() else { throw InstallError.message("Uninstall canceled before commit.") }
            let temporary = ".uninstall-" + UUID().uuidString
            try treeWrite(temporary, parent: root, bytes: data, mode: 0o400)
            guard renameat(root, temporary, root, ".uninstall.json") == 0, fsync(root) == 0 else { throw Self.failure() }
            try recoverRemoval(afterUnlink: afterUnlink)
            return "Uninstalled \(fresh.items.map { $0.goPackagePath ?? $0.name }.joined(separator: ", "))."
        }
    }
    private func verifyRemoval(_ plan: RemovalPlan) throws {
        guard [1, 2, 3].contains(plan.format), plan.format == 3 || (plan.format == 2) == !(plan.selections ?? []).isEmpty,
              !plan.items.isEmpty, plan.items.count <= 32, plan.names.count <= 32,
              Set(plan.items.map(\.name)).count == plan.items.count,
              plan.names.allSatisfy(BottlePlan.validName), !plan.names.contains("bru") else { throw BottlePlan.invalid() }
        for item in plan.items {
            guard plan.names.contains(item.name), PreparedGeneration.component(item.generation) else { throw BottlePlan.invalid() }
            let fd = try packageDirectory(item.storageName, create: false); defer { close(fd) }
            if let data = item.receipt {
                guard !["bru", "gh", "awscli", "gcloud", "cloudflare-cli"].contains(item.name) else { throw BottlePlan.invalid() }
                let manifest = try PreparedGeneration.decode(data)
                let generation = try treeParent([item.generation, "unused"], root: fd, create: false, protected: true); defer { close(generation) }
                try verifyPreparedGeneration(generation, data: data, manifest: manifest)
            } else if item.name == "gh" {
                let catalog = try installedCatalog(item.generation, at: fd)
                guard catalog.version == item.version, catalog.digest == (item.artifactDigest ?? item.generation) else { throw BottlePlan.invalid() }
            } else if let package = item.signedPackage {
                let catalog = try bundleReceipt(package, item.generation)
                guard catalog.version == item.version, catalog.digest == (item.artifactDigest ?? item.generation) else { throw BottlePlan.invalid() }
            } else if item.name == "awscli" {
                let catalog = try awsInstalledCatalog(item.generation, tree: fd)
                guard catalog.version == item.version, catalog.digest == (item.artifactDigest ?? item.generation) else { throw BottlePlan.invalid() }
            } else { throw BottlePlan.invalid() }
        }
        _ = try plan.links
    }
    func recoverRemoval(afterUnlink: () throws -> Void = {}) throws {
        try finishPackageDeletion(afterRemoval: afterUnlink)
        var info = stat()
        if fstatat(root, ".uninstall.json", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return
        }
        let data = try treeRead(".uninstall.json", parent: root, size: nil, mode: 0o400, limit: BottlePlan.maximumJournalBytes)
        let plan = try JSONDecoder().decode(RemovalPlan.self, from: data)
        try verifyRemoval(plan)
        var explicit = try explicitPackages()
        let links = try plan.links
        for (path, target) in links {
            let existing = try publicLink(path)
            guard existing == nil || existing == target || existing == BottlePlan.publishedTarget(target) else { throw InstallError.message("Uninstall recovery found a replaced link: \(path)") }
        }
        if plan.removePythonAlias != nil {
            guard links["bin/python3"] != nil else { throw BottlePlan.invalid() }
            try publishPythonAlias(false)
        }
        try publishCommands(plan.commandChanges)
        // opt entries disappear last; the journal repairs partial removals before inventory reads.
        let ordered = links.keys.sorted { ($0.hasPrefix("opt/") ? "1" : "0") + $0 < ($1.hasPrefix("opt/") ? "1" : "0") + $1 }
        for path in ordered {
            guard try publicLink(path) != nil else { continue }
            let parts = path.components(separatedBy: "/")
            let parent = try treeParent(parts, root: root, create: false, protected: true); defer { close(parent) }
            guard unlinkat(parent, parts.last!, 0) == 0, fsync(parent) == 0 else { throw Self.failure() }
            try afterUnlink()
        }
        try publishPixbufCache(plan.pixbufCache)
        try publishSharedIndexes(plan.glibIndexes)
        explicit.subtract(plan.names)
        try saveExplicitPackages(explicit)
        if plan.format == 3 {
            // After this durable boundary recovery no longer needs the receipts
            // inside the directories it is about to remove.
            guard renameat(root, ".uninstall.json", root, ".uninstall-files.json") == 0,
                  fsync(root) == 0 else { throw Self.failure() }
            try finishPackageDeletion(afterRemoval: afterUnlink)
        } else {
            // Older approvals authorized unlinking only.
            guard unlinkat(root, ".uninstall.json", 0) == 0, fsync(root) == 0 else { throw Self.failure() }
        }
    }

    private func finishPackageDeletion(afterRemoval: () throws -> Void) throws {
        let journal = ".uninstall-files.json"
        var info = stat()
        if fstatat(root, journal, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }
            return
        }
        let data = try treeRead(journal, parent: root, size: nil, mode: 0o400, limit: BottlePlan.maximumJournalBytes)
        let plan = try JSONDecoder().decode(RemovalPlan.self, from: data)
        let names = Set(plan.items.map(\.storageName))
        guard plan.format == 3, !names.isEmpty, Set(plan.items.map(\.name)).isSubset(of: plan.names),
              names.allSatisfy(BottlePlan.validName), !names.contains("bru") else { throw BottlePlan.invalid() }
        let pkg = try treeParent(["pkg", "entry"], root: root, create: false, protected: true)
        defer { close(pkg) }
        for (path, target) in plan.relocationAliases ?? [:] {
            guard path == BottlePlan.relocationAlias("/opt/bru/pkg/" + target),
                  let name = target.split(separator: "/").first, names.contains(String(name)) else { throw BottlePlan.invalid() }
            if let existing = try publicLink(path) {
                guard existing == target else { throw BottlePlan.invalid() }
                try replacePublicLink(path, target: nil)
            }
        }
        for name in names.sorted() {
            if fstatat(pkg, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw Self.failure() }
                continue
            }
            guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFDIR,
                  removefileat(pkg, name, nil, UInt32(REMOVEFILE_RECURSIVE)) == 0 else { throw Self.failure() }
            try afterRemoval()
        }
        guard fsync(pkg) == 0, unlinkat(root, journal, 0) == 0, fsync(root) == 0 else { throw Self.failure() }
    }
}
