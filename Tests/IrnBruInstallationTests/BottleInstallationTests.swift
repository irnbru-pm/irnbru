import Foundation
import Darwin
import Testing
import CProcessInfo
@testable import IrnBruInstallation

@Test func workerFootprintCanBeInspectedAndFailsClosedForMissingProcess() {
    #expect(av_package_worker_footprint(getpid()) > 0)
    #expect(av_package_worker_footprint(-1) == -1)
}

private func bottle(_ name: String = "example", dependency: (String, String)? = nil, command: String? = nil,
                    content: Data = Data("hello".utf8)) throws -> Data {
    let hash = String(repeating: "a", count: 64)
    let identity = try JSONSerialization.data(withJSONObject: [
        "recipe": "full-bottle-v2", "name": name, "version": "1.0", "bottle_tag": "arm64_tahoe",
        "bottle_digest": hash, "bottle_url": "https://ghcr.io/v2/homebrew/core/\(name)/blobs/sha256:" + hash,
        "metadata_digest": hash, "dependencies": dependency.map { [["name": $0.0, "generation": $0.1]] } ?? []
    ], options: [.sortedKeys])
    return try JSONSerialization.data(withJSONObject: ["format": 1, "identity": String(decoding: identity, as: UTF8.self),
        "entries": [["path": "bin", "kind": "directory"], ["path": "bin/\(command ?? name)", "kind": "file",
            "size": content.count, "digest": TreeManifest.hash(content), "executable": true]]])
}
@Test func approvalBindsContentsStateJobAndConnectionAndIsOneUse() throws {
    let data = try bottle(), plan = try BottlePlan(requested: "example", manifests: [data])
    let job = UUID(), connection = UUID()
    let review = try plan.review(job: job, state: "state")
    #expect(review.digest != (try plan.review(job: UUID(), state: "state")).digest)
    #expect(review.digest != (try plan.review(job: job, state: "changed")).digest)
    let different = try BottlePlan(requested: "example", manifests: [bottle(content: Data("changed".utf8))])
    #expect(review.digest != (try different.review(job: job, state: "state")).digest)
    for mismatch in 0..<4 {
        var permit = BottleApproval(review: review, connection: connection)
        #expect(throws: (any Error).self) {
            try permit.consume(job: mismatch == 0 ? UUID().uuidString : job.uuidString,
                digest: mismatch == 1 ? "wrong" : review.digest, connection: mismatch == 2 ? UUID() : connection,
                connected: mismatch != 3)
        }
        #expect(throws: (any Error).self) {
            try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true)
        }
    }
    var permit = BottleApproval(review: review, connection: connection)
    try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true)
    #expect(throws: (any Error).self) { try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true) }
}
@Test func planRejectsMissingOrUnrelatedDependenciesAndIsotopes() throws {
    let dependency = try bottle("dependency")
    let generation = try PreparedGeneration.decode(dependency).generation
    let parent = try bottle(dependency: ("dependency", generation))
    let good = try BottlePlan(requested: "example", manifests: [parent, dependency])
    #expect(good.generations.map(\.identity.name) == ["dependency", "example"])
    #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [parent]) }
    #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [bottle(), dependency]) }
    for name in ["bru", "gh", "awscli"] {
        #expect(throws: (any Error).self) { try BottlePlan(requested: name, manifests: [bottle(name)]) }
        #expect(throws: (any Error).self) { try BottlePlan(requested: "jq", manifests: [bottle("jq"), bottle(name)]) }
    }
}
@Test func batchInstallPublishesSharedDependencyOnceAndKeepsBothRootsListed() throws {
    try fixture { _, store, source, _ in
        let shared = try bottle("shared")
        let generation = try PreparedGeneration.decode(shared).generation
        let manifests = try [bottle("first", dependency: ("shared", generation)),
                             bottle("second", dependency: ("shared", generation)), shared]
        let batch = try BottlePlan(requested: "first\nsecond", manifests: manifests)
        #expect(batch.generations.map(\.identity.name) == ["shared", "first", "second"])
        #expect(throws: (any Error).self) { try BottlePlan(requested: "first", manifests: manifests) }
        for item in batch.generations {
            let directory = source.appendingPathComponent("pkg/\(item.identity.name)/\(item.manifest.generation)/bin")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: directory.appendingPathComponent(item.identity.name))
        }
        let review = try store.bottleReview(batch, job: UUID())
        var messages: [String] = []
        _ = try store.publishBottle(batch, source: source, expectedState: review.state,
                                    progress: { messages.append($0) }) { true }
        #expect(messages == [
            "Verifying and installing shared (1 of 3)…",
            "Verifying and installing first (2 of 3)…",
            "Verifying and installing second (3 of 3)…",
            "Checking installed files and activating commands…",
        ])
        #expect(try store.locked { try store.explicitPackages() } == ["first", "second"])
    }
}

private func fixture(content: Data = Data("hello".utf8), _ action: (URL, InstallationStore, URL, BottlePlan) throws -> Void) throws {
    let pointer = try #require(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(pointer) }
    let root = URL(fileURLWithPath: String(cString: pointer)).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try bottle(content: content), plan = try BottlePlan(requested: "example", manifests: [data])
    let source = root.appendingPathComponent("source")
    let package = source.appendingPathComponent("pkg/example/\(plan.generations[0].manifest.generation)/bin")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try content.write(to: package.appendingPathComponent("example"))
    let store = try InstallationStore(base: root.appendingPathComponent("store"), owner: getuid(), catalog: .current, verify: { _ in })
    try action(root, store, source, plan)
}
@Test func publishesCompleteGenerationAndConflictSafeLinks() throws {
    try fixture { root, store, source, plan in
        let state = try store.bottleState(for: plan)
        _ = try store.publishBottle(plan, source: source, expectedState: state) { true }
        let command = root.appendingPathComponent("store/bin/example")
        #expect(try Data(contentsOf: command) == Data("hello".utf8))
        #expect(try store.bottleState(for: plan) != state)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: state) { true } }
    }
}

@Test func ordinaryCfFormulaRetainsItsOwnInstallAndRemoval() throws {
    try fixture { _, store, source, _ in
        let plan = try BottlePlan(requested: "cf", manifests: [bottle("cf")])
        let generation = plan.generations[0].manifest.generation
        let bin = source.appending(path: "pkg/cf/\(generation)/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: bin.appending(path: "cf"))

        let state = try store.bottleState(for: plan)
        _ = try store.publishBottle(plan, source: source, expectedState: state) { true }
        #expect(try store.bundleState(.cf).installed == nil)
        #expect(try store.removalPlan(["cloudflare-cli"]).items.isEmpty)

        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let archive = project.appending(path: "Build/release-verification/cf/cf-darwin-arm64.tar.gz")
        if FileManager.default.fileExists(atPath: archive.path) {
            let data = try Data(contentsOf: archive)
            let error = #expect(throws: InstallError.self) {
                try store.publishBundle(.cf, archive: data, replacing: nil)
            }
            #expect(error?.localizedDescription == "cloudflare-cli conflicts with cf. Uninstall cf first.")
        }

        let removal = try store.removalPlan(["cf"])
        #expect(removal.items.map(\.name) == ["cf"])
        _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
        #expect(try store.publicLink("bin/cf") == nil)
    }
}

@Test func publishesUpgradesAndRemovesVersionedPostgreSQLLinks() throws {
    try fixture { root, store, source, _ in
        let hash = String(repeating: "a", count: 64)
        let files = ["bin/initdb", "bin/psql", "include/postgresql/server/postgres.h", "lib/postgresql/plpgsql.dylib", "share/postgresql/extension/plpgsql.control"]
        let directories = ["bin", "include", "include/postgresql", "include/postgresql/server", "lib", "lib/postgresql", "share", "share/postgresql", "share/postgresql/extension"]
        func prepared(_ name: String, _ version: String, links: Bool = true) throws -> Data {
            let content = Data(version.utf8)
            var identity: [String: Any] = [
                "recipe": "full-bottle-v7", "name": name, "version": version, "bottle_tag": "arm64_tahoe",
                "bottle_url": "https://ghcr.io/v2/homebrew/core/\(name)/blobs/sha256:" + hash,
                "bottle_digest": hash, "metadata_digest": hash, "preparation_digest": hash,
                "keg_only": true, "dependencies": []
            ]
            if links { identity["postgresql_links"] = true }
            let encoded = try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys])
            let generation = source.appendingPathComponent("pkg/\(name)/\(version)")
            for path in directories {
                try FileManager.default.createDirectory(at: generation.appendingPathComponent(path), withIntermediateDirectories: true)
            }
            for path in files { try content.write(to: generation.appendingPathComponent(path)) }
            var entries: [[String: Any]] = directories.map { ["path": $0, "kind": "directory"] }
            entries += files.map { ["path": $0, "kind": "file", "size": content.count,
                                    "digest": TreeManifest.hash(content), "executable": $0.hasPrefix("bin/")] }
            return try JSONSerialization.data(withJSONObject: ["format": 1, "identity": String(decoding: encoded, as: UTF8.self), "entries": entries])
        }
        let old = try prepared("postgresql@17", "17.11")
        let other = try prepared("postgresql@18", "18.7")
        let first = try BottlePlan(requested: "postgresql@17\npostgresql@18", manifests: [old, other])
        let review = try store.bottleReview(first, job: UUID())
        #expect(review.destinations.contains("/opt/bru/bin/psql-17"))
        _ = try store.publishBottle(first, source: source, expectedState: review.state) { true }
        let storeRoot = root.appendingPathComponent("store")
        let links17 = ["bin/initdb-17", "bin/psql-17", "include/postgresql@17/server/postgres.h",
                       "lib/postgresql@17/plpgsql.dylib", "share/postgresql@17/extension/plpgsql.control"]
        for path in links17 {
            #expect(try Data(contentsOf: storeRoot.appendingPathComponent(path)) == Data("17.11".utf8))
        }
        #expect(!FileManager.default.fileExists(atPath: storeRoot.appendingPathComponent("bin/psql").path))
        let upgrade = try BottlePlan(requested: "postgresql@17", manifests: [prepared("postgresql@17", "17.12")], upgrading: true)
        _ = try store.publishBottle(upgrade, source: source, expectedState: store.bottleState(for: upgrade)) { true }
        for path in links17 {
            #expect(try Data(contentsOf: storeRoot.appendingPathComponent(path)) == Data("17.12".utf8))
        }
        let removal = try store.removalPlan(["postgresql@17"])
        _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
        for path in links17 { #expect(!FileManager.default.fileExists(atPath: storeRoot.appendingPathComponent(path).path)) }
        #expect(try Data(contentsOf: storeRoot.appendingPathComponent("bin/psql-18")) == Data("18.7".utf8))
        #expect(throws: (any Error).self) { try PreparedGeneration.decode(prepared("example", "17.12")) }
        let plain = try BottlePlan(requested: "postgresql@16", manifests: [prepared("postgresql@16", "16.12", links: false)])
        #expect(Set(plain.links.keys) == ["opt/postgresql@16"])
    }
}

@Test func cancellationAndChangedStateCannotActivate() throws {
    try fixture { root, store, source, plan in
        let state = try store.bottleState(for: plan)
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: state) { false } }
        let bin = root.appendingPathComponent("store/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("unrelated".utf8).write(to: bin.appendingPathComponent("example"))
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: state) { true } }
        #expect(try Data(contentsOf: bin.appendingPathComponent("example")) == Data("unrelated".utf8))
    }
}
@Test func durableApprovalRecoveryFinishesOnlyRecordedLinks() throws {
    try fixture { root, store, source, plan in
        let entry = plan.generations[0]
        _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/example/\(entry.manifest.generation)"), manifest: entry.data)
        struct Journal: Encodable { let format = 1; let manifests: [Data]; let requested: String; let links: [String: String] }
        let data = try JSONEncoder().encode(Journal(manifests: [entry.data], requested: "example", links: plan.links))
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: data, mode: 0o400)
        _ = try store.bottleState(for: plan)
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/example")) == Data("hello".utf8))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

@Test func rejectsSourceAncestorSymlinkBeforePublication() throws {
    try fixture { root, store, source, plan in
        let state = try store.bottleState(for: plan)
        let pkg = source.appendingPathComponent("pkg"), moved = root.appendingPathComponent("elsewhere")
        try FileManager.default.moveItem(at: pkg, to: moved)
        try FileManager.default.createSymbolicLink(at: pkg, withDestinationURL: moved)
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: state) { true } }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/example").path))
    }
}
@Test func rejectsReservedCommandPublication() throws {
    for path in ["bin/bru", "bin/bru-gpg", "bin/gh", "bin/aws"] {
        let data = try bottle()
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var entries = try #require(json["entries"] as? [[String: Any]])
        entries[1]["path"] = path
        json["entries"] = entries
        let changed = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [changed]) }
    }
}

@Test func publishesLegacyConfigurationAndKeepsVariableDataInKeg() throws {
    try fixture { root, store, source, original in
        let generation = original.generations[0]
        var json = try #require(JSONSerialization.jsonObject(with: generation.data) as? [String: Any])
        var entries = try #require(json["entries"] as? [[String: Any]])
        let content = Data("supplied defaults".utf8)
        let package = source.appendingPathComponent("pkg/example/\(generation.manifest.generation)")
        for directory in ["etc.example", "var.example", "var.example/example"] {
            entries.append(["path": directory, "kind": "directory"])
            try FileManager.default.createDirectory(at: package.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        for path in ["etc.example/example.conf", "var.example/example/seed"] {
            entries.append(["path": path, "kind": "file", "size": content.count,
                            "digest": TreeManifest.hash(content), "executable": false])
            try content.write(to: package.appendingPathComponent(path))
        }
        json["entries"] = entries
        let plan = try BottlePlan(requested: "example", manifests: [JSONSerialization.data(withJSONObject: json)])
        let review = try plan.review(job: UUID(), state: "state")
        #expect(review.destinations.contains("/opt/bru/etc/example.conf"))
        #expect(review.destinations.allSatisfy { $0.hasPrefix("/opt/bru/") })
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/etc/example.conf")) == content)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/var").path))
        for path in ["etc.example/example.conf", "var.example/example/seed"] {
            let published = root.appendingPathComponent("store/pkg/example/\(generation.manifest.generation)/" + path)
            #expect(try Data(contentsOf: published) == content)
            var info = stat()
            #expect(stat(published.path, &info) == 0)
            #expect(info.st_mode & 0o777 == 0o444)
        }
    }
}

