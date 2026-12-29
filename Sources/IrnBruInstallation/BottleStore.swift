import Foundation
import Darwin
import CProcessInfo

extension InstallationStore {
    public static func hasRunningProcesses(in directory: URL) throws -> Bool {
        let result = av_process_running_under(directory.path)
        guard result >= 0 else { throw InstallError.message("Cannot inspect processes in " + directory.path + ".") }
        return result > 0
    }

    public func preflightBottles(_ names: [String], requireInstalled: Set<String> = []) throws {
        guard !names.isEmpty, names.count <= BottlePlan.maximumResolvedPackages, names.allSatisfy(BottlePlan.validName) else { throw BottlePlan.invalid() }
        try locked {
            try recoverBottles()
            _ = try explicitPackages()
            for name in names {
                if name == "cf", try activeBundle(.cf) != nil {
                    throw InstallError.conflict(["cf"], "cf conflicts with cloudflare-cli. Uninstall cloudflare-cli first.")
                }
                func checkedLink(_ path: String) throws -> String? {
                    do { return try publicLink(path) }
                    catch InstallError.occupiedPath(let path) {
                        throw InstallError.conflict([name], "Existing unmanaged path: /opt/bru/\(path)")
                    }
                }
                guard let link = try checkedLink("opt/" + name) else {
                    if name == "rustup" {
                        for command in RustToolchain.proxies where try checkedLink("bin/" + command) != nil {
                            throw InstallError.conflict(["rustup"], "Rustup needs /opt/bru/bin/\(command), which is already installed.")
                        }
                    }
                    guard !requireInstalled.contains(name) else { throw InstallError.conflict([name], "\(name) is not installed; use bru install.") }
                    continue
                }
                let parts = link.components(separatedBy: "/")
                guard parts.count == 4, parts[0] == "..", parts[1] == "pkg", parts[2] == name,
                      PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
                let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
                defer { close(fd) }
                let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
                guard try manifest.directory == parts[3], identity.name == name,
                      ["full-bottle-v2", "full-bottle-v3", "full-bottle-v4", "full-bottle-v5", "full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe) else {
                    throw InstallError.message("Legacy package layout requires an explicit migration before upgrading.")
                }
                for (path, target) in try BottlePlan.publicLinks([.init(data: data, manifest: manifest, identity: identity)]) {
                    if CommandFamily.allCases.contains(where: { $0.variants.contains(name) && $0.paths.contains(path) }) { continue }
                    let existing = try publicLink(path)
                    guard existing == target || existing == BottlePlan.publishedTarget(target) else { throw InstallError.message("Managed link changed: /opt/bru/\(path).") }
                }

            }
        }
    }

