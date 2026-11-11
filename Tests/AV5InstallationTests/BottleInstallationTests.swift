import Foundation
import Darwin
import Testing
import CProcessInfo
@testable import AV5Installation

@Test func workerFootprintCanBeInspectedAndFailsClosedForMissingProcess() {
    #expect(av_package_worker_footprint(getpid()) > 0)
    #expect(av_package_worker_footprint(-1) == -1)
}

private func bottle(_ name: String = "example", dependency: (String, String)? = nil,
                    content: Data = Data("hello".utf8)) throws -> Data {
    let hash = String(repeating: "a", count: 64)
    let identity = try JSONSerialization.data(withJSONObject: [
        "recipe": "full-bottle-v2", "name": name, "version": "1.0", "bottle_tag": "arm64_tahoe",
        "bottle_digest": hash, "bottle_url": "https://ghcr.io/v2/homebrew/core/\(name)/blobs/sha256:" + hash,
        "metadata_digest": hash, "dependencies": dependency.map { [["name": $0.0, "generation": $0.1]] } ?? []
    ], options: [.sortedKeys])
    return try JSONSerialization.data(withJSONObject: ["format": 1, "identity": String(decoding: identity, as: UTF8.self),
        "entries": [["path": "bin", "kind": "directory"], ["path": "bin/\(name)", "kind": "file",
            "size": content.count, "digest": TreeManifest.hash(content), "executable": true]]])
}
@Test func approvalBindsContentsStateJobAndConnectionAndIsOneUse() throws {
    let data = try bottle(), plan = try BottlePlan(requested: "example", manifests: [data])
    let job = UUID(), connection = UUID(), time = ContinuousClock.now
    let review = try plan.review(job: job, state: "state")
    #expect(review.digest != (try plan.review(job: UUID(), state: "state")).digest)
    #expect(review.digest != (try plan.review(job: job, state: "changed")).digest)
    let different = try BottlePlan(requested: "example", manifests: [bottle(content: Data("changed".utf8))])
    #expect(review.digest != (try different.review(job: job, state: "state")).digest)
    for mismatch in 0..<5 {
        var permit = BottleApproval(review: review, connection: connection, now: time)
        #expect(throws: (any Error).self) {
            try permit.consume(job: mismatch == 0 ? UUID().uuidString : job.uuidString,
                digest: mismatch == 1 ? "wrong" : review.digest, connection: mismatch == 2 ? UUID() : connection,
                connected: mismatch != 3, now: mismatch == 4 ? time.advanced(by: .seconds(301)) : time)
        }
        #expect(throws: (any Error).self) {
            try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true, now: time)
        }
    }
    var permit = BottleApproval(review: review, connection: connection, now: time)
    try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true, now: time)
    #expect(throws: (any Error).self) { try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true, now: time) }
}
@Test func planRejectsMissingOrUnrelatedDependenciesAndIsotopes() throws {
    let dependency = try bottle("dependency")
    let generation = try PreparedGeneration.decode(dependency).generation
    let parent = try bottle(dependency: ("dependency", generation))
    let good = try BottlePlan(requested: "example", manifests: [parent, dependency])
    #expect(good.generations.map(\.identity.name) == ["dependency", "example"])
    #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [parent]) }
    #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [bottle(), dependency]) }
    for name in ["bru", "gh", "awscli", "aws-cli"] {
        #expect(throws: (any Error).self) { try BottlePlan(requested: name, manifests: [bottle(name)]) }
        #expect(throws: (any Error).self) { try BottlePlan(requested: "jq", manifests: [bottle("jq"), bottle(name)]) }
    }
}
private func fixture(_ action: (URL, InstallationStore, URL, BottlePlan) throws -> Void) throws {
    let pointer = try #require(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(pointer) }
    let root = URL(fileURLWithPath: String(cString: pointer)).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = try bottle(), plan = try BottlePlan(requested: "example", manifests: [data])
    let source = root.appendingPathComponent("source")
    let package = source.appendingPathComponent("pkg/example/\(plan.generations[0].manifest.generation)/bin")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: package.appendingPathComponent("example"))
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
    for path in ["bin/bru", "bin/gh", "bin/aws"] {
        let data = try bottle()
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var entries = try #require(json["entries"] as? [[String: Any]])
        entries[1]["path"] = path
        json["entries"] = entries
        let changed = try JSONSerialization.data(withJSONObject: json)
        #expect(throws: (any Error).self) { try BottlePlan(requested: "example", manifests: [changed]) }
    }
}

@Test func keepsSuppliedExamplesInsideKegWithoutPublicLinks() throws {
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
        #expect(!review.destinations.contains { $0.contains("/etc") || $0.contains("/var") })
        #expect(review.destinations.allSatisfy { $0.hasPrefix("/opt/bru/") })
        _ = try store.publishBottle(plan, source: source, expectedState: store.bottleState(for: plan)) { true }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("store/etc").path))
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