@Test func sharedConfigurationUpgradePreservesEdits() throws {
    try fixture { root, store, source, original in
        func addDefaults(_ plan: BottlePlan, _ defaults: String) throws -> BottlePlan {
            let generation = plan.generations[0]
            var object = try #require(JSONSerialization.jsonObject(with: generation.data) as? [String: Any])
            var entries = try #require(object["entries"] as? [[String: Any]])
            let directory = source.appendingPathComponent("pkg/example/\(generation.manifest.generation)/etc")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            entries.append(["path": "etc", "kind": "directory"])
            let bytes = Data(defaults.utf8)
            for name in ["unchanged", "edited"] {
                try bytes.write(to: directory.appendingPathComponent(name))
                entries.append(["path": "etc/" + name, "kind": "file", "digest": TreeManifest.hash(bytes),
                                "executable": false, "size": bytes.count])
            }
            object["entries"] = entries
            return try BottlePlan(requested: "example", manifests: [JSONSerialization.data(withJSONObject: object)], upgrading: plan.upgrading)
        }
        let first = try addDefaults(original, "old")
        _ = try store.publishBottle(first, source: source, expectedState: store.bottleState(for: first)) { true }
        let live = root.appendingPathComponent("store/etc")
        try Data("mine".utf8).write(to: live.appendingPathComponent("edited"))
        let second = try addDefaults(upgradeFixture(first, source: source), "new")
        _ = try store.publishBottle(second, source: source, expectedState: store.bottleState(for: second)) { true }
        for (name, value) in [("unchanged", "new"), ("edited", "mine"), ("edited.default", "new")] {
            #expect(try Data(contentsOf: live.appendingPathComponent(name)) == Data(value.utf8))
        }
        try Data("old".utf8).write(to: live.appendingPathComponent("edited"))
        let third = try addDefaults(upgradeFixture(second, source: source, version: "3.0"), "latest")
        _ = try store.publishBottle(third, source: source, expectedState: store.bottleState(for: third)) { true }
        #expect(try Data(contentsOf: live.appendingPathComponent("edited")) == Data("latest".utf8))
    }
}

@Test func clangUsesSystemConfigurationAndPublishesOnlyTemplates() throws {
    func plan(_ name: String, _ target: String) throws -> BottlePlan {
        var object = try #require(JSONSerialization.jsonObject(with: versionedBottle(name)) as? [String: Any])
        var entries = try #require(object["entries"] as? [[String: Any]])
        entries += [["path": "etc", "kind": "directory"],
                    ["path": "etc/clang", "kind": "symlink", "target": target],
                    ["path": "etc.example", "kind": "directory"],
                    ["path": "etc.example/clang", "kind": "directory"]]
        object["entries"] = entries
        return try BottlePlan(requested: name, manifests: [JSONSerialization.data(withJSONObject: object)])
    }
    let llvm = try plan("llvm@22", "/etc/clang")
    #expect(llvm.configuration["etc/clang"]?.kind == "directory")
    #expect(throws: (any Error).self) { try plan("example", "/etc/clang") }
    #expect(throws: (any Error).self) { try plan("llvm", "/etc/other") }
}

@Test func bottledLinkCanUseConfigurationSuppliedByDependency() throws {
    func append(_ entries: [[String: Any]], to data: Data) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["entries"] = try #require(object["entries"] as? [[String: Any]]) + entries
        return try JSONSerialization.data(withJSONObject: object)
    }
    let dependency = try bottle("certs")
    let supplied = try append([["kind": "directory", "path": "etc"],
                               ["kind": "file", "path": "etc/cert.pem", "size": 0,
                                "digest": TreeManifest.hash(Data()), "executable": false]], to: dependency)
    let consumer = try bottle(dependency: ("certs", PreparedGeneration.decode(supplied).generation))
    let linked = try append([["kind": "symlink", "path": "bin/cacert.pem", "target": "../../../../etc/cert.pem"]], to: consumer)
    let plan = try BottlePlan(requested: "example", manifests: [supplied, linked])
    #expect(plan.configuration["etc/cert.pem"]?.owner == "certs")
    #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [dependency, linked]) }
}

@Test func jqUsesOrdinaryBottlePlan() throws {
    let plan = try BottlePlan(requested: "jq", manifests: [bottle("jq")])
    #expect(plan.links["bin/jq"] == "../pkg/jq/\(plan.generations[0].manifest.generation)/bin/jq")
}

@Test func legacyRecipeRemainsReadableButCannotAuthorizeNewPublication() throws {
    let data = try bottle("example")
    let legacy = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "full-bottle-v2", with: "full-bottle-v1").utf8)
    _ = try PreparedGeneration.decode(legacy)
    #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [legacy]) }
}

private func upgradeFixture(_ original: BottlePlan, source: URL, name: String = "example", version: String = "2.0", removedCommand: Bool = false) throws -> BottlePlan {
    let content = Data("new contents".utf8)
    var object = try #require(JSONSerialization.jsonObject(with: bottle(name, content: content)) as? [String: Any])
    let identityText = try #require(object["identity"] as? String)
    var identity = try #require(JSONSerialization.jsonObject(with: Data(identityText.utf8)) as? [String: Any])
    identity["version"] = version
    object["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
    if removedCommand {
        var entries = try #require(object["entries"] as? [[String: Any]])
        entries[1]["path"] = "bin/new-command"
        object["entries"] = entries
    }
    let data = try JSONSerialization.data(withJSONObject: object)
    let plan = try BottlePlan(requested: name, manifests: [data], upgrading: true)
    let directory = source.appendingPathComponent("pkg/\(name)/\(plan.generations[0].manifest.generation)/bin")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try content.write(to: directory.appendingPathComponent(removedCommand ? "new-command" : name))
    return plan
}

@Test(arguments: ["managed", "existing-file", "existing-link", "replaced-link"])
func pythonAliasSurvivesUpgradeAndOnlyOwnedAliasIsRemoved(_ scenario: String) throws {
    try fixture { root, store, source, original in
        let name = "python3"
        let plan = try BottlePlan(requested: name, manifests: [bottle(name)])
        let directory = source.appendingPathComponent("pkg/python3/\(plan.generations[0].manifest.generation)/bin")
        let bin = root.appendingPathComponent("store/bin")
        let alias = bin.appendingPathComponent("python")
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: directory.appendingPathComponent(name))
        if scenario == "existing-file" { try Data("local".utf8).write(to: alias) }
        if scenario == "existing-link" { try files.createSymbolicLink(atPath: alias.path, withDestinationPath: name) }

        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        if scenario == "replaced-link" {
            try files.removeItem(at: alias)
            try files.createSymbolicLink(atPath: alias.path, withDestinationPath: name)
        }
        if scenario != "existing-file" {
            #expect(try files.destinationOfSymbolicLink(atPath: alias.path) == "python3")
            #expect(try Data(contentsOf: alias) == Data("hello".utf8))
        }
        let upgrade = try upgradeFixture(original, source: source, name: name)
        _ = try store.publishBottle(upgrade, source: source, expectedState: store.bottleState(for: upgrade)) { true }
        #expect(try Data(contentsOf: alias) == Data((scenario == "existing-file" ? "local" : "new contents").utf8))
        let removal = try store.removalPlan([name])
        #expect(try removal.review(job: UUID()).removedDestinations.contains("/opt/bru/bin/python") == (scenario == "managed"))
        _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
        let remaining = try files.contentsOfDirectory(atPath: bin.path)
        #expect(!remaining.contains(name))
        #expect(remaining.contains("python") == (scenario != "managed"))
        if scenario == "existing-file" { #expect(try Data(contentsOf: alias) == Data("local".utf8)) }
        if scenario.hasSuffix("-link") { #expect(try files.destinationOfSymbolicLink(atPath: alias.path) == name) }
    }
}

@Test func upgradeReplacesOnlyOwnedLinksAndRetainsOldGeneration() throws {
    try fixture { root, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let oldCommand = root.appendingPathComponent("store/pkg/example/\(original.generations[0].manifest.generation)/bin/example")
        let plan = try upgradeFixture(original, source: source, removedCommand: true)
        let review = try store.bottleReview(plan, job: UUID())
        #expect(review.upgrading)
        #expect(review.previous.first?.version == "1.0")
        #expect(review.removedDestinations == ["/opt/bru/bin/example"])
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        #expect(try Data(contentsOf: oldCommand) == Data("hello".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/new-command")) == Data("new contents".utf8))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/example").path))
        #expect(try store.bottleReview(plan, job: UUID()).current)
    }
}

@Test func installCannotUpgradeAndUpgradeCannotInstall() throws {
    try fixture { _, store, source, original in
        let plan = try upgradeFixture(original, source: source)
        #expect(throws: (any Error).self) { try store.bottleState(for: plan) }
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let install = try BottlePlan(requested: "example", manifests: plan.generations.map(\.data))
        #expect(throws: (any Error).self) { try store.bottleState(for: install) }
        let job = UUID()
        #expect(try plan.review(job: job, state: "same").digest != install.review(job: job, state: "same").digest)
    }
}

@Test func upgradeRejectsUnmanagedConflictsAndStaleApproval() throws {
    try fixture { root, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let plan = try upgradeFixture(original, source: source, removedCommand: true)
        let review = try store.bottleReview(plan, job: UUID())
        let conflict = root.appendingPathComponent("store/bin/new-command")
        try FileManager.default.createSymbolicLink(atPath: conflict.path, withDestinationPath: "../unrelated")
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: review.state) { true } }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: conflict.path) == "../unrelated")
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/example")) == Data("hello".utf8))
    }
}

@Test func upgradeRecoveryHandlesPartiallySwitchedAndRetiredLinks() throws {
    try fixture { root, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let plan = try upgradeFixture(original, source: source, removedCommand: true)
        let item = plan.generations[0]
        _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/example/\(item.manifest.generation)"), manifest: item.data)
        struct Journal: Encodable {
            let format = 2; let upgrading = true
            let manifests: [Data]; let requested = "example"; let links: [String: String]; let previous: [Data]
        }
        let journal = Journal(manifests: [item.data], links: plan.links, previous: original.generations.map(\.data))
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: JSONEncoder().encode(journal), mode: 0o400)
        try FileManager.default.removeItem(at: root.appendingPathComponent("store/bin/example"))
        _ = try store.bottleInventory()
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/new-command")) == Data("new contents".utf8))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

@Test func runningExecutableDefersUpgradeWithoutChangingLinks() throws {
    try fixture(content: Data(contentsOf: URL(fileURLWithPath: "/bin/sleep"))) { root, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let process = Process()
        process.executableURL = root.appendingPathComponent("store/pkg/example/\(original.generations[0].manifest.generation)/bin/example")
        process.arguments = ["30"]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        let plan = try upgradeFixture(original, source: source)
        let review = try store.bottleReview(plan, job: UUID())
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: review.state) { true } }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("store/bin/example").path) == original.links["bin/example"])
        #expect(review.running == ["example"])
        _ = try store.publishBottle(plan, source: source, expectedState: review.state, allowedRunning: ["example"]) { true }
    }
}

@Test func upgradingDependencyClosureRetainsPreviousDependencies() throws {
    try fixture { root, store, source, original in
        func preparePair(_ version: String, upgrading: Bool) throws -> BottlePlan {
            let content = Data(version.utf8)
            let dep = try bottle("dependency", content: content)
            var depJSON = try #require(JSONSerialization.jsonObject(with: dep) as? [String: Any])
            let descriptor = try #require(depJSON["identity"] as? String)
            depJSON["identity"] = descriptor.replacingOccurrences(of: "1.0", with: version)
            let dependency = try JSONSerialization.data(withJSONObject: depJSON)
            let generation = try PreparedGeneration.decode(dependency).generation
            let parent = try bottle("example", dependency: ("dependency", generation), content: content)
            let plan = try BottlePlan(requested: upgrading ? "example\ndependency" : "example", manifests: [parent, dependency], upgrading: upgrading)
            for item in plan.generations {
                let directory = source.appendingPathComponent("pkg/\(item.identity.name)/\(item.manifest.generation)/bin")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try content.write(to: directory.appendingPathComponent(item.identity.name))
            }
            return plan
        }
        let old = try preparePair("1.0", upgrading: false)
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let inventory = try JSONSerialization.jsonObject(with: store.bottleInventory()) as! [String: Any]
        #expect(inventory["dependencies"] as? [String] == ["dependency"])
        #expect(inventory["explicit"] as? [String] == ["example"])
        let records = try #require(inventory["packages"] as? [[String: String]])
        let dependency = try #require(records.first { $0["name"] == "dependency" })
        #expect(dependency["size"] == "3")
        #expect(dependency["requestedBy"] == "example")
        #expect(dependency["installedAt"].flatMap(Double.init).map { $0 > 0 } == true)
        // Simulate a pre-intent installation; infer roots once, then retain user corrections.
        try FileManager.default.removeItem(at: root.appendingPathComponent("store/.explicit-packages.json"))
        #expect(try store.locked { try store.explicitPackages() } == ["example"])
        let newer = try preparePair("2.0", upgrading: true)
        let review = try store.bottleReview(newer, job: UUID())
        #expect(review.previous.count == 2)
        _ = try store.publishBottle(newer, source: source, expectedState: review.state) { true }
        for item in old.generations {
            let retained = root.appendingPathComponent("store/pkg/\(item.identity.name)/\(item.manifest.generation)/bin/\(item.identity.name)")
            #expect(try Data(contentsOf: retained) == Data("1.0".utf8))
        }
        #expect(try store.locked { try store.explicitPackages() } == ["example"])
        let linksBefore = try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("store/bin/dependency").path)
        #expect(try store.promoteInstalledBottle("dependency")?.current == true)
        #expect(try store.promoteInstalledBottle("absent") == nil)
        #expect(try store.locked { try store.explicitPackages() } == ["example", "dependency"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("store/bin/dependency").path) == linksBefore)
        _ = try store.publishBottle(newer, source: source, expectedState: store.bottleState(for: newer)) { true }
        #expect(try store.locked { try store.explicitPackages() } == ["example", "dependency"])
        #expect(old.generations.last?.identity.dependencies.first?.generation != newer.generations.last?.identity.dependencies.first?.generation)
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/dependency")) == Data("2.0".utf8))
    }
}