    public func bottleInventory(forApproval: Bool = false) throws -> Data {
        try locked {
            try recoverBottles()
            let inventory = try installedBottles()
            var explicit = try explicitPackages()
            // Only command selectors use explicit intent to decide what will be published.
            // Keep all installed receipts and dependencies in both snapshots.
            if forApproval {
                explicit.formIntersection(CommandFamily.allCases.flatMap(\.variants))
            }
            return try JSONSerialization.data(withJSONObject: ["packages": inventory.packages,
                "dependencies": inventory.dependencies.sorted(), "explicit": explicit.sorted()], options: [.sortedKeys])
        }
    }
    func installedBottles() throws -> (packages: [[String: String]], dependencies: Set<String>) {
        let opt = try directory("opt", at: root); defer { close(opt) }
        let paths = try FileManager.default.contentsOfDirectory(atPath: base.appendingPathComponent("opt").path)
        var packages: [[String: String]] = []
        var requestedBy: [String: [String]] = [:]
        var dependencies = Set<String>()
        for name in paths.sorted() {
            guard BottlePlan.validName(name), let link = try publicLink("opt/" + name) else { throw BottlePlan.invalid() }
            let parts = link.components(separatedBy: "/")
            guard parts.count == 4, parts[0] == "..", parts[1] == "pkg", parts[2] == name,
                  PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
            let parent = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true); defer { close(parent) }
            let data = try treeRead(".irnbru-receipt.json", parent: parent, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
            let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
            guard try manifest.directory == parts[3], identity.name == name else { throw BottlePlan.invalid() }
            dependencies.formUnion(identity.dependencies.map(\.name))
            for dependency in identity.dependencies { requestedBy[dependency.name, default: []].append(name) }
            var info = stat()
            guard fstat(parent, &info) == 0 else { throw Self.failure() }
            let source: String
            switch identity.recipe {
            case "homebrew-formula-v1":
                guard let live = SandboxedFormula(name) else { throw BottlePlan.invalid() }
                source = live.source
            case "rust-toolchain-v1": source = "rustup"
            case "npm-global-v1": source = "npm"
            case "uv-python-v1": source = "uv"
            case "go-tool-v1": source = "go"
            case "cargo-tool-v1": source = "cargo"
            default: source = identity.cask_binaries == nil ? "homebrew/core" : "homebrew/cask"
            }
            var package = ["source": source, "name": name, "version": identity.version, "path": "/opt/bru/pkg/" + name + "/" + parts[3],
                "size": String(manifest.entries.reduce(0) { $0 + ($1.size ?? 0) }),
                "installedAt": String(info.st_birthtimespec.tv_sec)]
            package["goPackagePath"] = identity.goPackagePath
            package["versionScheme"] = identity.version_scheme.map { String($0) }
            if identity.recipe == "homebrew-formula-v1" {
                package["tapRevision"] = identity.bottle_tag.components(separatedBy: "-").last
                package["tapDescription"] = identity.tap_metadata?.desc
                package["tapHomepage"] = identity.tap_metadata?.homepage
            }
            if var service = identity.service {
                if service.unsupported == nil, !manifest.entries.contains(where: { $0.path == service.arguments.first && $0.kind == "file" && $0.executable == true }) {
                    service = BottleService(arguments: [], keep_alive: false, prefix_workdir: false, unsupported: "run executable")
                }
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                package["service"] = String(decoding: try encoder.encode(service), as: UTF8.self)
                package["serviceGeneration"] = manifest.generation
            }
            if let conflicts = identity.tap_conflicts, !conflicts.isEmpty { package["tapConflicts"] = conflicts.joined(separator: " ") }
            // Keep the core resolver route separate from the distribution shown in the UI.
            if identity.bottle_tag == MiseRelease.tag || identity.bottle_tag == UVRelease.tag {
                package["distribution"] = "vendor"
            }
            if identity.bottle_tag == MiseRelease.tag {
                package["customization"] = "Signed jdx/mise distribution. Tools installed through mise are outside IrnBru approval."
            } else if identity.bottle_tag == UVRelease.tag {
                package["customization"] = "Signed Astral distribution. Bru reviews explicit Python installs. Automatic downloads remain user-managed."
            } else if name == "go", (try? publicLink("bin/go")) == "bru" {
                package["customization"] = "IrnBru provides a Go launcher that reviews versioned tool installs."
            } else if name == "rustup", identity.recipe == "full-bottle-v7" {
                package["customization"] = "IrnBru provides the rustup, cargo, and rustc launchers so toolchain installs go through IrnBru’s approval flow."
            } else if name == "node", identity.keg_only != true,
                      manifest.entries.contains(where: { $0.path == "bin/npm" || $0.path == "bin/npx" }) {
                package["customization"] = "IrnBru provides launchers for Node’s npm and npx commands."
            }
            packages.append(package)
        }
        for index in packages.indices {
            packages[index]["requestedBy"] = requestedBy[packages[index]["name"]!, default: []].sorted().joined(separator: ", ")
        }
        return (packages, dependencies)
    }

