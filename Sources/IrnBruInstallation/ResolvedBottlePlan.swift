import Foundation

// The review binds catalog inputs before the worker downloads or executes package content.
public struct ResolvedBottlePlan: Codable, Sendable {
    struct Package: Codable, Sendable {
        let name: String
        let version: String
        var retained: Bool? = nil
        var download_bytes: UInt64? = nil
        let bottle_url: String
        let bottle_digest: String
        let bottle_tag: String
        var version_scheme: UInt64? = nil
        let metadata_digest: String
        let dependencies: [String]
        let notices: [String]
        let cask_binaries: [String: String]?
        var service: BottleService? = nil
        var tap_metadata: TapMetadata? = nil
        var tap_conflicts: [String]? = nil
        var post_install: String? = nil
        var planned_inputs: [ReviewedInput]? = nil
        var build_inputs: [ReviewedInput]? = nil
        var formula_source: String? = nil
        var git_revision: String? = nil
        var formula_sha256: String? = nil
        var postgresql_links: Bool? = nil
        let keg_only: Bool
    }
    let packages: [Package]
    public var packageNames: [String] { packages.map(\.name) }
    public init(data: Data) throws { try self.init(data: data, vendors: nil) }
    init(data: Data, vendors: VendorCatalog?) throws {
        guard data.count <= 8 * 1024 * 1024 else { throw BottlePlan.invalid() }
        packages = try JSONDecoder().decode([Package].self, from: data)
        guard !packages.isEmpty, packages.count <= BottlePlan.maximumResolvedPackages else { throw BottlePlan.invalid() }
        var seen = Set<String>(), formulaDependencies = Set<String>()
        for package in packages {
            let prefix = "https://ghcr.io/v2/homebrew/core/", suffix = "/blobs/sha256:" + package.bottle_digest
            guard package.tap_metadata?.valid(for: package.name) != false, SandboxedFormula.validConflicts(package.tap_conflicts, for: package.name, cask: package.cask_binaries != nil) else { throw BottlePlan.invalid() }
            if let service = package.service {
                guard service.valid, package.cask_binaries == nil, SandboxedFormula(package.name) == nil else { throw BottlePlan.invalid() }
            }
            if let links = package.postgresql_links {
                guard links, package.keg_only, package.cask_binaries == nil,
                      PreparedGeneration.postgresqlMajor(package.name, version: package.version) != nil else { throw BottlePlan.invalid() }
            }
            if let hook = package.post_install {
                guard SandboxedFormula(package.name) != nil, !hook.isEmpty, hook.utf8.count <= 32768 else { throw BottlePlan.invalid() }
            }
            if let source = package.formula_source {
                guard source.utf8.count <= 256 << 10, TreeManifest.hash(Data(source.utf8)) == package.formula_sha256 else { throw BottlePlan.invalid() }
            }
            guard ((package.planned_inputs ?? []) + (package.build_inputs ?? [])).allSatisfy(\.valid) else { throw BottlePlan.invalid() }
            if let git = package.git_revision {
                guard package.name.hasPrefix("formula."), git == package.bottle_digest, git.utf8.count == 40,
                      git.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw BottlePlan.invalid() }
            }
            if package.name.hasPrefix("formula.") {
                guard let live = SandboxedFormula(package.name), package.dependencies.allSatisfy(formulaDependencies.contains),
                      package.cask_binaries == nil, !package.keg_only,
                      package.notices.contains(live.completionNotice),
                      live.valid(version: package.version, url: package.bottle_url, tag: package.bottle_tag, notices: package.notices)
                else { throw BottlePlan.invalid() }
                formulaDependencies.insert(package.name)
            } else if package.name == "mise" || package.bottle_tag == MiseRelease.tag {
                guard let pin = vendors?.mise, package.name == "mise", package.bottle_tag == MiseRelease.tag,
                      package.version == pin.version, package.notices == [MiseRelease.notice],
                      package.bottle_url == MiseRelease.url(pin.version), package.bottle_digest == pin.archive,
                      package.dependencies.isEmpty, package.cask_binaries == nil, !package.keg_only,
                      package.service == nil else { throw BottlePlan.invalid() }
                formulaDependencies.insert(package.name)
            } else if package.name == "uv" || package.bottle_tag == UVRelease.tag {
                guard let pin = vendors?.uv, package.name == "uv", package.bottle_tag == UVRelease.tag, package.version == pin.version,
                      package.bottle_url == UVRelease.url(pin.version), package.bottle_digest == pin.archive,
                      package.dependencies.isEmpty, package.cask_binaries == nil, !package.keg_only,
                      package.service == nil else { throw BottlePlan.invalid() }
                formulaDependencies.insert(package.name)
            } else if let commands = package.cask_binaries {
                guard package.dependencies.isEmpty, !package.keg_only,
                      PreparedGeneration.validCask(commands, name: package.name, url: package.bottle_url) else { throw BottlePlan.invalid() }
            } else {
                formulaDependencies.insert(package.name)
                guard package.bottle_url.hasPrefix(prefix), package.bottle_url.hasSuffix(suffix),
                      package.bottle_url.dropFirst(prefix.count).dropLast(suffix.count).split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ BottlePlan.validName(String($0)) }) else { throw BottlePlan.invalid() }
            }
            guard BottlePlan.validName(package.name), !ManagedPackage.reservesBottleName(package.name),
                  package.version.utf8.count <= 128, !package.version.isEmpty,
                  package.version.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }),
                  (package.git_revision != nil || Catalog.validDigest(package.bottle_digest)), Catalog.validDigest(package.metadata_digest),
                  BottlePlan.validName(package.bottle_tag),
                  Set(package.dependencies).count == package.dependencies.count,
                  package.dependencies.allSatisfy({ seen.contains($0) }), seen.insert(package.name).inserted,
                  package.notices.count <= 32, package.notices.allSatisfy(PreparedGeneration.validNotice) else { throw BottlePlan.invalid() }
        }
    }
    public func review(requested: String, upgrading: Bool, job: UUID, inventory: Data) throws -> BottleReview {
        let names = Dictionary(uniqueKeysWithValues: packages.map { ($0.name, $0) })
        var pending = try BottlePlan.requestedNames(requested), closure = Set<String>()
        while let name = pending.popLast() {
            guard let package = names[name] else { throw BottlePlan.invalid() }
            if closure.insert(name).inserted { pending += package.dependencies }
        }
        guard closure.count == packages.count else { throw BottlePlan.invalid() }
        struct Inventory: Decodable { struct Item: Decodable { let name: String; let version: String; let path: String; let source: String?; let tapConflicts: String? }; let packages: [Item]; let explicit: [String]? }
        let snapshot = try JSONDecoder().decode(Inventory.self, from: inventory)
        let installed = snapshot.packages
        let allNames = Set(installed.map(\.name)).union(names.keys)
        for store in allNames {
            if let live = SandboxedFormula(store), allNames.contains(live.name), names[store] != nil || names[live.name] != nil {
                throw InstallError.conflict([store, live.name], "\(live.source)/\(live.name) conflicts with core \(live.name).")
            }
        }
        let retainedConflicts = Dictionary(uniqueKeysWithValues: installed.compactMap { item -> (String, [String])? in
            item.tapConflicts.map { (item.name, $0.split(separator: " ").map(String.init)) }
        })
        for store in allNames {
            let conflicts = names[store].map { $0.tap_conflicts ?? [] } ?? retainedConflicts[store] ?? []
            guard let live = SandboxedFormula(store) else {
                for other in conflicts where allNames.contains(other) && (names[store] != nil || names[other] != nil) {
                    throw InstallError.conflict([store, other], "\(store) conflicts with \(other).")
                }
                continue
            }
            for other in conflicts {
                let ids = [other, "formula.\(live.owner).\(live.tap).\(other)"]
                for id in ids where id != store && allNames.contains(id) && (names[store] != nil || names[id] != nil) {
                    throw InstallError.conflict([store, id], "\(live.source)/\(live.name) conflicts with \(id).")
                }
            }
        }
        for item in installed {
            if let package = names[item.name], (item.source == "homebrew/cask") != (package.cask_binaries != nil) {
                throw InstallError.message("Package source changed for \(item.name).")
            }
        }
        var destinations = packages.flatMap { package in
            (package.cask_binaries ?? [:]).keys.sorted().map { "/opt/bru/bin/" + $0 }
        }
        if names["rustup"] != nil { destinations += RustToolchain.proxies.map { "/opt/bru/bin/" + $0 } }
        for family in CommandFamily.allCases where !family.variants.isDisjoint(with: names.keys) {
            let explicit = Set(snapshot.explicit ?? []).union(upgrading ? [] : try BottlePlan.requestedNames(requested))
            if let winner = family.winner(installed: Set(installed.map(\.name)).union(names.keys), explicit: explicit) {
                destinations += family.destinations(winner)
            }
        }
        let previous = installed.filter { names[$0.name] != nil }.map {
            BottleReview.Package(name: $0.name, version: $0.version, generation: URL(fileURLWithPath: $0.path).lastPathComponent, bottleDigest: "")
        }
        struct Binding: Encodable { let job: UUID; let requested: String; let upgrading: Bool; let packages: [Package]; let state: String }
        let state = TreeManifest.hash(inventory)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var notices = [String]()
        var review = BottleReview(current: false, upgrading: upgrading, previous: previous, job: job, requested: requested,
            packages: try packages.map { package in
                var notes = package.notices[...]
                let formula = SandboxedFormula.disclosure(for: package.name, tag: package.bottle_tag, url: package.bottle_url, notices: &notes)
                notices += notes.map { "\(package.name): \($0)" }
                return .init(name: package.name, version: package.version, generation: "", downloadBytes: package.download_bytes,
                             retained: package.retained, bottleDigest: package.bottle_digest,
                             resolutionDigest: TreeManifest.hash(try encoder.encode(package)),
                             plannedInputs: package.planned_inputs, formula: formula, buildInputs: package.build_inputs)
            },
            preparationNotices: notices,
            removedDestinations: [], destinations: destinations, state: state,
            digest: TreeManifest.hash(try encoder.encode(Binding(job: job, requested: requested, upgrading: upgrading, packages: packages, state: state))))
        let sources = Dictionary(uniqueKeysWithValues: packages.compactMap { p in p.formula_source.map { (p.name, $0) } })
        review.formulaSources = sources.isEmpty ? nil : sources
        let hooks = Dictionary(uniqueKeysWithValues: packages.compactMap { p in p.post_install.map { (p.name, $0) } })
        review.postInstallHooks = hooks.isEmpty ? nil : hooks
        review.resolved = true
        return review
    }
    public func validate(_ plan: BottlePlan, selectedHooks: Set<String> = [], skipped: Set<String> = []) throws {
        // BottlePlan enforces an exact dependency closure. Only remove unreachable
        // packages for the explicitly reported failures of a batch.
        let prepared = Dictionary(uniqueKeysWithValues: plan.generations.map { ($0.identity.name, $0.identity) })
        guard skipped.isDisjoint(with: prepared.keys), skipped.isSubset(of: packageNames) else { throw BottlePlan.invalid() }
        let expected = skipped.isEmpty ? packages : packages.filter { prepared[$0.name] != nil }
        guard prepared.count == expected.count else { throw BottlePlan.invalid() }
        for package in expected {
            if SandboxedFormula(package.name) != nil {
                guard (prepared[package.name]?.formula_review?.ran_post_install ?? false) == selectedHooks.contains(package.name),
                      let source = prepared[package.name]?.formula_review?.source,
                      TreeManifest.hash(Data(source.utf8)) == package.formula_sha256 else {
                    throw InstallError.message("Staged formula source differs from the pinned resolution.")
                }
            }
            guard let actual = prepared[package.name], actual.recipe == (SandboxedFormula(package.name) != nil ? "homebrew-formula-v1" : package.cask_binaries == nil ? "full-bottle-v7" : "binary-cask-v1"), actual.keg_only == package.keg_only, actual.cask_binaries == package.cask_binaries,
                  actual.postgresql_links == package.postgresql_links,
                  actual.version == package.version, actual.bottle_url == package.bottle_url,
                  actual.formula_review?.git_revision == package.git_revision,
                  (package.git_revision != nil || actual.bottle_digest == package.bottle_digest), actual.bottle_tag == package.bottle_tag,
                  actual.service == package.service, actual.version_scheme == package.version_scheme, actual.metadata_digest == package.metadata_digest, actual.tap_metadata == package.tap_metadata,
                  actual.dependencies.map(\.name).sorted() == package.dependencies.sorted(),
                  (actual.tap_conflicts ?? []) == (package.tap_conflicts ?? []),
                  (actual.preparation_notices ?? []) == package.notices else {
                throw InstallError.message("Prepared packages differ from the approved resolution. Retry for a new review.")
            }
        }
    }
}