@Test(arguments: [false, true]) func retainedExecutableLazyLoadsOldDependencyAfterCommittedUpgrade(removing: Bool) throws {
    try fixture { root, store, source, _ in
        func compile(_ code: String, output: URL, library: Bool) throws -> Data {
            let input = output.appendingPathExtension("c")
            try code.write(to: input, atomically: true, encoding: .utf8)
            let compiler = Process(); compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
            compiler.arguments = (library ? ["-dynamiclib"] : []) + [input.path, "-o", output.path]
            try compiler.run(); compiler.waitUntilExit()
            #expect(compiler.terminationStatus == 0)
            return try Data(contentsOf: output)
        }
        func pair(_ version: String, upgrading: Bool) throws -> BottlePlan {
            let library = try compile("int value(void) { return \(version); }", output: root.appendingPathComponent("lib\(version).dylib"), library: true)
            var object = try #require(JSONSerialization.jsonObject(with: bottle("dependency", content: library)) as? [String: Any])
            object["identity"] = (object["identity"] as! String).replacingOccurrences(of: "1.0", with: version)
            let dependency = try JSONSerialization.data(withJSONObject: object)
            let generation = try PreparedGeneration.decode(dependency).generation
            let path = root.appendingPathComponent("store/pkg/dependency/\(generation)/bin/dependency").path
            let program = try compile("""
                #include <stdio.h>
                #include <dlfcn.h>
                int main(void) {
                    getchar();
                    void *lib = dlopen("\(path)", RTLD_NOW);
                    if (!lib) return 2;
                    int (*value)(void) = dlsym(lib, "value");
                    if (!value) return 3;
                    printf("%d", value());
                    return 0;
                }
                """, output: root.appendingPathComponent("program\(version)"), library: false)
            let parent = try bottle("example", dependency: ("dependency", generation), content: program)
            let plan = try BottlePlan(requested: "example", manifests: [parent, dependency], upgrading: upgrading)
            for item in plan.generations {
                let directory = source.appendingPathComponent("pkg/\(item.identity.name)/\(item.manifest.generation)/bin")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try (item.identity.name == "example" ? program : library).write(to: directory.appendingPathComponent(item.identity.name))
            }
            return plan
        }
        let old = try pair("1", upgrading: false)
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let newer = try pair("2", upgrading: true)
        for item in newer.generations {
            _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/\(item.identity.name)/\(item.manifest.generation)"), manifest: item.data)
        }
        struct Journal: Encodable {
            let format = 2; let upgrading = true; let requested = "example"
            let manifests: [Data]; let previous: [Data]; let links: [String: String]
        }
        let journal = Journal(manifests: newer.generations.map(\.data), previous: old.generations.map(\.data), links: newer.links)
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: JSONEncoder().encode(journal), mode: 0o400)
        // Model a launch after the running-tool check and durable commit, before activation.
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = root.appendingPathComponent("store/pkg/example/\(old.generations.last!.manifest.generation)/bin/example")
        process.standardInput = input; process.standardOutput = output
        try process.run()
        defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
        _ = try store.bottleInventory() // Rolls the committed upgrade forward.
        if removing {
            // Model a launch racing the last running-tool check.
            _ = try store.uninstall(store.removalPlan(["example", "dependency"]), connected: { true }, isRunning: { _ in false })
        }
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        if removing {
            // The old process can lose its executable mapping or fail the later dlopen.
            #expect(process.terminationReason == .uncaughtSignal || process.terminationStatus == 2)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/pkg/example").path))
            return
        }
        #expect(process.terminationStatus == 0)
        #expect(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "1")
        let current = Process(), currentOutput = Pipe()
        current.executableURL = root.appendingPathComponent("store/bin/example")
        current.standardInput = FileHandle.nullDevice; current.standardOutput = currentOutput
        try current.run(); current.waitUntilExit()
        #expect(current.terminationStatus == 0)
        #expect(String(decoding: currentOutput.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) == "2")
    }
}

@Test func anotherUpgradeInvalidatesEarlierReview() throws {
    try fixture { root, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let second = try upgradeFixture(original, source: source, version: "2.0")
        let third = try upgradeFixture(original, source: source, version: "3.0")
        let earlierReview = try store.bottleReview(second, job: UUID())
        _ = try store.publishBottle(third, source: source, expectedState: store.bottleState(for: third)) { true }
        #expect(throws: (any Error).self) { try store.publishBottle(second, source: source, expectedState: earlierReview.state) { true } }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("store/bin/example").path) == third.links["bin/example"])
    }
}

@Test func upgradeRecoveryRefusesUnexpectedTargetsWithoutOverwritingThem() throws {
    try fixture { root, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let plan = try upgradeFixture(original, source: source)
        let item = plan.generations[0]
        _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/example/\(item.manifest.generation)"), manifest: item.data)
        struct Journal: Encodable {
            let format = 2; let upgrading = true; let requested = "example"
            let manifests: [Data]; let previous: [Data]; let links: [String: String]
        }
        let journal = Journal(manifests: [item.data], previous: original.generations.map(\.data), links: plan.links)
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: JSONEncoder().encode(journal), mode: 0o400)
        let command = root.appendingPathComponent("store/bin/example")
        try FileManager.default.removeItem(at: command)
        try FileManager.default.createSymbolicLink(atPath: command.path, withDestinationPath: "../unrelated")
        #expect(throws: (any Error).self) { try store.bottleInventory() }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == "../unrelated")
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

@Test func currentUpgradeRequiresIdenticalProtectedContents() throws {
    try fixture { _, store, source, original in
        _ = try store.publishBottle(original, source: source, expectedState: store.bottleState(for: original)) { true }
        let current = try BottlePlan(requested: "example", manifests: original.generations.map(\.data), upgrading: true)
        #expect(try store.bottleReview(current, job: UUID()).current)
        let substituted = try BottlePlan(requested: "example", manifests: [bottle(content: Data("substituted".utf8))], upgrading: true)
        #expect(throws: (any Error).self) { try store.bottleReview(substituted, job: UUID()) }
    }
}

private func clientPlan(dependency: BottlePlan.Generation, source: URL) throws -> BottlePlan {
    let client = try bottle("client", dependency: ("example", dependency.manifest.generation))
    let plan = try BottlePlan(requested: "client", manifests: [client, dependency.data])
    let clientGeneration = try PreparedGeneration.decode(client).generation
    let bin = source.appendingPathComponent("pkg/client/\(clientGeneration)/bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: bin.appendingPathComponent("client"))
    return plan
}

@Test func activationRechecksRetainedDependencyAfterSealing() throws {
    try fixture { root, store, source, old in
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let dependency = old.generations[0]
        let plan = try clientPlan(dependency: dependency, source: source)
        let review = try store.bottleReview(plan, job: UUID())
        let file = root.appendingPathComponent("store/pkg/example/\(dependency.manifest.generation)/bin/example")
        let client = root.appendingPathComponent("store/pkg/client/\(plan.generations.last!.manifest.generation)")
        var changed = false
        #expect(throws: (any Error).self) {
            try store.publishBottle(plan, source: source, expectedState: review.state) {
                if !changed && FileManager.default.fileExists(atPath: client.path) {
                    do {
                        try corruptInstalledFile(file)
                        changed = true
                    } catch { Issue.record(error) }
                }
                return true
            }
        }
        #expect(changed)
        #expect(try store.publicLink("opt/client") == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

private func corruptInstalledFile(_ file: URL) throws {
    // Restore the sealed mode and retain the file size so only hashing detects this change.
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    try Data("wrong".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: file.path)
}

@Test(arguments: [false, true])
func recoveryRechecksPreviousDependencyEvenWhenRetained(replacing: Bool) throws {
    try fixture { root, store, source, old in
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let dependency = replacing ? try upgradeFixture(old, source: source).generations[0] : old.generations[0]
        let plan = try clientPlan(dependency: dependency, source: source)
        for item in plan.generations {
            let directory = source.appendingPathComponent("pkg/\(item.identity.name)/\(item.manifest.generation)")
            _ = try store.sealPreparedGeneration(source: directory, manifest: item.data)
        }
        struct Journal: Encodable {
            let format = 2, requested = "client"
            let manifests: [Data], previous: [Data], links: [String: String]
        }
        let record = Journal(manifests: plan.generations.map(\.data), previous: old.generations.map(\.data), links: plan.links)
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: JSONEncoder().encode(record), mode: 0o400)
        let base = root.appendingPathComponent("store")
        let file = base.appendingPathComponent("pkg/example/\(old.generations[0].manifest.generation)/bin/example")
        try corruptInstalledFile(file)
        let reopened = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
        #expect(throws: (any Error).self) { try reopened.bottleInventory() }
        #expect(try reopened.publicLink("opt/client") == nil)
        #expect(try reopened.publicLink("opt/example") == old.links["opt/example"])
        #expect(FileManager.default.fileExists(atPath: base.appendingPathComponent(".bottle-activation.json").path))

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        try Data("hello".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: file.path)
        _ = try reopened.bottleInventory()
        #expect(try reopened.publicLink("opt/client") == plan.links["opt/client"])
        #expect(try reopened.publicLink("opt/example") == plan.links["opt/example"])
    }
}

@Test(arguments: [false, true])
func dependencyStartedAfterApproval(replacing: Bool) throws {
    try fixture(content: Data(contentsOf: URL(fileURLWithPath: "/bin/sleep"))) { root, store, source, old in
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let dependency = replacing ? try upgradeFixture(old, source: source).generations[0] : old.generations[0]
        let plan = try clientPlan(dependency: dependency, source: source)
        let job = UUID(), connection = UUID()
        let review = try store.bottleReview(plan, job: job)
        #expect(review.running?.isEmpty != false)
        var permit = BottleApproval(review: review, connection: connection)
        try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true)

        let process = Process()
        process.executableURL = root.appendingPathComponent("store/pkg/example/\(old.generations[0].manifest.generation)/bin/example")
        process.arguments = ["60"]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        let client = root.appendingPathComponent("store/bin/client")
        let command = root.appendingPathComponent("store/bin/example")
        if replacing {
            do {
                _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
                Issue.record("Replaced a running dependency without approval")
            } catch {
                #expect(error.localizedDescription.contains("Running packages: example"))
                #expect(error.localizedDescription.contains("retry the installation"))
            }
            #expect(!FileManager.default.fileExists(atPath: client.path))
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == old.links["bin/example"])
            #expect(process.isRunning)
            process.terminate()
            process.waitUntilExit()
            let retry = try store.bottleReview(plan, job: UUID())
            _ = try store.publishBottle(plan, source: source, expectedState: retry.state) { true }
        } else {
            _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
            #expect(process.isRunning)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == plan.links["bin/example"])
        #expect(try Data(contentsOf: client) == Data("hello".utf8))
    }
}

@Test func newPackageReviewsDependencyReplacementAndRetainsOldGeneration() throws {
    try fixture { root, store, source, old in
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let replacement = try upgradeFixture(old, source: source, removedCommand: true)
        let plan = try clientPlan(dependency: replacement.generations[0], source: source)
        let review = try store.bottleReview(plan, job: UUID())
        #expect(!review.upgrading)
        #expect(review.previous.map(\.name) == ["example"])
        #expect(review.removedDestinations.contains("/opt/bru/bin/example"))
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("store/pkg/example/\(old.generations[0].manifest.generation)/bin/example").path))
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/client")) == Data("hello".utf8))
    }
}

@Test func largePublicPathGraphAndCanonicalParentCollisions() throws {
    func manifest(_ paths: [String], name: String = "example") throws -> Data {
        var value = try JSONSerialization.jsonObject(with: bottle(name)) as! [String: Any]
        let digest = TreeManifest.hash(Data())
        value["entries"] = [["path": "share", "kind": "directory"]] + paths.map { ["path": $0, "kind": "file", "size": 0,
            "digest": digest, "executable": false] as [String: Any] }
        return try JSONSerialization.data(withJSONObject: value)
    }
    // Several valid receipts can fill a batch. Each contributes one opt link.
    let names = ["first", "second", "third", "fourth"]
    let receipts = try names.map { name in
        try manifest((1...16_384).map { "share/\(name)-\($0)" }, name: name)
    }
    #expect(try BottlePlan(requested: names.joined(separator: "\n"), manifests: receipts).links.count == 65_540)
    #expect(throws: (any Error).self) {
        try BottlePlan(requested: "example", manifests: [manifest(["share/Parent", "share/parent/child"])])
    }
}