    private struct Activation: Codable {
        let format: Int
        let manifests: [Data]
        let requested: String
        let links: [String: String]
        var magick: LegacyMagickSelection? = nil
        var selections: [CommandSelection]? = nil
        var previous: [Data]? = nil
        var pixbufCache: Data? = nil
        var glibIndexes: [SharedIndex: Data]? = nil // Journal key predates the GTK index.
        var upgrading: Bool? = nil
        var runtimeOwner: uid_t? = nil
        var sharedEtc: Bool? = nil
        var pythonAlias: Bool? = nil
    }
    // A snapshot binds all relevant links. Existing links are reusable only when
    // they select the same generation. Reviewed dependency transitions may replace
    // dependency links; initial installs never replace the requested package.
    public func bottleState(for plan: BottlePlan) throws -> String {
        try locked {
            try recoverBottles()
            return try bottleSnapshot(selectBottleDirectories(plan))
        }
    }
    private struct Transition {
        let previous: [BottlePlan.Generation]
        let selections: [CommandSelection]
        let pythonAlias: Bool?
        let oldLinks: [String: String]
        let state: String
    }
    public func bottleReview(_ plan: BottlePlan, job: UUID) throws -> BottleReview {
        try locked {
            try recoverBottles()
            let plan = try selectBottleDirectories(plan)
            let transition = try bottleTransition(plan)
            let current = plan.upgrading && transition.oldLinks == plan.links && transition.pythonAlias == nil && !transition.selections.contains(where: \.changed)
            if current {
                guard try plan.generations.allSatisfy({ item in
                    guard let old = transition.previous.first(where: { $0.identity.name == item.identity.name }) else { return false }
                    return try PreparedGeneration.reusableReceipt(old.data, for: item.data)
                }) else {
                    throw InstallError.message("Generation identity has different prepared contents.")
                }
            }
            var changes: [String] = []
            for item in plan.generations {
                guard let formula = SandboxedFormula(item.identity.name), let evidence = item.identity.formula_review else { continue }
                let old = transition.previous.first { $0.identity.name == item.identity.name }
                let previousCommands = old.map { formula.commandPaths(in: $0.manifest.entries) } ?? []
                let added = Set(formula.commandPaths(in: item.manifest.entries)).subtracting(previousCommands)
                if !added.isEmpty {
                    changes.append("Add command links at " + added.sorted().map { "/opt/bru/" + $0 }.joined(separator: ", "))
                }
                if let old {
                    let before = old.identity.formula_review?.hosts ?? Set([URL(string: old.identity.bottle_url)?.host].compactMap { $0 })
                    let addedHosts = evidence.hosts.subtracting(before)
                    if !addedHosts.isEmpty { changes.append("New download hosts for " + formula.name + ": " + addedHosts.sorted().joined(separator: ", ")) }
                }
            }
            var rustChanges: BottleReview.RustChanges?
            if let next = plan.generations.first, next.identity.recipe == "rust-toolchain-v1",
               let old = transition.previous.first(where: { $0.identity.name == next.identity.name }) {
                let before = RustToolchain.installedArtifacts(old.manifest)
                let after = RustToolchain.installedArtifacts(next.manifest)
                let added = after.subtracting(before).sorted()
                let removed = before.subtracting(after).sorted()
                if !added.isEmpty || !removed.isEmpty {
                    rustChanges = .init(added: added, removed: removed)
                    if !added.isEmpty { changes.append("Add " + added.joined(separator: ", ")) }
                    if !removed.isEmpty { changes.append("Remove " + removed.joined(separator: ", ")) }
                }
            }
            var review = try plan.review(job: job, state: transition.state, running: runningReplacements(plan, transition), changes: changes, previous: transition.previous.map {
                BottleReview.Package(name: $0.identity.name, version: $0.identity.version,
                    generation: $0.manifest.generation, bottleDigest: $0.identity.bottle_digest)
            }, removedDestinations: transition.oldLinks.keys.filter { plan.links[$0] == nil }.sorted().map { "/opt/bru/" + $0 }, current: current, addingPythonAlias: transition.pythonAlias == true, selectedCommands: transition.selections.selectedCommands)
            review.rustChanges = rustChanges
            return review
        }
    }
    private func bottleSnapshot(_ plan: BottlePlan) throws -> String { try bottleTransition(plan).state }
    private func bottleTransition(_ plan: BottlePlan, verifyingNext: [String: Data] = [:]) throws -> Transition {
        var previous: [BottlePlan.Generation] = []
        do {
            for item in plan.generations where plan.upgrading || BottlePlan.managesVariantCommands(item.identity.name) || !plan.requestedNames.contains(item.identity.name) {
                let name = item.identity.name
                guard let link = try publicLink("opt/" + name) else {
                    guard !plan.upgrading || !plan.requestedNames.contains(name) else { throw InstallError.message("\(name) is not installed; use bru install.") }
                    continue
                }
                let parts = link.components(separatedBy: "/")
                guard parts.count == 4, parts[0] == "..", parts[1] == "pkg", parts[2] == name,
                      PreparedGeneration.component(parts[3]) else { throw BottlePlan.invalid() }
                let fd = try treeParent(["pkg", name, parts[3], "unused"], root: root, create: false, protected: true)
                defer { close(fd) }
                let data = try treeRead(".irnbru-receipt.json", parent: fd, size: nil, mode: 0o444, limit: PreparedGeneration.maximumReceiptBytes)
                let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
                guard try manifest.directory == parts[3], identity.name == name, ["full-bottle-v2", "full-bottle-v3", "full-bottle-v4", "full-bottle-v5", "full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe) else {
                    throw InstallError.message("Legacy package layout requires an explicit migration before upgrading.")
                }
                if verifyingNext[name] != data {
                    try verifyPreparedGeneration(fd, data: data, manifest: manifest)
                }
                previous.append(.init(data: data, manifest: manifest, identity: identity))
            }
        }
        let adding = Set(plan.generations.map(\.identity.name))
        if adding.contains("cf"), try activeBundle(.cf) != nil {
            throw InstallError.conflict(["cf"], "cf conflicts with cloudflare-cli. Uninstall cloudflare-cli first.")
        }
        let selections = try commandSelections(adding: adding, requesting: plan.upgrading ? [] : Set(plan.requestedNames))
        var oldLinks = try BottlePlan.publicLinks(previous)
        var snapshot: [String: String] = [:]
        for item in plan.generations where item.identity.usesInstallRevision {
            snapshot["destination/" + item.identity.name] = try item.manifest.directory
        }
        for path in Set(plan.links.keys).union(oldLinks.keys) {
            if selections.contains(where: { $0.family.paths.contains(path) }) { continue }
            let owner = plan.linkOwners[path.precomposedStringWithCanonicalMapping.lowercased()]
            let existing: String?
            do { existing = try publicLink(path) }
            catch InstallError.occupiedPath(let conflict) where oldLinks[path] == nil {
                guard let owner else { throw InstallError.occupiedPath(conflict) }
                throw InstallError.conflict([owner], "Existing unmanaged path: /opt/bru/\(conflict)")
            }
            if let old = oldLinks[path] {
                guard existing == old || existing == BottlePlan.publishedTarget(old) else { throw InstallError.message("Managed link changed: /opt/bru/\(path).") }
                oldLinks[path] = existing
            } else {
                guard existing == nil || (!plan.upgrading && existing == plan.links[path]) else {
                    guard let owner else { throw BottlePlan.invalid() }
                    throw InstallError.conflict([owner], "Installation conflicts with /opt/bru/\(path). Use bru upgrade for installed packages.")
                }
            }
            snapshot[path] = existing ?? "absent"
        }
        for (path, target) in plan.aliases {
            let existing = try publicLink(path)
            guard existing == nil || existing == target else { throw InstallError.message("Immutable relocation alias collision: /opt/bru/\(path)") }
            snapshot[path] = existing ?? "absent"
        }
        for selection in selections {
            snapshot["selected-" + selection.family.rawValue] = selection.winner ?? "absent"
            for (path, target) in selection.before { snapshot[path] = target }
        }
        if !PixbufCache.providers.isDisjoint(with: plan.generations.map(\.identity.name)) {
            for name in PixbufCache.providers { snapshot["opt/" + name] = try publicLink("opt/" + name) ?? "absent" }
        }
        var pythonAlias: Bool?
        if plan.links["bin/python"] == nil && (plan.links["bin/python3"] != nil || oldLinks["bin/python3"] != nil) {
            let alias = try pythonAliasState()
            snapshot["python-alias"] = alias.rawValue
            if plan.links["bin/python3"] != nil && alias == .absent { pythonAlias = true }
            if plan.links["bin/python3"] == nil { pythonAlias = false }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return Transition(previous: previous, selections: selections, pythonAlias: pythonAlias, oldLinks: oldLinks, state: TreeManifest.hash(try encoder.encode(snapshot)))
    }
    private func runningReplacements(_ plan: BottlePlan, _ transition: Transition) throws -> [String] {
        var names: [String] = []
        for old in transition.previous {
            guard let next = plan.generations.first(where: { $0.identity.name == old.identity.name }),
                  next.manifest.generation != old.manifest.generation,
                  try !PreparedGeneration.reusableReceipt(old.data, for: next.data) else { continue }
            let directory = base.appendingPathComponent("pkg/" + old.identity.name + "/" + (try old.manifest.directory))
            if try Self.hasRunningProcesses(in: directory) { names.append(old.identity.name) }
        }
        return names.sorted()
    }
    public func publishBottle(_ plan: BottlePlan, source: URL, expectedState: String, runtimeOwner: uid_t = getuid(), allowedRunning: Set<String> = [], batch: Bool = false, progress: (String) -> Void = { _ in }, connected: () -> Bool) throws -> String {
        guard connected() else { throw InstallError.message("Installation requester disconnected.") }
        try preflightBottles(plan.generations.map { $0.identity.name }, requireInstalled: plan.upgrading ? Set(plan.requestedNames) : [])
        // No links change during sealing. Retained generations are safe if later
        // checks fail; activation checks every dependency receipt again under lock.
        let prepared = plan
        let plan = try locked { try selectBottleDirectories(prepared) }
        var sealed: [String: Data] = [:], blocked: [String: String] = [:]
        // Dependencies precede consumers. Propagate a failed seal only to roots
        // that need it, retaining the other approved files from this worker.
        for (index, (input, item)) in zip(prepared.generations, plan.generations).enumerated() {
            guard connected() else { throw InstallError.message("Installation requester disconnected.") }
            let name = item.identity.name
            if let failure = item.identity.dependencies.compactMap({ blocked[$0.name] }).first {
                blocked[name] = failure
                continue
            }
            progress("Verifying and installing \(name) (\(index + 1) of \(plan.generations.count))…")
            let directory = source.appendingPathComponent("pkg/\(name)/\(try input.manifest.directory)")
            do {
                sealed[name] = try sealPreparedGeneration(source: directory, manifest: item.data).receipt
            } catch {
                guard batch || plan.requestedNames.count > 1 else { throw error }
                blocked[name] = "\(name) — \(error.localizedDescription)"
            }
        }
        let roots = plan.requestedNames.filter { blocked[$0] == nil }
        let outcome = PartialInstallation(succeeded: roots, failures: plan.requestedNames.compactMap { name in
            blocked[name].map { "Skipped \(name) — " + $0 }
        }, upgrading: plan.upgrading)
        guard !roots.isEmpty else { throw outcome }
        var needed = Set(roots)
        for item in plan.generations.reversed() where needed.contains(item.identity.name) {
            needed.formUnion(item.identity.dependencies.map(\.name))
        }
        let receipts = plan.generations.compactMap { needed.contains($0.identity.name) ? sealed[$0.identity.name] : nil }
        let installed = receipts == plan.generations.map(\.data) ? plan
            : try BottlePlan(requested: roots.joined(separator: "\n"), manifests: receipts, upgrading: plan.upgrading)
        progress("Checking installed files and activating commands…")
        let result: String = try locked {
            try recoverBottles()
            // Check the full approved snapshot even when only a subset can activate.
            // An exact receipt binds the name, directory and every file. Verify shared
            // generations once, in the incoming pass below, under this same lock.
            // Only defer survivors, so skipped roots still get their full state check.
            let incoming = Dictionary(uniqueKeysWithValues: installed.generations.map { ($0.identity.name, $0.data) })
            let approved = try bottleTransition(plan, verifyingNext: incoming)
            guard connected(), approved.state == expectedState else { throw InstallError.message("Installation state changed; approval expired.") }
            let transition = blocked.isEmpty ? approved : try bottleTransition(installed, verifyingNext: incoming)
            // Dropping a root must never select a different command provider or
            // remove a public link that the original plan intended to keep.
            guard installed.links.allSatisfy({ plan.links[$0.key] == $0.value }),
                  installed.aliases.allSatisfy({ plan.aliases[$0.key] == $0.value }),
                  transition.selections.allSatisfy(approved.selections.contains),
                  transition.pythonAlias == nil || transition.pythonAlias == approved.pythonAlias,
                  transition.oldLinks.keys.allSatisfy({ installed.links[$0] != nil || plan.links[$0] == nil })
            else { throw InstallError.message("Package selection changed. Review the remaining packages separately.") }
            try verifyBottleGenerations(installed)
            let unapproved = try runningReplacements(installed, transition).filter { !allowedRunning.contains($0) }
            guard unapproved.isEmpty else {
                let action = plan.upgrading
                    ? "Retry the upgrade and confirm, or use bru upgrade --allow-running."
                    : "Stop the listed processes and retry the installation."
                throw InstallError.message("Running packages: " + unapproved.joined(separator: ", ") + ". " + action)
            }
            _ = try explicitPackages(after: installed)
            let cache = try pixbufCache(installing: installed.generations, removing: [])
            let changedLinks = Set(installed.links.keys).union(transition.oldLinks.keys).filter {
                installed.links[$0] != transition.oldLinks[$0]
            }
            let indexes = try sharedIndexes(installing: installed.generations, removing: [], changes: changedLinks)
            try installConfiguration(installed, previous: transition.previous, publish: false)
            try installTapState(installed, user: runtimeOwner, publish: false)
            let record = Activation(format: transition.selections.isEmpty ? 2 : 3, manifests: receipts, requested: installed.requested,
                                    links: installed.links, selections: transition.selections, previous: transition.previous.map(\.data), pixbufCache: cache, glibIndexes: indexes, upgrading: installed.upgrading, runtimeOwner: runtimeOwner, sharedEtc: true, pythonAlias: transition.pythonAlias)
            let tooLarge = InstallError.message("Package recovery journal exceeds 1 GiB. Try smaller batches.")
            // Reject oversized receipts before allocating their base64 representation.
            // The exact check also covers the public link map, indexes and JSON framing.
            let payload = (record.manifests + (record.previous ?? [])).reduce(0) {
                $0 + 4 * (($1.count + 2) / 3)
            }
            guard payload <= BottlePlan.maximumJournalBytes else { throw tooLarge }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let data = try encoder.encode(record)
            guard data.count <= BottlePlan.maximumJournalBytes else { throw tooLarge }
            // Durable approval commit point. Recovery only rolls this exact plan forward.
            guard connected() else { throw InstallError.message("Installation approval was withdrawn before activation.") }
            let temporary = ".bottle-approval-" + UUID().uuidString
            try treeWrite(temporary, parent: root, bytes: data, mode: 0o400)
            guard renameat(root, temporary, root, ".bottle-activation.json") == 0,
                  fsync(root) == 0 else { throw Self.failure() }
            try recoverBottles()
            if let item = installed.generations.first {
                if let path = item.identity.goPackagePath { return "Installed \(path)@\(item.identity.version)." }
                if item.identity.recipe == "uv-python-v1" {
                    return "Installed CPython \(item.identity.version) at /opt/bru/opt/\(item.identity.name)."
                }
                if item.identity.recipe == "cargo-tool-v1" {
                    return "Installed \(item.identity.name.dropFirst("cargo.".count))@\(item.identity.version)."
                }
            }
            return "\(installed.upgrading ? "Upgraded" : "Installed") \(installed.requestedNames.joined(separator: ", ")) and protected dependency generations."
        }
        if !blocked.isEmpty { throw outcome }
        return result
    }
    private func verifyBottleGenerations(_ plan: BottlePlan) throws {
        for item in plan.generations {
            let parts = ["pkg", item.identity.name, try item.manifest.directory, "unused"]
            let fd = try treeParent(parts, root: root, create: false, protected: true); defer { close(fd) }
            try verifyPreparedGeneration(fd, data: item.data, manifest: item.manifest)
        }
    }
    func recoverBottles() throws {
        var info = stat()
        guard fstatat(root, ".bottle-activation.json", &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            guard errno == ENOENT else { throw Self.failure() }; return
        }
        let data = try treeRead(".bottle-activation.json", parent: root, size: nil, mode: 0o400, limit: BottlePlan.maximumJournalBytes)
        let journal = try JSONDecoder().decode(Activation.self, from: data)
        let plan = try BottlePlan(requested: journal.requested, manifests: journal.manifests, upgrading: journal.upgrading ?? false)
        guard [1, 2, 3].contains(journal.format), try (journal.links == plan.links || journal.links == BottlePlan.publicLinks(plan.generations)),
              (journal.format == 3) == !(journal.selections ?? []).isEmpty,
              journal.format >= 2 || (journal.previous == nil && journal.upgrading == nil) else { throw BottlePlan.invalid() }
        let selections = try CommandSelection.restoring(journal.selections, legacy: journal.magick)
        // Rebuild from this journal, never from a prior verification. The incoming
        // pass below must still read every retained generation after a restart.
        let incoming = Dictionary(uniqueKeysWithValues: plan.generations.map { ($0.identity.name, $0.data) })
        let previous = try (journal.previous ?? []).map { data -> BottlePlan.Generation in
            let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
            guard (plan.upgrading || !plan.requestedNames.contains(identity.name) || selections.contains(where: { $0.family.variants.contains(identity.name) })), let next = incoming[identity.name],
                  ["full-bottle-v2", "full-bottle-v3", "full-bottle-v4", "full-bottle-v5", "full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe) else { throw BottlePlan.invalid() }
            if next != data {
                let fd = try treeParent(["pkg", identity.name, try manifest.directory, "unused"], root: root, create: false, protected: true)
                defer { close(fd) }
                try verifyPreparedGeneration(fd, data: data, manifest: manifest)
            }
            return .init(data: data, manifest: manifest, identity: identity)
        }
        let explicit = try explicitPackages(after: plan)
        let oldLinks = try BottlePlan.publicLinks(previous)
        try verifyBottleGenerations(plan)
        if let user = journal.runtimeOwner { try installTapState(plan, user: user, publish: true) }
        if journal.sharedEtc == true { try installConfiguration(plan, previous: previous, publish: true) }
        // Relocation aliases are immutable and retained with their generations, never upgraded in place.
        for (path, target) in plan.aliases.sorted(by: { $0.key < $1.key }) {
            let existing = try publicLink(path)
            guard existing == nil || existing == target else { throw BottlePlan.invalid() }
            if existing != nil { continue }
            let parts = path.components(separatedBy: "/")
            let parent = try treeParent(parts, root: root, create: true, protected: true); defer { close(parent) }
            guard symlinkat(target, parent, parts.last!) == 0, fsync(parent) == 0 else { throw Self.failure() }
        }
        let paths = Set(journal.links.keys).union(oldLinks.keys).filter { path in !selections.contains(where: { $0.family.paths.contains(path) }) }.sorted()
        // Recovery accepts only the approved old target or the exact committed new one.
        for path in paths {
            let existing = try publicLink(path)
            guard existing == oldLinks[path] || existing == oldLinks[path].map(BottlePlan.publishedTarget) || existing == journal.links[path] else { throw BottlePlan.invalid() }
        }
        for path in paths {
            let target = journal.links[path]
            if try publicLink(path) == target { continue }
            try replacePublicLink(path, target: target)
        }
        if let enabled = journal.pythonAlias {
            guard journal.links["bin/python"] == nil,
                  enabled ? journal.links["bin/python3"] != nil : oldLinks["bin/python3"] != nil && journal.links["bin/python3"] == nil else { throw BottlePlan.invalid() }
            try publishPythonAlias(enabled)
        }
        try publishCommands(selections)
        try publishPixbufCache(journal.pixbufCache)
        try publishSharedIndexes(journal.glibIndexes)
        try saveExplicitPackages(explicit)
        guard unlinkat(root, ".bottle-activation.json", 0) == 0, fsync(root) == 0 else { throw Self.failure() }
    }
    func replacePublicLink(_ path: String, target: String?) throws {
        let parts = path.components(separatedBy: "/")
        let parent = try treeParent(parts, root: root, create: true, protected: true); defer { close(parent) }
        if let target {
            let temporary = ".bru-link-" + UUID().uuidString
            guard symlinkat(target, parent, temporary) == 0 else { throw Self.failure() }
            guard renameat(parent, temporary, parent, parts.last!) == 0 else {
                unlinkat(parent, temporary, 0); throw Self.failure()
            }
        } else {
            guard unlinkat(parent, parts.last!, 0) == 0 else { throw Self.failure() }
        }
        guard fsync(parent) == 0 else { throw Self.failure() }
    }
    func publicLink(_ path: String) throws -> String? {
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
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.occupiedPath(path) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = readlinkat(parent, parts.last!, &buffer, buffer.count)
        guard count > 0, count < buffer.count, let target = String(bytes: buffer.prefix(count), encoding: .utf8) else { throw Self.failure() }
        return target
    }
}
