import Foundation
import Testing
@testable import IrnBruInstallation

private func resolvedFixture() -> [String: Any] {
    let digest = String(repeating: "a", count: 64)
    return ["name": "fixture", "version": "1.0", "bottle_url": "https://ghcr.io/v2/homebrew/core/fixture/blobs/sha256:" + digest,
            "bottle_digest": digest, "bottle_tag": "arm64_tahoe", "metadata_digest": digest, "dependencies": [], "notices": [], "keg_only": false]
}
private func resolvedPlan(_ package: [String: Any]) throws -> ResolvedBottlePlan {
    try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [package]))
}
private func preparedResolvedFixture(_ package: [String: Any]) throws -> BottlePlan {
    var identity = package
    identity.removeValue(forKey: "notices")
    identity["recipe"] = "full-bottle-v7"
    identity["preparation_digest"] = String(repeating: "b", count: 64)
    let raw = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
    let manifest = try JSONSerialization.data(withJSONObject: ["format": 1, "identity": raw, "entries": [["path": "bin", "kind": "directory"]]])
    return try BottlePlan(requested: "fixture", manifests: [manifest], upgrading: true)
}
@Test func resolvedApprovalBindsInputsBeforePreparation() throws {
    let package = resolvedFixture(), plan = try resolvedPlan(package)
    let inventory = Data(#"{"packages":[]}"#.utf8), job = UUID()
    let review = try plan.review(requested: "fixture", upgrading: true, job: job, inventory: inventory)
    #expect(review.resolved == true)
    #expect(review.destinations.isEmpty)
    #expect(review.packages.first?.version == "1.0")
    try plan.validate(preparedResolvedFixture(package))
    var changed = package; changed["metadata_digest"] = String(repeating: "c", count: 64)
    #expect(throws: (any Error).self) { try plan.validate(preparedResolvedFixture(changed)) }
    var relinked = package; relinked["keg_only"] = true
    #expect(throws: (any Error).self) { try plan.validate(preparedResolvedFixture(relinked)) }
    let next = try resolvedPlan(changed).review(requested: "fixture", upgrading: true, job: job, inventory: inventory)
    #expect(review.digest != next.digest)
    var approval = BottleApproval(review: review, connection: job)
    try approval.consume(job: job.uuidString, digest: review.digest, connection: job, connected: true)
    #expect(throws: (any Error).self) { try approval.consume(job: job.uuidString, digest: review.digest, connection: job, connected: true) }
}
@Test func resolvedApprovalRejectsUnreviewedPackagesAndSources() throws {
    for (key, value) in [("dependencies", ["missing"] as Any), ("bottle_url", "https://example.com/file"), ("name", "gh"), ("notices", ["spoof\nline"])] {
        var package = resolvedFixture(); package[key] = value
        #expect(throws: (any Error).self) { try resolvedPlan(package) }
    }
    #expect(throws: (any Error).self) { try resolvedPlan(resolvedFixture()).review(requested: "other", upgrading: false, job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8)) }
}

@Test func batchResolutionBindsEveryRequestedRoot() throws {
    var second = resolvedFixture()
    second["name"] = "second"
    let plan = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [resolvedFixture(), second]))
    let job = UUID(), inventory = Data(#"{"packages":[]}"#.utf8)
    let review = try plan.review(requested: "fixture\nsecond", upgrading: false, job: job, inventory: inventory)
    #expect(review.packages.map(\.name) == ["fixture", "second"])
    for invalid in ["fixture", "fixture\nmissing", "fixture\nsecond\n", "fixture\nsecond\nfixture"] {
        #expect(throws: (any Error).self) {
            try plan.review(requested: invalid, upgrading: false, job: job, inventory: inventory)
        }
    }
}

@Test func migrationCanReviewMoreDependenciesThanRequestedPackages() throws {
    let names = (0..<280).map { "formula-\($0)" }
    let packages = names.enumerated().map { index, name in
        var package = resolvedFixture()
        package["name"] = name
        package["dependencies"] = index == names.count - 1 ? Array(names.dropLast(28)) : []
        return package
    }
    let plan = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: packages))
    let review = try plan.review(requested: names.suffix(28).joined(separator: "\n"), upgrading: false,
                                 job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8))
    #expect(review.packages.count == 280)
    #expect(try plan.review(requested: names.joined(separator: "\n"), upgrading: false, job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8)).packages.count == names.count)
}