@Test func preparationNoticesAreReviewedAndBoundToGeneration() throws {
    func candidate(_ notice: String, recipe: String = "full-bottle-v5") throws -> Data {
        var manifest = try #require(JSONSerialization.jsonObject(with: bottle()) as? [String: Any])
        let raw = try #require(manifest["identity"] as? String)
        var identity = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        identity["recipe"] = recipe; identity["preparation_notices"] = [notice]
        manifest["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
        return try JSONSerialization.data(withJSONObject: manifest)
    }
    let plan = try BottlePlan(requested: "example", manifests: [candidate("Stop the service first.")])
    let job = UUID(), review = try plan.review(job: job, state: "state")
    #expect(review.preparationNotices == ["example: Stop the service first."])
    let snippet = "$ initdb-19 -D /var/postgresql@19\n\n# Alternate location\n$ initdb-19 -D postgresql-data"
    let changed = try BottlePlan(requested: "example", manifests: [candidate(snippet)])
    #expect(try changed.review(job: job, state: "state").preparationNotices == ["example: " + snippet])
    #expect(review.digest != (try changed.review(job: job, state: "state")).digest)
    for data in [try candidate("Hidden\u{1B}notice"), try candidate("$ safe\nUnexpected line"), try candidate(String(repeating: "a", count: 2049)), try candidate("Notice", recipe: "full-bottle-v2")] {
        #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [data]) }
    }
}

@Test func relocationAliasesAreBoundProtectedAndRetainedAcrossUpgrades() throws {
    try fixture { root, store, source, _ in
        func candidate(_ version: String, upgrading: Bool) throws -> BottlePlan {
            var object = try #require(JSONSerialization.jsonObject(with: bottle()) as? [String: Any])
            let raw = try #require(object["identity"] as? String)
            var identity = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            identity["recipe"] = "full-bottle-v6"; identity["version"] = version
            identity["preparation_digest"] = String(repeating: "c", count: 64)
            let encoded = try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys])
            object["identity"] = String(decoding: encoded, as: UTF8.self)
            let generation = TreeManifest.hash(encoded)
            object["relocations"] = ["/opt/bru/pkg/example/\(generation)/bin/example"]
            let data = try JSONSerialization.data(withJSONObject: object)
            let plan = try BottlePlan(requested: "example", manifests: [data], upgrading: upgrading)
            let bin = source.appendingPathComponent("pkg/example/\(generation)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: bin.appendingPathComponent("example"))
            for target in ["/etc/passwd", "/opt/bru/pkg/example/\(generation)/missing", "/opt/bru/pkg/example/\(generation)/bin/../bin/example"] {
                object["relocations"] = [target]
                #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [JSONSerialization.data(withJSONObject: object)]) }
            }
            return plan
        }
        let first = try candidate("1", upgrading: false)
        let alias = try #require(first.aliases.first)
        let aliasURL = root.appendingPathComponent("store/" + alias.key)
        #expect(!FileManager.default.fileExists(atPath: aliasURL.path))
        let state = try store.bottleState(for: first)
        try FileManager.default.createDirectory(at: aliasURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: aliasURL.path, withDestinationPath: "../wrong")
        #expect(throws: (any Error).self) { try store.bottleState(for: first) }
        try FileManager.default.removeItem(at: aliasURL)
        #expect(throws: (any Error).self) { try store.publishBottle(first, source: source, expectedState: state) { false } }
        #expect(!FileManager.default.fileExists(atPath: aliasURL.path))
        _ = try store.publishBottle(first, source: source, expectedState: state) { true }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: aliasURL.path) == alias.value)
        #expect(try Data(contentsOf: aliasURL) == Data("hello".utf8))
        let second = try candidate("2", upgrading: true)
        _ = try store.publishBottle(second, source: source, expectedState: store.bottleState(for: second)) { true }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: aliasURL.path) == alias.value)
        #expect(try Data(contentsOf: aliasURL) == Data("hello".utf8))
        _ = try store.uninstall(store.removalPlan(["example"]), connected: { true }, isRunning: { _ in false })
        #expect(try store.publicLink(alias.key) == nil)
        try FileManager.default.createSymbolicLink(atPath: aliasURL.path, withDestinationPath: "../wrong")
        #expect(throws: (any Error).self) { try store.bottleState(for: first) }
    }
}

@Test func uninstallDeletesPayloadAndCanReinstall() throws {
    try fixture { root, store, source, plan in
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        let removal = try store.removalPlan(["example", "example", "absent"])
        let review = try removal.review(job: UUID())
        let repeatReview = try removal.review(job: UUID())
        #expect(review.digest != repeatReview.digest)
        #expect(try #require(review.removalPlanDigest) == repeatReview.removalPlanDigest)
        #expect(review.removing == true && review.packages.count == 1)
        #expect(throws: (any Error).self) { try store.uninstall(removal, connected: { false }, isRunning: { _ in false }) }
        #expect(throws: (any Error).self) { try store.uninstall(removal, connected: { true }, isRunning: { _ in true }) }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/example")) == Data("hello".utf8))
        _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/example").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/pkg/example").path))
        #expect(try store.removalPlan(["example"]).review(job: UUID()).current)
        #expect(throws: (any Error).self) { try store.removalPlan(["bru"]) }
        #expect(throws: (any Error).self) { try store.removalPlan(["../example"]) }
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/example")) == Data("hello".utf8))
    }
}

@Test func uninstallRecoversAfterEveryUnlinkAndRejectsReplacement() throws {
    for interrupt in 1...2 {
        try fixture { root, store, source, plan in
            _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
            let removal = try store.removalPlan(["example"])
            var count = 0
            #expect(throws: (any Error).self) {
                try store.uninstall(removal, connected: { true }, isRunning: { _ in false }, afterUnlink: {
                    count += 1
                    if count == interrupt { throw InstallError.message("simulated crash") }
                })
            }
            let link = root.appendingPathComponent("store/bin/example")
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../unrelated")
            #expect(throws: (any Error).self) { try store.bottleInventory() }
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../unrelated")
            try FileManager.default.removeItem(at: link)
            let inventory = try JSONSerialization.jsonObject(with: store.bottleInventory()) as! [String: Any]
            #expect((inventory["packages"] as! [[String: String]]).isEmpty)
            #expect(inventory["explicit"] as? [String] == [])
            _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
            #expect(try store.locked { try store.explicitPackages() } == ["example"])
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.uninstall.json").path))
        }
    }
}

@Test func uninstallRecoversDeletionWithoutThePackageReceipt() throws {
    try fixture { root, store, source, plan in
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        let rack = root.appendingPathComponent("store/pkg/example")
        let other = root.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: other)
        // A link inside an older version must be unlinked without following it.
        try FileManager.default.createSymbolicLink(at: rack.appendingPathComponent("older"), withDestinationURL: other)
        let removal = try store.removalPlan(["example"])
        #expect(try removal.review(job: UUID()).removedDestinations.contains("/opt/bru/pkg/example"))
        #expect(throws: (any Error).self) {
            try store.uninstall(removal, connected: { true }, isRunning: { _ in false }, afterUnlink: {
                if !FileManager.default.fileExists(atPath: rack.path) { throw InstallError.message("interrupted cleanup") }
            })
        }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.uninstall-files.json").path))
        _ = try store.bottleInventory()
        #expect(!FileManager.default.fileExists(atPath: rack.path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.uninstall-files.json").path))
        #expect(try Data(contentsOf: other) == Data("keep".utf8))
    }
}

@Test func uninstallRejectsChangedLinksAndActiveDependents() throws {
    try fixture { root, store, source, plan in
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        let removal = try store.removalPlan(["example"])
        let link = root.appendingPathComponent("store/bin/example")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../unrelated")
        #expect(throws: (any Error).self) { try store.uninstall(removal, connected: { true }, isRunning: { _ in false }) }
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: removal.links["bin/example"]!)
        let dep = try bottle("consumer", dependency: ("example", plan.generations[0].manifest.generation))
        let consumer = try BottlePlan(requested: "consumer", manifests: [dep, plan.generations[0].data])
        let bin = source.appendingPathComponent("pkg/consumer/\(consumer.generations.last!.manifest.generation)/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: bin.appendingPathComponent("consumer"))
        _ = try store.publishBottle(consumer, source: source, expectedState: store.bottleState(for: consumer)) { true }
        #expect(throws: (any Error).self) { try store.removalPlan(["example"]) }
        #expect(throws: (any Error).self) { try store.uninstall(removal, connected: { true }, isRunning: { _ in false }) }
        _ = try store.uninstall(store.removalPlan(["example", "consumer"]), connected: { true }, isRunning: { _ in false })
        #expect(try store.removalPlan(["example", "consumer"]).items.isEmpty)
    }
}

@Test func uninstallAcceptsVerifiedLegacyReceiptsWithoutBlockingAbsentRequests() throws {
    try fixture { root, store, source, original in
        var object = try JSONSerialization.jsonObject(with: original.generations[0].data) as! [String: Any]
        object["identity"] = (object["identity"] as! String).replacingOccurrences(of: "full-bottle-v2", with: "full-bottle-v1")
        let data = try JSONSerialization.data(withJSONObject: object)
        let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
        _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/example/\(original.generations[0].manifest.generation)"), manifest: data)
        let links = try BottlePlan.publicLinks([.init(data: data, manifest: manifest, identity: identity)])
        for (path, target) in links {
            let url = root.appendingPathComponent("store/" + path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
        }
        #expect(try store.removalPlan(["absent"]).items.isEmpty)
        _ = try store.uninstall(store.removalPlan(["example"]), connected: { true }, isRunning: { _ in false })
        #expect(try store.removalPlan(["example"]).items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/pkg/example").path))
    }
}

@Test func packageIntentRejectsSymlinksAndInvalidNames() throws {
    try fixture { root, store, _, _ in
        let path = root.appendingPathComponent("store/.explicit-packages.json")
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/tmp/untrusted-intent")
        #expect(throws: (any Error).self) { try store.bottleInventory() }
        try FileManager.default.removeItem(at: path)
        try store.treeWrite(".explicit-packages.json", parent: store.root, bytes: Data(#"["../escape"]"#.utf8), mode: 0o400)
        #expect(throws: (any Error).self) { try store.bottleInventory() }
        #expect(throws: (any Error).self) { try store.promoteInstalledBottle("../escape") }
    }
}

@Test func missingFormulaMessageIsNotWrappedInWorkerDiagnostics() {
    #expect(BottleWorker.failureMessage(status: 256, output: "No such formula. Did you mean: zopfli\n") == "No such formula. Did you mean: zopfli")
    #expect(BottleWorker.failureMessage(status: 256, output: "No such formula.\n") == "No such formula.")
    #expect(BottleWorker.failureMessage(status: 256, output: "HTTP 503").contains("Bottle preparation failed"))
}

@Test func preflightAllowsRunningToolsUntilPlanIsKnown() throws {
    let binary = try Data(contentsOf: URL(fileURLWithPath: "/bin/sleep"))
    try fixture(content: binary) { root, store, source, plan in
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        let process = Process()
        process.executableURL = root.appendingPathComponent("store/bin/example")
        process.arguments = ["20"]
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        try store.preflightBottles(["example"], requireInstalled: ["example"])
    }
}
@Test func preflightRejectsMissingUpgradeAndChangedLinks() throws {
    try fixture { root, store, source, plan in
        #expect(throws: (any Error).self) { try store.preflightBottles(["example"], requireInstalled: ["example"]) }
        try store.preflightBottles(["example"])
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        try store.preflightBottles(["example"], requireInstalled: ["example"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("store/bin/example"))
        #expect(throws: (any Error).self) { try store.preflightBottles(["example"]) }
    }
}

private func versionedBottle(_ name: String = "example", version: String = "1.0", content: Data = Data("hello".utf8), kegOnly: Bool = false, command: String? = nil, metadataDigest: String = String(repeating: "a", count: 64)) throws -> Data {
    var object = try #require(JSONSerialization.jsonObject(with: bottle(name, command: command, content: content)) as? [String: Any])
    var identity = try #require(JSONSerialization.jsonObject(with: Data((object["identity"] as! String).utf8)) as? [String: Any])
    identity["recipe"] = "full-bottle-v7"
    identity["version"] = version
    identity["metadata_digest"] = metadataDigest
    identity["keg_only"] = kegOnly
    identity["preparation_digest"] = TreeManifest.hash(content)
    object["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
    return try JSONSerialization.data(withJSONObject: object)
}

@Test func versionedBottlesPublishUpgradeAndUninstallWithHashesInReceipts() throws {
    try fixture { root, store, source, _ in
        func candidate(_ version: String, _ content: String, upgrading: Bool = false) throws -> BottlePlan {
            let bytes = Data(content.utf8)
            let plan = try BottlePlan(requested: "example", manifests: [versionedBottle(version: version, content: bytes)], upgrading: upgrading)
            let bin = source.appendingPathComponent("pkg/example/\(version)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try bytes.write(to: bin.appendingPathComponent("example"))
            return plan
        }
        let old = try candidate("1.0_1", "first")
        #expect(old.links["bin/example"] == "../pkg/example/1.0_1/bin/example")
        #expect(old.aliases.isEmpty)
        #expect(Catalog.validDigest(old.generations[0].manifest.generation))
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let next = try candidate("2.0", "second", upgrading: true)
        _ = try store.publishBottle(next, source: source, expectedState: store.bottleState(for: next)) { true }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/example")) == Data("second".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("store/pkg/example/1.0_1/bin/example")) == Data("first".utf8))
        #expect(String(decoding: try store.bottleInventory(), as: UTF8.self).contains("2.0"))
        let sameVersion = try candidate("2.0", "substitution", upgrading: true)
        #expect(throws: (any Error).self) {
            try store.publishBottle(sameVersion, source: source, expectedState: store.bottleState(for: sameVersion)) { true }
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/example")) == Data("second".utf8))
        let removal = try store.removalPlan(["example"])
        _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/example").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/pkg/example").path))
    }
}

@Test func dbusMachineIDSurvivesRemovalReinstallAndUpgrade() throws {
    try fixture { root, store, source, _ in
        func publish(_ version: String, upgrading: Bool = false) throws {
            let bytes = Data(version.utf8)
            let plan = try BottlePlan(requested: "dbus",
                manifests: [versionedBottle("dbus", version: version, content: bytes)], upgrading: upgrading)
            let bin = source.appendingPathComponent("pkg/dbus/\(version)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try bytes.write(to: bin.appendingPathComponent("dbus"))
            let review = try store.bottleReview(plan, job: UUID())
            #expect(review.destinations.contains("/opt/bru/etc/dbus-1/machine-id"))
            _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        }

        let destination = root.appendingPathComponent("store/etc/dbus-1/machine-id")
        try publish("1.0")
        let id = try Data(contentsOf: destination)
        #expect(String(decoding: id, as: UTF8.self).wholeMatch(of: /[0-9a-f]{32}\n/) != nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
        #expect(attributes[.posixPermissions] as? Int == 0o444)
        _ = try store.uninstall(store.removalPlan(["dbus"]), connected: { true }, isRunning: { _ in false })
        #expect(try Data(contentsOf: destination) == id)
        try publish("1.0")
        #expect(try Data(contentsOf: destination) == id)
        try publish("2.0", upgrading: true)
        #expect(try Data(contentsOf: destination) == id)
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/dbus")) == Data("2.0".utf8))

        try FileManager.default.removeItem(at: destination)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source.appendingPathComponent("foreign-id"))
        #expect(throws: InstallError.self) { try publish("3.0", upgrading: true) }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/dbus")) == Data("2.0".utf8))
    }
}

@Test func rebuiltCertificateDependencySurvivesCleanupAndReceiptOnlyRetry() throws {
    try fixture { root, store, source, _ in
        let name = "ca-certificates"
        func bundle(_ contents: String) throws -> Data {
            let bytes = Data(contents.utf8)
            let directory = source.appendingPathComponent("pkg/ca-certificates/1.0/etc/ca-certificates")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bytes.write(to: directory.appendingPathComponent("cert.pem"))
            var manifest = try #require(JSONSerialization.jsonObject(with: versionedBottle(name, content: bytes)) as? [String: Any])
            let digest = TreeManifest.hash(bytes)
            manifest["identity"] = (manifest["identity"] as! String).replacingOccurrences(of: String(repeating: "a", count: 64), with: digest)
            manifest["entries"] = [
                ["path": "etc", "kind": "directory"], ["path": "etc/ca-certificates", "kind": "directory"],
                ["path": "etc/ca-certificates/cert.pem", "kind": "file", "digest": digest, "size": bytes.count, "executable": false]
            ]
            return try JSONSerialization.data(withJSONObject: manifest)
        }
        let old = try BottlePlan(requested: name, manifests: [bundle("original")])
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let ca = try bundle("rebuilt")
        var app = try #require(JSONSerialization.jsonObject(with: versionedBottle("rsync")) as? [String: Any])
        var identity = try #require(JSONSerialization.jsonObject(with: Data((app["identity"] as! String).utf8)) as? [String: Any])
        identity["dependencies"] = [["name": name]]
        app["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
        let plan = try BottlePlan(requested: "rsync", manifests: [ca, JSONSerialization.data(withJSONObject: app)])
        let tools = source.appendingPathComponent("pkg/rsync/1.0/bin")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: tools.appendingPathComponent("rsync"))
        let review = try store.bottleReview(plan, job: UUID())
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        #expect(try store.publicLink("opt/ca-certificates") == "../pkg/ca-certificates/1.0_2")
        #expect(try Data(contentsOf: root.appendingPathComponent("store/etc/ca-certificates/cert.pem")) == Data("rebuilt".utf8))
        #expect(try Data(contentsOf: root.appendingPathComponent("store/pkg/ca-certificates/1.0/etc/ca-certificates/cert.pem")) == Data("original".utf8))
        #expect(try store.cleanupPlan([name]).items.isEmpty)
        _ = try store.uninstall(store.removalPlan(["rsync"]), connected: { true }, isRunning: { _ in false })
        let cleanup = try store.cleanupPlan([name])
        #expect(cleanup.items.map(\.directory) == ["1.0"])
        _ = try store.clean(cleanup) { true }
        try FileManager.default.removeItem(at: source)
        let retry = try BottlePlan(requested: name, manifests: [ca], upgrading: true)
        #expect(try store.bottleReview(retry, job: UUID()).current)
        _ = try store.publishBottle(retry, source: source, expectedState: store.bottleState(for: retry)) { true }
    }
}

@Test func versionedBottleReusesVerifiedContentsAfterFormulaMetadataChanges() throws {
    try fixture { root, store, source, _ in
        let bin = source.appendingPathComponent("pkg/example/1.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: bin.appendingPathComponent("example"))
        let original = try versionedBottle()
        let first = try BottlePlan(requested: "example", manifests: [original])
        _ = try store.publishBottle(first, source: source, expectedState: store.bottleState(for: first)) { true }

        let updated = try versionedBottle(metadataDigest: String(repeating: "b", count: 64))
        let retry = try BottlePlan(requested: "example", manifests: [updated], upgrading: true)
        _ = try store.publishBottle(retry, source: source, expectedState: store.bottleState(for: retry)) { true }
        #expect(try store.bottleReview(retry, job: UUID()).current)
        #expect(try Data(contentsOf: root.appendingPathComponent("store/pkg/example/1.0/.irnbru-receipt.json")) == original)

        // A committed journal binds the specific receipt selected at publication.
        struct Journal: Encodable { let format = 2; let requested = "example"; let manifests: [Data]; let links: [String: String] }
        let journal = Journal(manifests: [updated], links: retry.links)
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: JSONEncoder().encode(journal), mode: 0o400)
        #expect(throws: (any Error).self) { try store.bottleInventory() }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

@Test func versionedBottlesKeepKegOnlyAndLibexecPrivateAndRejectUnsafeVersions() throws {
    let only = try BottlePlan(requested: "example", manifests: [versionedBottle(kegOnly: true)])
    #expect(only.links == ["opt/example": "../pkg/example/1.0"])
    var object = try #require(JSONSerialization.jsonObject(with: versionedBottle()) as? [String: Any])
    object["entries"] = [["path": "libexec", "kind": "directory"], ["path": "libexec/private", "kind": "file", "size": 0, "digest": TreeManifest.hash(Data()), "executable": true]]
    let privatePlan = try BottlePlan(requested: "example", manifests: [JSONSerialization.data(withJSONObject: object)])
    #expect(privatePlan.links == ["opt/example": "../pkg/example/1.0"])
    for version in ["../escape", "/tmp", ".hidden", "1/2"] {
        #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [versionedBottle(version: version)]) }
    }
}

@Test func privateBottleLinksRequireADeclaredDependencyExecutable() throws {
    let provider = try versionedBottle("runtime", command: "tool")
    func plan(_ target: String, dependency: String = "runtime", executable: Bool = true) throws -> BottlePlan {
        var consumer = try #require(JSONSerialization.jsonObject(with: versionedBottle()) as? [String: Any])
        var identity = try #require(JSONSerialization.jsonObject(with: Data((consumer["identity"] as! String).utf8)) as? [String: Any])
        identity["dependencies"] = [["name": dependency]]
        consumer["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
        consumer["entries"] = [["path": "libexec", "kind": "directory"], ["path": "libexec/bin", "kind": "directory"],
            ["path": "libexec/bin/current", "kind": "symlink", "target": "tool"],
            ["path": "libexec/bin/tool", "kind": "symlink", "target": target]]
        var runtime = try #require(JSONSerialization.jsonObject(with: provider) as? [String: Any])
        var entries = try #require(runtime["entries"] as? [[String: Any]])
        entries[1]["executable"] = executable
        runtime["entries"] = entries
        return try BottlePlan(requested: "example", manifests: [consumer, runtime].map { try JSONSerialization.data(withJSONObject: $0) })
    }
    let relative = "../../../../../opt/runtime/bin/tool"
    _ = try plan(relative)
    _ = try plan("/opt/bru/opt/runtime/bin/tool")
    #expect(throws: (any Error).self) { try plan(relative, dependency: "other") }
    #expect(throws: (any Error).self) { try plan(relative, executable: false) }
    for target in ["../../../../../../opt/runtime/bin/tool", relative + "/../tool", relative + "-missing", "/usr/bin/tool"] {
        #expect(throws: (any Error).self) { try plan(target) }
    }
}

@Test func qtCompatibilityLinksRequireADeclaredSealedMember() throws {
    let provider = try versionedBottle("qtbase", command: "qmake")
    let framework = "../../../../opt/qtbase/lib/QtCore.framework"
    func plan(_ target: String, consumer name: String = "qt", dependency: String = "qtbase", hasFramework: Bool = true) throws -> BottlePlan {
        var module = try #require(JSONSerialization.jsonObject(with: provider) as? [String: Any])
        var entries = try #require(module["entries"] as? [[String: Any]])
        entries.append(["path": "lib", "kind": "directory"])
        if hasFramework { entries.append(["path": "lib/QtCore.framework", "kind": "directory"]) }
        module["entries"] = entries
        var consumer = try #require(JSONSerialization.jsonObject(with: versionedBottle(name)) as? [String: Any])
        var identity = try #require(JSONSerialization.jsonObject(with: Data((consumer["identity"] as! String).utf8)) as? [String: Any])
        identity["dependencies"] = [["name": dependency]]
        consumer["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
        consumer["entries"] = [
            ["path": "Frameworks", "kind": "directory"],
            ["path": "Frameworks/QtCore.framework", "kind": "symlink", "target": target],
            ["path": "bin", "kind": "directory"],
            ["path": "bin/qmake", "kind": "symlink", "target": "../../../../opt/qtbase/bin/qmake"]
        ]
        return try BottlePlan(requested: name, manifests: [consumer, module].map { try JSONSerialization.data(withJSONObject: $0) })
    }
    #expect(try plan(framework).links["bin/qmake"] == "../pkg/qtbase/1.0/bin/qmake")
    #expect(throws: InstallError.self) { try plan(framework, consumer: "other") }
    #expect(throws: InstallError.self) { try plan(framework, dependency: "other") }
    #expect(throws: InstallError.self) { try plan(framework, hasFramework: false) }
    #expect(throws: InstallError.self) { try plan("../" + framework) }
    #expect(throws: InstallError.self) { try plan(framework + "/Versions/Current") }
}

@Test func fastlaneNotifierLinkRequiresTheSealedAppExecutable() throws {
    let bundle = "terminal-notifier.app"
    let path = "libexec/gems/terminal-notifier-3.1.0/vendor/terminal-notifier/" + bundle
    let target = "../../../../../../../../opt/terminal-notifier/" + bundle
    func plan(_ target: String, executable: Bool = true) throws -> BottlePlan {
        var fastlane = try #require(JSONSerialization.jsonObject(with: versionedBottle("fastlane")) as? [String: Any])
        var identity = try #require(JSONSerialization.jsonObject(with: Data((fastlane["identity"] as! String).utf8)) as? [String: Any])
        identity["dependencies"] = [["name": "terminal-notifier"]]
        fastlane["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
        let parts = path.split(separator: "/")
        var entries: [[String: Any]] = (1..<parts.count).map { ["path": parts.prefix($0).joined(separator: "/"), "kind": "directory"] }
        entries.append(["path": path, "kind": "symlink", "target": target])
        fastlane["entries"] = entries
        var notifier = try #require(JSONSerialization.jsonObject(with: versionedBottle("terminal-notifier")) as? [String: Any])
        var notifierEntries = try #require(notifier["entries"] as? [[String: Any]])
        var command = notifierEntries[1]
        command["path"] = bundle + "/Contents/MacOS/terminal-notifier"
        command["executable"] = executable
        notifierEntries += [bundle, bundle + "/Contents", bundle + "/Contents/MacOS"].map { ["path": $0, "kind": "directory"] }
        notifierEntries.append(command)
        notifier["entries"] = notifierEntries
        return try BottlePlan(requested: "fastlane", manifests: [fastlane, notifier].map { try JSONSerialization.data(withJSONObject: $0) })
    }
    #expect(try plan(target).links.keys.allSatisfy { !$0.contains("libexec") })
    #expect(throws: InstallError.self) { try plan(target, executable: false) }
    #expect(throws: InstallError.self) { try plan("../" + target) }
}

@Test func versionedDependencyRecoveryChangesWhatRetainedConsumersResolve() throws {
    try fixture { root, store, source, _ in
        let consumerProgram = Data("#!/bin/sh\nexec '\(root.path)/store/opt/dependency/bin/dependency'\n".utf8)
        func plan(_ version: String, _ response: String) throws -> BottlePlan {
            let content = Data("#!/bin/sh\nprintf '%s' '\(response)'\n".utf8)
            let dependency = try versionedBottle("dependency", version: version, content: content, kegOnly: true)
            var consumer = try #require(JSONSerialization.jsonObject(with: versionedBottle(content: consumerProgram)) as? [String: Any])
            var identity = try #require(JSONSerialization.jsonObject(with: Data((consumer["identity"] as! String).utf8)) as? [String: Any])
            identity["dependencies"] = [["name": "dependency"]]
            consumer["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
            let candidate = try BottlePlan(requested: "example", manifests: [dependency, JSONSerialization.data(withJSONObject: consumer)])
            for item in candidate.generations {
                let bin = source.appendingPathComponent("pkg/\(item.identity.name)/\(try item.manifest.directory)/bin")
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                try (item.identity.name == "dependency" ? content : consumerProgram).write(to: bin.appendingPathComponent(item.identity.name))
            }
            return candidate
        }
        let old = try plan("1.0", "old")
        _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
        let retained = root.appendingPathComponent("store/pkg/example/1.0/bin/example")
        func run() throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = retained; process.standardOutput = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
            return String(decoding: output, as: UTF8.self)
        }
        #expect(try run() == "old")
        let next = try plan("2.0", "new")
        #expect(next.generations.last?.manifest.generation == old.generations.last?.manifest.generation)
        let dependency = next.generations[0]
        let update = try BottlePlan(requested: "dependency", manifests: [dependency.data], upgrading: true)
        _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/dependency/2.0"), manifest: dependency.data)
        struct Journal: Encodable {
            let format = 2; let upgrading = true; let requested = "dependency"
            let manifests: [Data]; let links: [String: String]; let previous: [Data]
        }
        let journal = Journal(manifests: [dependency.data], links: update.links, previous: [old.generations[0].data])
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: JSONEncoder().encode(journal), mode: 0o400)
        _ = try store.bottleInventory()
        #expect(try run() == "new")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
        #expect(throws: (any Error).self) { try store.removalPlan(["dependency"]) }
        #expect(try store.cleanupPlan(["dependency"]).items.isEmpty)
    }
}
@Test func pixbufCachePublicationIsReplayableAndPreservesForeignLinks() throws {
    try fixture { _, store, _, _ in
        let cache = store.base.appendingPathComponent(PixbufCache.path)
        let contents = Data("test cache".utf8)
        for _ in 0..<2 {
            try store.publishPixbufCache(contents)
            #expect(try Data(contentsOf: cache) == contents)
        }
        for _ in 0..<2 { try store.publishPixbufCache(Data()) }
        try FileManager.default.createSymbolicLink(atPath: cache.path, withDestinationPath: "/tmp/foreign")
        #expect(throws: InstallError.self) { try store.publishPixbufCache(contents) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: cache.path) == "/tmp/foreign")
    }
}

@Test func glibModuleIndexPublicationChecksItsRecordsAndCanBeReplayed() throws {
    try fixture { _, store, _, _ in
        let index = SharedIndex.modules
        let path = store.base.appendingPathComponent(index.path)
        let cache = Data("libgiognutls.so: gio-tls-backend\n".utf8)
        try index.validate(cache, inputs: ["libgiognutls.so"])
        #expect(throws: InstallError.self) { try index.validate(cache, inputs: ["libother.so"]) }
        #expect(throws: InstallError.self) { try index.validate(cache + cache) }
        #expect(throws: InstallError.self) { try index.validate(Data("../libescape.so: gio-tls-backend\n".utf8)) }
        for _ in 0..<2 {
            try store.publishSharedIndexes([index: cache])
            #expect(try Data(contentsOf: path) == cache)
        }
        for _ in 0..<2 { try store.publishSharedIndexes([index: Data()]) }
        #expect(!FileManager.default.fileExists(atPath: path.path))
        try FileManager.default.createSymbolicLink(atPath: path.path, withDestinationPath: "/foreign")
        #expect(throws: InstallError.self) { try store.publishSharedIndexes([index: cache]) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: path.path) == "/foreign")
    }
}

@Test func gtkIndexAcceptsNestedIconsAndRejectsInvalidCacheOffsets() throws {
    let index = SharedIndex.gtkIcons
    #expect(index.accepts("index.theme"))
    #expect(index.accepts("scalable/apps/org.gnome.baobab.svg"))
    #expect(!index.accepts("scalable/../org.gnome.baobab.svg"))
    #expect(!index.accepts(index.filename))
    let header = Data([0, 1, 0, 0, 0, 0, 0, 12, 0, 0, 0, 16] + Array(repeating: 0, count: 8))
    try index.validate(header)
    var outside = header
    outside[11] = 20
    #expect(throws: InstallError.self) { try index.validate(outside) }
}

@Test func MIMEIndexPublicationReplacesTheSnapshotAndPreservesInputs() throws {
    try fixture { _, store, _, _ in
        let mime = store.base.appendingPathComponent("share/mime")
        let input = mime.appendingPathComponent("packages/provider.xml")
        try FileManager.default.createDirectory(at: input.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("provider".utf8).write(to: input)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let cache = Data([0, 1, 0, 2] + Array(repeating: 0, count: 40))
        let first = try encoder.encode(["mime.cache": cache, "text/x-example.xml": Data("old".utf8), "aliases": Data()])
        let next = try encoder.encode(["mime.cache": cache, "application/x-example.xml": Data("new".utf8), "aliases": Data()])
        try store.publishMIMEIndex(first)
        #expect(try Data(contentsOf: mime.appendingPathComponent("text/x-example.xml")) == Data("old".utf8))
        for _ in 0..<2 { try store.publishMIMEIndex(next) }
        #expect(!FileManager.default.fileExists(atPath: mime.appendingPathComponent("text").path))
        #expect(try Data(contentsOf: mime.appendingPathComponent("application/x-example.xml")) == Data("new".utf8))
        for _ in 0..<2 { try store.publishMIMEIndex(Data()) }
        #expect(!FileManager.default.fileExists(atPath: mime.appendingPathComponent("mime.cache").path))
        #expect(try Data(contentsOf: input) == Data("provider".utf8))
        try Data("foreign".utf8).write(to: mime.appendingPathComponent("aliases"))
        #expect(throws: InstallError.self) { try store.publishMIMEIndex(next) }
        #expect(try Data(contentsOf: mime.appendingPathComponent("aliases")) == Data("foreign".utf8))
    }
}

@Test func desktopMIMEIndexOnlyReferencesReviewedDesktopFiles() throws {
    let index = SharedIndex.desktop
    let cache = Data("[MIME Cache]\napplication/zip=vendor-example.desktop;\n".utf8)
    try index.validate(cache, inputs: ["vendor/example.desktop"])
    #expect(throws: InstallError.self) { try index.validate(cache, inputs: ["foreign.desktop"]) }
    #expect(throws: InstallError.self) {
        try index.validate(Data("[MIME Cache]\napplication/zip=../../foreign.desktop;\n".utf8))
    }
}

private func stageVariant(_ name: String, commands: [String], source: URL) throws -> Data {
    let bytes = Data(name.utf8)
    let data = try versionedBottle(name, content: bytes, kegOnly: name.hasSuffix("-full"), command: commands[0])
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var entries = try #require(object["entries"] as? [[String: Any]])
    let file = try #require(entries.first { $0["kind"] as? String == "file" })
    let bin = source.appendingPathComponent("pkg/\(name)/1.0/bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for command in commands {
        try bytes.write(to: bin.appendingPathComponent(command))
    }
    for command in commands.dropFirst() {
        var entry = file
        entry["path"] = "bin/" + command
        entries.append(entry)
    }
    object["entries"] = entries
    return try JSONSerialization.data(withJSONObject: object)
}

@Test(arguments: ["imagemagick", "ffmpeg"], [true, false])
func variantCommandsSelectFullAndFallBack(regular: String, fullFirst: Bool) throws {
    try fixture { _, store, source, _ in
        let full = regular + "-full"
        let commands = regular == "ffmpeg" ? ["ffmpeg", "ffprobe", "ffplay"] : ["magick"]
        func expectWinner(_ name: String) throws {
            for command in commands {
                #expect(try Data(contentsOf: store.base.appendingPathComponent("bin/" + command)) == Data(name.utf8))
            }
        }
        for (index, name) in (fullFirst ? [full, regular] : [regular, full]).enumerated() {
            let data = try stageVariant(name, commands: commands, source: source)
            let plan = try BottlePlan(requested: name, manifests: [data])
            _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
            try expectWinner(index == 0 ? name : full)
        }
        let removal = try store.removalPlan([full])
        #expect(try removal.review(job: UUID()).destinations.count == commands.count)
        #expect(throws: InstallError.self) {
            try store.uninstall(removal, connected: { true }, isRunning: { _ in false }, afterUnlink: { throw InstallError.message("interrupted") })
        }
        try store.locked { }
        try expectWinner(regular)
        _ = try store.uninstall(store.removalPlan([regular]), connected: { true })
        for command in commands { #expect(try store.publicLink("bin/" + command) == nil) }
    }
}

@Test func explicitMagickBeatsImplicitFullUntilReviewedPromotion() throws {
    try fixture { _, store, source, _ in
        func stage(_ name: String, _ data: Data, command: String) throws {
            let version = try PreparedGeneration.decode(data).directory
            let bin = source.appendingPathComponent("pkg/\(name)/\(version)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: bin.appendingPathComponent(command))
        }
        let regular = try versionedBottle("imagemagick", command: "magick")
        let full = try versionedBottle("imagemagick-full", kegOnly: true, command: "magick")
        let parent = try bottle("consumer", dependency: ("imagemagick-full", PreparedGeneration.decode(full).generation))
        try stage("imagemagick", regular, command: "magick")
        try stage("imagemagick-full", full, command: "magick")
        try stage("consumer", parent, command: "consumer")
        func install(_ name: String, _ manifests: [Data]) throws {
            let plan = try BottlePlan(requested: name, manifests: manifests)
            _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        }
        try install("imagemagick", [regular])
        // Simulate the direct link written by the previous installer.
        try store.replacePublicLink("bin/magick", target: "../pkg/imagemagick/1.0/bin/magick")
        try install("consumer", [parent, full])
        #expect(try store.publicLink("bin/magick") == "../opt/imagemagick/bin/magick")
        // Removing the explicit regular build also falls back to a dependency-only full build.
        _ = try store.uninstall(store.removalPlan(["imagemagick"]), connected: { true })
        #expect(try store.publicLink("bin/magick") == "../opt/imagemagick-full/bin/magick")
        try install("imagemagick", [regular])
        #expect(try store.publicLink("bin/magick") == "../opt/imagemagick/bin/magick")
        #expect(try store.missingBottles(["imagemagick-full"], keepingInstalledListed: false) == ["imagemagick-full"])
        #expect(throws: InstallError.self) { try store.promoteInstalledBottle("imagemagick-full") }
        let approval = try store.bottleInventory(forApproval: true)
        try install("imagemagick-full", [full])
        #expect(try store.bottleInventory(forApproval: true) != approval)
        #expect(try store.publicLink("bin/magick") == "../opt/imagemagick-full/bin/magick")
        try store.replacePublicLink("bin/magick", target: "/tmp/unmanaged")
        #expect(throws: InstallError.self) { try store.removalPlan(["imagemagick"]) }
        #expect(try store.publicLink("bin/magick") == "/tmp/unmanaged")
    }
}

@Test func ffmpegDependencyAndLegacyLinksFollowReviewedPromotion() throws {
    try fixture { _, store, source, _ in
        let commands = ["ffmpeg", "ffprobe", "ffplay"]
        let regular = try stageVariant("ffmpeg", commands: commands, source: source)
        let full = try stageVariant("ffmpeg-full", commands: commands, source: source)
        let parent = try bottle("consumer", dependency: ("ffmpeg-full", PreparedGeneration.decode(full).generation))
        let bin = source.appendingPathComponent("pkg/consumer/\(try PreparedGeneration.decode(parent).directory)/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: bin.appendingPathComponent("consumer"))
        func install(_ name: String, _ data: [Data]) throws {
            let plan = try BottlePlan(requested: name, manifests: data)
            _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        }
        try install("ffmpeg", [regular])
        for command in commands {
            try store.replacePublicLink("bin/" + command, target: "../pkg/ffmpeg/1.0/bin/" + command)
        }
        try store.replacePublicLink(".irnbru-ffmpeg", target: nil)
        try install("consumer", [parent, full])
        #expect(try store.publicLink(".irnbru-ffmpeg") == "opt/ffmpeg")
        for command in commands {
            #expect(try store.publicLink("bin/" + command) == "../.irnbru-ffmpeg/bin/" + command)
        }
        #expect(try store.missingBottles(["ffmpeg-full"], keepingInstalledListed: false) == ["ffmpeg-full"])
        try install("ffmpeg-full", [full])
        #expect(try store.publicLink(".irnbru-ffmpeg") == "opt/ffmpeg-full")
        try store.replacePublicLink("bin/ffprobe", target: "/tmp/unmanaged")
        #expect(throws: InstallError.self) { try store.removalPlan(["ffmpeg"]) }
        #expect(try store.publicLink("bin/ffprobe") == "/tmp/unmanaged")
    }
}

@Test func ffmpegRecoversHalfMigratedLegacyBinLinks() throws {
    try fixture { _, store, _, _ in
        let paths = ["bin/ffmpeg", "bin/ffprobe", "bin/ffplay"]
        let legacy = Dictionary(uniqueKeysWithValues: paths.map { ($0, "../pkg/ffmpeg/1.0/" + $0) })
        let selection = CommandSelection(family: .ffmpeg, before: legacy, winner: "ffmpeg-full")
        for (path, target) in legacy { try store.replacePublicLink(path, target: target) }
        try store.replacePublicLink(".irnbru-ffmpeg", target: "opt/ffmpeg")
        try store.replacePublicLink("bin/ffprobe", target: "../.irnbru-ffmpeg/bin/ffprobe")
        for _ in 0..<2 {
            try store.publishCommands([selection])
            #expect(try store.publicLink(".irnbru-ffmpeg") == "opt/ffmpeg-full")
            for path in paths { #expect(try store.publicLink(path) == "../.irnbru-ffmpeg/" + path) }
        }
    }
}

@Test func codexCaskPublishesOnlyApprovedCommandsAndRetainsResources() throws {
    try fixture { root, store, source, _ in
        let bytes = Data("command".utf8)
        let package: [String: Any] = ["name": "codex", "version": "1.0", "bottle_url": "https://example.org/codex.tar.gz",
            "bottle_tag": "arm64_golden_gate", "bottle_digest": TreeManifest.hash(bytes), "metadata_digest": TreeManifest.hash(bytes),
            "dependencies": [], "keg_only": false, "cask_binaries": ["codex": "bin/codex"], "notices": ["Shell completions skipped."]]
        func resolved(_ package: [String: Any]) throws -> ResolvedBottlePlan {
            try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [package]))
        }
        var identity = package
        identity["recipe"] = "binary-cask-v1"
        identity["preparation_notices"] = identity.removeValue(forKey: "notices")
        identity["preparation_digest"] = TreeManifest.hash(bytes)
        let fileNames = ["codex", "codex-exec-server"]
        let entries: [[String: Any]] = [["path": "bin", "kind": "directory"]] + fileNames.map {
            ["path": "bin/" + $0, "kind": "file", "size": bytes.count, "executable": true, "digest": TreeManifest.hash(bytes)]
        }
        let manifest = try JSONSerialization.data(withJSONObject: ["format": 1, "entries": entries,
            "identity": String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)])
        let plan = try BottlePlan(requested: "codex", manifests: [manifest])
        let approval = try resolved(package)
        let review = try approval.review(requested: "codex", upgrading: false, job: UUID(), inventory: store.bottleInventory())
        #expect(review.destinations == ["/opt/bru/bin/codex"])
        #expect(review.preparationNotices == ["codex: Shell completions skipped."])
        try approval.validate(plan)
        var changed = package
        changed["cask_binaries"] = ["codex": "bin/codex-exec-server"]
        #expect(throws: (any Error).self) { try resolved(changed).validate(plan) }
        let bin = source.appendingPathComponent("pkg/codex/1.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in fileNames { try bytes.write(to: bin.appendingPathComponent(name)) }
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        let active = root.appendingPathComponent("store/bin/codex")
        #expect(try Data(contentsOf: active) == bytes)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/codex-exec-server").path))
        #expect(try Data(contentsOf: root.appendingPathComponent("store/opt/codex/bin/codex-exec-server")) == bytes)
        let inventory = try store.bottleInventory()
        var formula = package
        formula.removeValue(forKey: "cask_binaries")
        formula["bottle_url"] = "https://ghcr.io/v2/homebrew/core/codex/blobs/sha256:" + TreeManifest.hash(bytes)
        #expect(throws: (any Error).self) {
            try resolved(formula).review(requested: "codex", upgrading: true, job: UUID(), inventory: inventory)
        }
        #expect(try Data(contentsOf: active) == bytes)
        _ = try store.uninstall(store.removalPlan(["codex"]), connected: { true }, isRunning: { _ in false })
        #expect(!FileManager.default.fileExists(atPath: active.path))
    }
}

@Test func nodeUpgradeAdoptsLegacyNpmLinkAndRemovesDispatcherOnUninstall() throws {
    try fixture { root, store, source, _ in
        let data = try bottle("node", command: "npm")
        let plan = try BottlePlan(requested: "node", manifests: [data])
        let generation = plan.generations[0].manifest.generation
        let directory = source.appendingPathComponent("pkg/node/\(generation)/bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: directory.appendingPathComponent("npm"))
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        let path = root.appendingPathComponent("store/bin/npm").path
        let files = FileManager.default
        #expect(try files.destinationOfSymbolicLink(atPath: path) == "bru")

        let upgrade = try BottlePlan(requested: "node", manifests: [data], upgrading: true)
        try files.removeItem(atPath: path)
        try files.createSymbolicLink(atPath: path, withDestinationPath: "unmanaged")
        #expect(throws: (any Error).self) { try store.bottleState(for: upgrade) }
        try files.removeItem(atPath: path)
        try files.createSymbolicLink(atPath: path, withDestinationPath: "../pkg/node/\(generation)/bin/npm")
        let review = try store.bottleReview(upgrade, job: UUID())
        #expect(!review.current)
        _ = try store.publishBottle(upgrade, source: source, expectedState: review.state) { true }
        #expect(try files.destinationOfSymbolicLink(atPath: path) == "bru")
        #expect(try store.bottleReview(upgrade, job: UUID()).current)
        _ = try store.uninstall(store.removalPlan(["node"]), connected: { true }, isRunning: { _ in false })
        #expect(throws: (any Error).self) { try files.destinationOfSymbolicLink(atPath: path) }
    }
}

@Test func tapDependencySurvivesNewRepositoryCommitAndNoticeWording() throws {
    try fixture { _, store, source, _ in
        let name = "formula.openai.tools.softnet", url = "https://example.com/softnet.tar.gz"
        let digest = String(repeating: "a", count: 64)
        func receipt(_ commit: String, content: String = "hello") throws -> Data {
            let revision = String(repeating: commit, count: 40)
            let notices = ["Run openai/tools/softnet from commit-\(revision) in a file-only sandbox.",
                "Download \(url). " + (commit == "a" ? "Publish the CLI and shell completions from this tap." : "Review the staged files and public destinations before publication.")]
            let review = FormulaPublication(source_url: "https://github.com/openai/homebrew-tools/blob/\(revision)/Formula/softnet.rb",
                source: "class Softnet < Formula", downloads: [.init(urls: [url], sha256: digest)])
            let identity = PreparedGeneration.Identity(recipe: "homebrew-formula-v1", name: name, version: "0.26.0",
                bottle_url: url, bottle_digest: digest, bottle_tag: "commit-" + revision,
                metadata_digest: String(repeating: commit, count: 64), dependencies: [],
                preparation_digest: digest, preparation_notices: notices, formula_review: review, keg_only: false)
            let entries = try PreparedGeneration.decode(bottle("softnet", content: Data(content.utf8))).entries
            return try JSONEncoder().encode(PreparedGeneration(format: 1, identity: String(decoding: JSONEncoder().encode(identity), as: UTF8.self), entries: entries))
        }
        let original = try receipt("a"), incoming = try receipt("b")
        let directory = source.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent("softnet")
        try Data("hello".utf8).write(to: staged)
        #expect(chmod(staged.path, 0o4555) == 0)
        let sealed = try store.sealPreparedGeneration(source: source, manifest: original)
        let installed = sealed.directory.appendingPathComponent("bin/softnet")
        var info = stat()
        #expect(lstat(installed.path, &info) == 0)
        #expect(info.st_mode & 0o7777 == 0o555)
        #expect(try store.sealPreparedGeneration(source: source, manifest: incoming).receipt == original)

        #expect(chmod(installed.path, 0o4555) == 0)
        #expect(try store.sealPreparedGeneration(source: source, manifest: incoming).receipt == original)
        #expect(throws: (any Error).self) {
            try store.sealPreparedGeneration(source: source, manifest: receipt("b", content: "other"))
        }
        #expect(chmod(installed.path, 0o4755) == 0)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: incoming) }
        try Data("other".utf8).write(to: installed)
        #expect(chmod(installed.path, 0o4555) == 0)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: incoming) }
    }
}

@Test func setuidSoftnetFromAnotherPackageIsRejected() throws {
    try fixture { _, store, source, _ in
        let data = try bottle("other", command: "softnet")
        let bin = source.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: bin.appendingPathComponent("softnet"))
        let sealed = try store.sealPreparedGeneration(source: source, manifest: data)
        #expect(chmod(sealed.directory.appendingPathComponent("bin/softnet").path, 0o4555) == 0)
        #expect(throws: (any Error).self) { try store.sealPreparedGeneration(source: source, manifest: data) }
    }
}

@Test func batchUpgradeKeepsIndependentRootsWhenDependencyCannotSeal() throws {
    try fixture { root, store, source, _ in
        func stage(_ name: String, _ version: String, dependency: String? = nil) throws -> Data {
            let bin = source.appendingPathComponent("pkg/\(name)/\(version)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data(version.utf8).write(to: bin.appendingPathComponent(name))
            let data = try versionedBottle(name, version: version, content: Data(version.utf8))
            guard let dependency else { return data }
            var receipt = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let raw = try #require(receipt["identity"] as? String)
            var identity = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            identity["dependencies"] = [["name": dependency]]
            receipt["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
            return try JSONSerialization.data(withJSONObject: receipt)
        }
        let names = "first\nblocked\nlast"
        let initial = try BottlePlan(requested: names, manifests: [stage("first", "1"), stage("blocked", "1"), stage("last", "1")])
        _ = try store.publishBottle(initial, source: source, expectedState: store.bottleState(for: initial)) { true }
        let upgrade = try BottlePlan(requested: names, manifests: [stage("first", "2"), stage("blocked", "2", dependency: "missing"),
            versionedBottle("missing"), stage("last", "2")], upgrading: true)
        let review = try store.bottleReview(upgrade, job: UUID())
        #expect(throws: (any Error).self) {
            try store.publishBottle(upgrade, source: source, expectedState: "stale") { true }
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/first")) == Data("1".utf8))
        do {
            _ = try store.publishBottle(upgrade, source: source, expectedState: review.state) { true }
            Issue.record("Expected a partial upgrade")
        } catch let outcome as PartialInstallation {
            #expect(outcome.succeeded == ["first", "last"])
            #expect(outcome.failures.count == 1)
            #expect(outcome.failures[0].contains("blocked") && outcome.failures[0].contains("missing"))
        }
        for name in ["first", "blocked", "last"] {
            #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/" + name)) == Data((name == "blocked" ? "1" : "2").utf8))
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/opt/missing").path))
    }
}

@Test func approvalDelayDoesNotConsumeThePreparationBudget() throws {
    let resolution = ContinuousClock.now
    try InstallationPhase.resolution.check(started: resolution, connected: true, now: resolution + .seconds(20))
    let approved = resolution + .seconds(24 * 3600)
    try InstallationPhase.approvedBottles.check(started: approved, connected: true, now: approved + .seconds(601))
    for phase in InstallationPhase.allCases {
        #expect(phase.limit < InstallationPhase.replyTimeout)
        try phase.check(started: approved, connected: true, now: approved + phase.limit - .seconds(1))
        #expect(throws: InstallError.self) {
            try phase.check(started: approved, connected: true, now: approved + phase.limit)
        }
        #expect(throws: InstallError.self) {
            try phase.check(started: approved, connected: false, now: approved)
        }
    }
}

private func cleanupFixture(old: Data = Data("old".utf8), _ action: (InstallationStore, URL) throws -> Void) throws {
    try fixture { root, store, source, _ in
        for (version, content) in [("1.0", old), ("2.0", Data("current".utf8))] {
            let plan = try BottlePlan(requested: "example", manifests: [versionedBottle(version: version, content: content)], upgrading: version != "1.0")
            let bin = source.appendingPathComponent("pkg/example/\(version)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try content.write(to: bin.appendingPathComponent("example"))
            _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        }
        try action(store, root.appendingPathComponent("store"))
    }
}

@Test func cleanupPreservesActiveFilesLinksAndIntent() throws {
    try cleanupFixture { store, base in
        let inventory = try store.bottleInventory()
        let plan = try store.cleanupPlan(["example"])
        #expect(plan.items.map(\.directory) == ["1.0"])
        let review = try plan.review(job: UUID())
        #expect(review.cleaning == true && review.removing != true && review.removalPlanDigest == nil)
        #expect(review.removedDestinations == ["/opt/bru/pkg/example/1.0"])
        #expect(try plan.review(job: UUID()).digest != review.digest)
        #expect(throws: (any Error).self) { try store.clean(plan) { false } }
        _ = try store.clean(plan) { true }
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("pkg/example/1.0").path))
        #expect(try Data(contentsOf: base.appendingPathComponent("bin/example")) == Data("current".utf8))
        #expect(try store.bottleInventory() == inventory)
        #expect(try store.cleanupPlan([]).items.isEmpty)
        #expect(throws: (any Error).self) { try store.clean(plan) { true } }
        #expect(throws: (any Error).self) { try store.cleanupPlan(["../pkg"]) }
    }
}

@Test func cleanupRechecksPublicLinksAndRelocationAliases() throws {
    try cleanupFixture { store, base in
        let plan = try store.cleanupPlan([])
        let alias = BottlePlan.relocationAlias("/opt/bru/pkg/example/1.0")
        for (path, target) in [("bin/pin", "../pkg/example/1.0/bin/example"), (alias, "example/1.0")] {
            let link = base.appendingPathComponent(path)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: target)
            #expect(try store.cleanupPlan([]).items.isEmpty)
            #expect(throws: (any Error).self) { try store.clean(plan) { true } }
            try FileManager.default.removeItem(at: link)
        }
        #expect(try store.cleanupPlan([]) == plan)
    }
}

@Test func cleanupDefersWhenAnOldExecutableStartsDuringReview() throws {
    try cleanupFixture(old: Data(contentsOf: URL(fileURLWithPath: "/bin/sleep"))) { store, base in
        let plan = try store.cleanupPlan([])
        #expect(plan.items.count == 1)
        let sleeper = Process()
        sleeper.executableURL = base.appendingPathComponent("pkg/example/1.0/bin/example")
        sleeper.arguments = ["60"]
        try sleeper.run()
        defer { if sleeper.isRunning { sleeper.terminate() }; sleeper.waitUntilExit() }
        #expect(try store.cleanupPlan([]).items.isEmpty)
        #expect(throws: (any Error).self) { try store.clean(plan) { true } }
        #expect(sleeper.isRunning)
    }
}

@Test func cleanupRefusesChangedContentsAndProcessInspectionErrors() throws {
    try cleanupFixture { store, base in
        let plan = try store.cleanupPlan([])
        #expect(throws: (any Error).self) {
            try store.clean(plan, connected: { true }, isRunning: { _ in throw InstallError.canceled })
        }
        let exe = base.appendingPathComponent("pkg/example/1.0/bin/example")
        try Data("bad".utf8).write(to: exe, options: .atomic)
        #expect(throws: (any Error).self) { try store.clean(plan) { true } }
        #expect(FileManager.default.fileExists(atPath: exe.path))
    }
}

@Test func cleanupRecoveryOnlyFinishesDetachedGeneration() throws {
    try cleanupFixture { store, base in
        let plan = try store.cleanupPlan([])
        let trash = base.appendingPathComponent(".cleanup-trash")
        #expect(throws: (any Error).self) {
            try store.clean(plan, connected: { true }, isRunning: { _ in false }, afterDetach: { throw InstallError.canceled })
        }
        #expect(FileManager.default.fileExists(atPath: trash.path))
        let recycled = base.appendingPathComponent("pkg/example/1.0")
        try FileManager.default.createDirectory(at: recycled, withIntermediateDirectories: false)
        _ = try store.bottleInventory()
        #expect(!FileManager.default.fileExists(atPath: trash.path))
        #expect(FileManager.default.fileExists(atPath: recycled.path))
        #expect(try Data(contentsOf: base.appendingPathComponent("bin/example")) == Data("current".utf8))
    }
}

@Test func cleanupPreservesUntrackedFilesAndRefusesOccupiedStaging() throws {
    try cleanupFixture { store, base in
        let plan = try store.cleanupPlan([])
        for path in ["pkg/example/1.0/.unknown", ".cleanup-trash"] {
            let file = base.appendingPathComponent(path)
            try Data("preserve".utf8).write(to: file)
            #expect(throws: (any Error).self) { try store.clean(plan) { true } }
            #expect(try Data(contentsOf: file) == Data("preserve".utf8))
            #expect(try store.cleanupPlan([]) == plan)
            try FileManager.default.removeItem(at: file)
        }
    }
}

@Test func explicitInventoryCanGrowPastOneTransactionAndReopen() throws {
    try fixture { root, store, source, plan in
        let names = Set((0..<2048).map { "fixture-\($0)" })
        try store.locked { try store.saveExplicitPackages(names) }
        let state = try store.bottleState(for: plan)
        _ = try store.publishBottle(plan, source: source, expectedState: state) { true }
        let base = root.appendingPathComponent("store")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(".bottle-activation.json").path))
        #expect(try Data(contentsOf: base.appendingPathComponent("bin/example")) == Data("hello".utf8))
        let reopened = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
        #expect(try reopened.locked { try reopened.explicitPackages() } == names.union(["example"]))
    }
}

@Test func explicitInventoryRejectsOverflowBeforeCommitEvenAfterReview() throws {
    try fixture { root, store, source, plan in
        let state = try store.bottleState(for: plan)
        // Compact JSON costs three extra bytes per name and one for the array.
        var full = Set((0..<8004).map { String(repeating: "x", count: 124) + String(format: "%04d", $0) })
        full.insert(String(repeating: "y", count: 48))
        #expect(try JSONEncoder().encode(full.sorted()).count == 1024 * 1024)
        try store.locked { try store.saveExplicitPackages(full) }
        #expect(throws: (any Error).self) { try store.missingBottles(["example"], keepingInstalledListed: false) }
        do {
            _ = try store.publishBottle(plan, source: source, expectedState: state) { true }
            Issue.record("Oversized inventory was committed")
        } catch {
            #expect(error.localizedDescription.contains("1 MiB"))
        }
        let base = root.appendingPathComponent("store")
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(".bottle-activation.json").path))
        let reopened = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
        #expect(try reopened.locked { try reopened.explicitPackages() } == full)
        #expect(try reopened.publicLink("opt/example") == nil)
        #expect(try reopened.publicLink("bin/example") == nil)
    }
}