@Test(arguments: [TapFormula.terraform, .packer, .terraformLS])
func hashicorpTapBindsItsSourceAndRejectsCoreConflicts(formula: TapFormula) throws {
    let name = formula.rawValue
    var package = resolvedFixture()
    package["name"] = formula.storeName
    package["version"] = "1.2.3"
    package["bottle_url"] = "https://releases.hashicorp.com/\(name)/1.2.3/\(name)_1.2.3_darwin_arm64.zip"
    package["bottle_tag"] = "tap-" + String(repeating: "a", count: 40)
    let plan = try resolvedPlan(package)
    let inventory = try JSONSerialization.data(withJSONObject: [
        "packages": [["name": name, "version": "1", "path": "/opt/bru/pkg/\(name)/1"]]
    ])
    #expect(throws: (any Error).self) {
        try plan.review(requested: formula.storeName, upgrading: false, job: UUID(), inventory: inventory)
    }
    let other = formula == .packer ? "terraform" : "packer"
    package["bottle_url"] = "https://releases.hashicorp.com/\(other)/1.2.3/\(other)_1.2.3_darwin_arm64.zip"
    #expect(throws: (any Error).self) { try resolvedPlan(package) }
}

@Test func awsRunnerRequiresItsArm64ReleaseURL() throws {
    var package = resolvedFixture()
    package["name"] = TapFormula.awsRunner.storeName
    package["version"] = "0.4.17"
    package["bottle_tag"] = "tap-" + String(repeating: "a", count: 40)
    let release = "https://github.com/aws/codecatalyst-runner-cli/releases/download/0.4.17/"
    package["bottle_url"] = release + "ccr_Darwin_arm64.tar.gz"
    _ = try resolvedPlan(package)
    package["bottle_url"] = release + "ccr_Darwin_x86_64.tar.gz"
    #expect(throws: (any Error).self) { try resolvedPlan(package) }
}


@Test func archiveConflictsComeFromTheRecipe() throws {
    let enos = try #require(TapFormula(storeName: "tap.hashicorp.enos"))
    #expect(!enos.conflictsWithCore)
}

@Test func genericDependenciesRequirePreviouslyReviewedFormulae() throws {
    func formula(_ name: String, dependencies: [String]) -> [String: Any] {
        var package = resolvedFixture()
        let tag = "commit-" + String(repeating: "a", count: 40)
        let url = "https://example.com/\(name).zip"
        package["name"] = "formula.vendor.tools." + name
        package["bottle_tag"] = tag
        package["bottle_url"] = url
        package["dependencies"] = dependencies
        package["notices"] = ["Run vendor/tools/\(name) from \(tag) in a file-only sandbox.",
                              "Download \(url). Publish the CLI and shell completions from this tap.",
                              "For requested completions, the worker may run \(name) completion with bash, zsh or fish in a separate sandbox."]
        return package
    }
    let consumer = formula("consumer", dependencies: ["fixture"])
    let plan = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [resolvedFixture(), consumer]))
    let review = try plan.review(requested: "formula.vendor.tools.consumer", upgrading: false,
                                 job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8))
    #expect(review.packages.map(\.name) == ["fixture", "formula.vendor.tools.consumer"])
    #expect(throws: (any Error).self) { try resolvedPlan(consumer) }
    let other = formula("other", dependencies: [])
    _ = try resolvedPlan(other)
    var conflicting = other
    conflicting["tap_conflicts"] = ["old"]
    let installed = Data(#"{"packages":[{"name":"formula.vendor.tools.old","path":"/opt/bru/opt/old","version":"1"}]}"#.utf8)
    #expect(throws: (any Error).self) {
        try resolvedPlan(conflicting).review(requested: "formula.vendor.tools.other", upgrading: false, job: UUID(), inventory: installed)
    }
    let reverse = Data(#"{"packages":[{"name":"formula.vendor.tools.old","path":"/opt/bru/opt/old","version":"1","tapConflicts":"other"}]}"#.utf8)
    #expect(throws: (any Error).self) {
        try resolvedPlan(other).review(requested: "formula.vendor.tools.other", upgrading: false, job: UUID(), inventory: reverse)
    }
    var undisclosed = other
    undisclosed["notices"] = Array((other["notices"] as! [String]).dropLast())
    #expect(throws: (any Error).self) { try resolvedPlan(undisclosed) }
    let nested = formula("consumer", dependencies: ["formula.vendor.tools.other"])
    _ = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [other, nested]))
    #expect(throws: (any Error).self) {
        try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [nested, other]))
    }
}