// Exercise real receipt and link publication without adding thousands of fsyncs to every test run.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_LARGE_STORE"] == "1"))
func explicitInventoryRecoversPackage2049WithFullStore() throws {
    try fixture { root, store, source, plan in
        for start in [0, 1024] {
            let names = (start..<(start + 1024)).map { "pkg\($0)" }
            let batch = try BottlePlan(requested: names.joined(separator: "\n"), manifests: names.map { try bottle($0) })
            for item in batch.generations {
                let name = item.identity.name
                let bin = source.appendingPathComponent("pkg/\(name)/\(item.manifest.generation)/bin")
                try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
                try Data("hello".utf8).write(to: bin.appendingPathComponent(name))
            }
            _ = try store.publishBottle(batch, source: source, expectedState: store.bottleState(for: batch)) { true }
        }
        #expect(try store.locked { try store.explicitPackages().count } == 2048)
        // Simulate interruption after the first public link, before saving the new inventory.
        let entry = plan.generations[0]
        _ = try store.sealPreparedGeneration(source: source.appendingPathComponent("pkg/example/\(entry.manifest.generation)"), manifest: entry.data)
        struct Journal: Encodable { let format = 2; let manifests: [Data]; let requested: String; let links: [String: String] }
        let data = try JSONEncoder().encode(Journal(manifests: [entry.data], requested: "example", links: plan.links))
        try store.treeWrite(".bottle-activation.json", parent: store.root, bytes: data, mode: 0o400)
        let firstTarget = try #require(plan.links["bin/example"])
        try store.replacePublicLink("bin/example", target: firstTarget)
        let base = root.appendingPathComponent("store")
        let reopened = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
        let names = try reopened.locked { try reopened.explicitPackages() }
        #expect(names.count == 2049 && names.contains("example"))
        #expect(try reopened.installedBottles().packages.count == 2049)
        #expect(try reopened.publicLink("opt/example") == plan.links["opt/example"])
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent(".bottle-activation.json").path))
    }
}

@Test(arguments: ["promotion", "link", "staged", "protected"])
func inventoryChangesDuringPreparation(_ change: String) throws {
    try fixture { root, store, source, old in
        let client = try clientPlan(dependency: old.generations[0], source: source)
        _ = try store.publishBottle(client, source: source, expectedState: store.bottleState(for: client)) { true }
        let dependency = old.generations[0]
        let other = try bottle("other", dependency: ("example", dependency.manifest.generation))
        let plan = try BottlePlan(requested: "other", manifests: change == "protected"
            ? [other, dependency.data] : [bottle("other")])
        let inventory = try store.bottleInventory()
        let approval = try store.bottleInventory(forApproval: true)
        let review = try store.bottleReview(plan, job: UUID())
        let bin = source.appendingPathComponent("pkg/other/\(plan.generations.last!.manifest.generation)/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let staged = bin.appendingPathComponent("other")
        try Data("hello".utf8).write(to: staged)
        _ = try #require(try store.promoteInstalledBottle("example"))
        #expect(try store.bottleInventory() != inventory)
        #expect(try store.bottleInventory(forApproval: true) == approval)
        switch change {
        case "promotion":
            _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
            #expect(try store.explicitPackages() == ["client", "example", "other"])
            return
        case "link":
            try store.replacePublicLink("bin/other", target: "/tmp/unmanaged")
        case "staged":
            try Data("wrong".utf8).write(to: staged)
        default:
            let path = root.appendingPathComponent("store/pkg/example/\(old.generations[0].manifest.generation)/bin/example")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
            try Data("wrong".utf8).write(to: path)
        }
        #expect(throws: (any Error).self) {
            guard try store.bottleInventory(forApproval: true) == approval else { throw BottlePlan.invalid() }
            _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        }
        #expect(try store.publicLink("bin/other") == (change == "link" ? "/tmp/unmanaged" : nil))
        #expect(try store.publicLink("opt/other") == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_LARGE_STORE"] == "1"))
func smallClientReusesMoreThanFourGiBWithoutRestaging() throws {
    try fixture { root, store, source, original in
        let length = (4 << 30) + 1
        let item = original.generations[0]
        let relative = "pkg/example/\(item.manifest.generation)/bin/example"
        let file = source.appendingPathComponent(relative)
        let handle = try FileHandle(forUpdating: file)
        try handle.truncate(atOffset: UInt64(length))
        try handle.seek(toOffset: 0)
        let digest = try InstallationStore.treeDigest(handle, length: length)
        try handle.close()
        var manifest = try #require(JSONSerialization.jsonObject(with: item.data) as? [String: Any])
        var entries = try #require(manifest["entries"] as? [[String: Any]])
        entries[1]["size"] = length
        entries[1]["digest"] = digest
        manifest["entries"] = entries
        let large = try BottlePlan(requested: "example", manifests: [JSONSerialization.data(withJSONObject: manifest)])
        _ = try store.publishBottle(large, source: source, expectedState: store.bottleState(for: large)) { true }
        try FileManager.default.removeItem(at: source.appendingPathComponent("pkg/example"))
        let installed = root.appendingPathComponent("store/" + relative)
        let before = try FileManager.default.attributesOfItem(atPath: installed.path)
        let plan = try clientPlan(dependency: large.generations[0], source: source)
        let review = try store.bottleReview(plan, job: UUID())
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        let after = try FileManager.default.attributesOfItem(atPath: installed.path)
        #expect(after[.systemFileNumber] as? UInt64 == before[.systemFileNumber] as? UInt64)
        #expect(after[.size] as? Int == length)
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/client")) == Data("hello".utf8))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_LARGE_STORE"] == "1"))
func oversizedUpgradeJournalIsRejectedBeforeActivation() throws {
    try fixture { root, store, source, original in
        // Simulate six independently installed large receipts using legal trailing JSON whitespace.
        let names = ["one", "two", "three", "four", "five", "six"]
        var replacements: [Data] = []
        var links: [String: String] = [:]
        for name in names {
            let old = try BottlePlan(requested: name, manifests: [bottle(name)])
            let dir = "pkg/\(name)/\(old.generations[0].manifest.generation)"
            let bin = source.appendingPathComponent(dir + "/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: bin.appendingPathComponent(name))
            _ = try store.publishBottle(old, source: source, expectedState: store.bottleState(for: old)) { true }
            links.merge(old.links) { first, _ in first }
            let receipt = root.appendingPathComponent("store/" + dir + "/.irnbru-receipt.json")
            let manager = FileManager.default
            try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: receipt.path)
            let file = try FileHandle(forWritingTo: receipt)
            let length = try file.seekToEnd()
            try file.write(contentsOf: Data(repeating: 32, count: PreparedGeneration.maximumReceiptBytes - Int(length)))
            try file.close()
            try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: receipt.path)
            replacements.append(try upgradeFixture(original, source: source, name: name).generations[0].data)
        }
        let upgrade = try BottlePlan(requested: names.joined(separator: "\n"), manifests: replacements, upgrading: true)
        let review = try store.bottleReview(upgrade, job: UUID())
        do {
            _ = try store.publishBottle(upgrade, source: source, expectedState: review.state) { true }
            Issue.record("Published an upgrade with an oversized journal")
        } catch {
            #expect(error.localizedDescription.contains("recovery journal exceeds 1 GiB"))
        }
        for (path, target) in links { #expect(try store.publicLink(path) == target) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
        // Three old receipts alone exceed the new-manifest cap. Recovery must
        // apply that cap only to the incoming plan, including after interruption.
        let batch = try BottlePlan(requested: names.prefix(3).joined(separator: "\n"),
                                   manifests: Array(replacements.prefix(3)), upgrading: true)
        _ = try store.publishBottle(batch, source: source, expectedState: store.bottleState(for: batch)) { true }
        for (path, target) in batch.links { #expect(try store.publicLink(path) == target) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/.bottle-activation.json").path))
    }
}

@Test func batchInstallSealsOnlyCompleteRootsAndChecksOriginalState() throws {
    try fixture { root, store, source, _ in
        let bin = source.appendingPathComponent("pkg/healthy/1.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: bin.appendingPathComponent("healthy"))
        let plan = try BottlePlan(requested: "broken\nhealthy", manifests: [versionedBottle("broken"), versionedBottle("healthy")])
        let approved = try store.bottleReview(plan, job: UUID())
        #expect(throws: InstallError.self) {
            try store.publishBottle(plan, source: source, expectedState: "changed") { true }
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/healthy").path))
        do {
            _ = try store.publishBottle(plan, source: source, expectedState: approved.state) { true }
            Issue.record("Expected a partial install")
        } catch let result as PartialInstallation {
            #expect(result.succeeded == ["healthy"])
            #expect(result.failures.count == 1 && result.failures[0].contains("broken"))
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/healthy")) == Data("hello".utf8))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/opt/broken").path))
    }
}

@Test func batchInstallIsolatesLinkConflictsAndMissingDependencyCommands() throws {
    try fixture { root, store, source, _ in
        var inputs: [[String: Any]] = []
        var manifests: [String: Data] = [:]
        func add(_ name: String, command: String? = nil, dependency: String? = nil, missingCommand: Bool = false) throws {
            var object = try #require(JSONSerialization.jsonObject(with: versionedBottle(name, command: command)) as? [String: Any])
            var identity = try #require(JSONSerialization.jsonObject(with: Data((object["identity"] as! String).utf8)) as? [String: Any])
            let dependencies = [dependency].compactMap { $0 }
            identity["dependencies"] = dependencies.map { ["name": $0] }
            object["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
            if missingCommand {
                object["entries"] = [["path": "libexec", "kind": "directory"],
                                     ["path": "libexec/tool", "kind": "symlink", "target": "/opt/bru/opt/runtime/bin/missing"]]
            }
            manifests[name] = try JSONSerialization.data(withJSONObject: object)
            identity["dependencies"] = dependencies
            identity["notices"] = [String]()
            inputs.append(identity)
        }
        try add("runtime")
        try add("consumer", dependency: "runtime", missingCommand: true)
        try add("occupied")
        try add("parent", dependency: "occupied")
        try add("one", command: "common")
        try add("two", command: "common")
        try add("healthy", dependency: "runtime")
        let resolution = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: inputs))
        let names = "consumer\noccupied\nparent\none\ntwo\nhealthy"
        let job = UUID()
        let bin = root.appendingPathComponent("store/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: bin.appendingPathComponent("occupied"))
        let review = try resolution.review(requested: names, upgrading: false, job: job, inventory: store.bottleInventory(forApproval: true))
        #expect(throws: InstallError.self) {
            try resolution.preparedReview(requested: names, upgrading: false, batch: false,
                manifests: manifests, skipped: [:], hooks: []) { try store.bottleReview($0, job: job) }
        }
        let (plan, final) = try resolution.preparedReview(requested: names, upgrading: false, batch: true,
            manifests: manifests, skipped: [:], hooks: []) { try store.bottleReview($0, job: job) }
        #expect(final.job == review.job)
        #expect(final.requested == "healthy")
        #expect(final.skippedPackages?.count == 5)
        #expect(final.skippedPackages?["consumer"]?.contains("missing") == true)
        #expect(final.skippedPackages?["parent"]?.contains("occupied") == true)
        #expect(plan.generations.map(\.identity.name) == ["runtime", "healthy"])
        for name in ["healthy", "runtime"] {
            let folder = source.appendingPathComponent("pkg/\(name)/1.0/bin")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("hello".utf8).write(to: folder.appendingPathComponent(name))
        }
        _ = try store.publishBottle(plan, source: source, expectedState: final.state) { true }
        #expect(try Data(contentsOf: bin.appendingPathComponent("occupied")) == Data("original".utf8))
        #expect(try Data(contentsOf: bin.appendingPathComponent("healthy")) == Data("hello".utf8))
        #expect(!FileManager.default.fileExists(atPath: bin.appendingPathComponent("common").path))
    }
}