@Test func publicationApprovalBindsTheStagedCompanionNames() throws {
    let store = "formula.vendor.tools.widget", tag = "commit-" + String(repeating: "a", count: 40)
    let url = "https://example.com/widget.zip"
    let digest = String(repeating: "b", count: 64)
    let notices = ["Run vendor/tools/widget from \(tag) in a file-only sandbox.",
                   "Download \(url). Publish the CLI and shell completions from this tap."]
    let identity = PreparedGeneration.Identity(recipe: "homebrew-formula-v1", name: store, version: "1.0",
        bottle_url: url, bottle_digest: digest, bottle_tag: tag, metadata_digest: digest, dependencies: [],
        preparation_digest: digest, preparation_notices: notices, keg_only: false)
    let job = UUID(), connection = UUID()
    func review(_ commands: [String], links: [String: String] = [:], source: String = "class Widget < Formula; end",
                destination: String = "https://cdn.example.com/widget") throws -> BottleReview {
        var candidate = identity
        candidate.formula_review = FormulaPublication(source_url: "https://github.com/vendor/homebrew-tools/blob/" + tag.dropFirst(7) + "/widget.rb",
            source: source, downloads: [.init(urls: [url, destination], sha256: digest)])
        let encoded = String(decoding: try JSONEncoder().encode(candidate), as: UTF8.self)
        let dir = PreparedGeneration.Entry(path: "bin", kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
        let files = commands.map { command -> PreparedGeneration.Entry in
            if let target = links[command] {
                return .init(path: "bin/" + command, kind: "symlink", digest: nil, size: nil, executable: nil, target: target)
            }
            return PreparedGeneration.Entry(path: "bin/" + command, kind: "file", digest: digest, size: 8, executable: true, target: nil)
        }
        let manifest = PreparedGeneration(format: 1, identity: encoded, entries: [dir] + files)
        let plan = try BottlePlan(requested: store, manifests: [JSONEncoder().encode(manifest)])
        let paths = commands.map { "/opt/bru/bin/" + $0 }.joined(separator: ", ")
        #expect(plan.commandPublicationNotices == (commands == ["widget"] ? [] : ["Publish vendor/tools/widget commands at " + paths]))
        return try plan.review(job: job, state: "fixture")
    }
    let expected = try review(["widget", "widget-helper"]), changed = try review(["widget", "widget-other"])
    let single = try review(["widget"])
    #expect(single.formulaReviews?[store]?.downloads.first?.urls.last == "https://cdn.example.com/widget")
    #expect(single.formulaFiles?[store] == ["bin/widget"])
    #expect(single.digest != (try review(["widget"], source: "# rewritten formula")).digest)
    #expect(single.digest != (try review(["widget"], destination: "https://other.example.com/widget")).digest)
    #expect(throws: (any Error).self) { try review(["widget"], destination: "http://cdn.example.com/widget") }
    let linked = try review(["widget", "widgetx"], links: ["widgetx": "widget"])
    #expect(linked.destinations.contains("/opt/bru/bin/widgetx"))
    for target in ["../widget", "/bin/widget", "widgetx", "missing"] {
        #expect(throws: (any Error).self) { try review(["widget", "widgetx"], links: ["widgetx": target]) }
    }
    #expect(throws: (any Error).self) { try review(["bru", "widget"], links: ["bru": "widget"]) }
    let alias = try review(["short"])
    #expect(alias.destinations.contains("/opt/bru/bin/short"))
    #expect(alias.digest != (try review(["widget"])).digest)
    #expect(throws: (any Error).self) { try review(["bru"]) }
    #expect(expected.destinations.contains("/opt/bru/bin/widget-helper"))
    #expect(expected.digest != changed.digest)
    var approval = BottleApproval(review: expected, connection: connection)
    #expect(throws: (any Error).self) {
        try approval.consume(job: job.uuidString, digest: changed.digest, connection: connection, connected: true)
    }
}