@Test func racketLinksOnlyToDeclaredSealedOpenSSLLibraries() throws {
    func plan(_ target: String, library: String = "libssl.4.dylib") throws -> BottlePlan {
        var racket = try #require(JSONSerialization.jsonObject(with: versionedBottle("minimal-racket")) as? [String: Any])
        var identity = try #require(JSONSerialization.jsonObject(with: Data((racket["identity"] as! String).utf8)) as? [String: Any])
        identity["dependencies"] = [["name": "openssl@4"]]
        racket["identity"] = String(decoding: try JSONSerialization.data(withJSONObject: identity), as: UTF8.self)
        racket["entries"] = [["path": "lib", "kind": "directory"], ["path": "lib/racket", "kind": "directory"],
                             ["path": "lib/racket/libssl.4.dylib", "kind": "symlink", "target": target]]
        var ssl = try #require(JSONSerialization.jsonObject(with: versionedBottle("openssl@4")) as? [String: Any])
        var entries = try #require(ssl["entries"] as? [[String: Any]])
        entries[0]["path"] = "lib"
        entries[1]["path"] = "lib/" + library
        ssl["entries"] = entries
        return try BottlePlan(requested: "minimal-racket", manifests: [racket, ssl].map { try JSONSerialization.data(withJSONObject: $0) })
    }
    let link = "../../../../../opt/openssl@4/lib/libssl.4.dylib"
    _ = try plan(link)
    _ = try plan("/opt/bru/opt/openssl@4/lib/libssl.4.dylib")
    #expect(throws: InstallError.self) { try plan("../" + link) }
    #expect(throws: InstallError.self) { try plan(link, library: "libcrypto.4.dylib") }
}

@Test func siblingFileFailurePreventsPublicationAndAllowsRetry() throws {
    try fixture { root, store, source, original in
        let item = original.generations[0]
        var receipt = try #require(JSONSerialization.jsonObject(with: item.data) as? [String: Any])
        var entries = try #require(receipt["entries"] as? [[String: Any]])
        let bin = source.appendingPathComponent("pkg/example/\(item.manifest.generation)/bin")
        let bytes = try Data(contentsOf: bin.appendingPathComponent("example"))
        for index in 1...6 {
            var sibling = entries[1]
            sibling["path"] = "bin/tool\(index)"
            entries.append(sibling)
            try bytes.write(to: bin.appendingPathComponent("tool\(index)"))
        }
        receipt["entries"] = entries
        let plan = try BottlePlan(requested: "example", manifests: [JSONSerialization.data(withJSONObject: receipt)])
        let state = try store.bottleState(for: plan)
        let damaged = bin.appendingPathComponent("tool2")
        try Data(repeating: 0, count: bytes.count).write(to: damaged)
        #expect(throws: (any Error).self) {
            try store.publishBottle(plan, source: source, expectedState: state) { true }
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/bin/example").path))
        try bytes.write(to: damaged)
        _ = try store.publishBottle(plan, source: source, expectedState: state) { true }
        for index in 1...6 {
            #expect(try Data(contentsOf: root.appendingPathComponent("store/bin/tool\(index)")) == bytes)
        }
    }
}
