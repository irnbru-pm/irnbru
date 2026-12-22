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
private func preparedResolvedFixture(_ package: [String: Any], upgrading: Bool = true) throws -> BottlePlan {
    var identity = package
    identity.removeValue(forKey: "notices")
    identity["recipe"] = "full-bottle-v7"
    identity["preparation_digest"] = String(repeating: "b", count: 64)
    let raw = String(decoding: try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]), as: UTF8.self)
    let manifest = try JSONSerialization.data(withJSONObject: ["format": 1, "identity": raw, "entries": [["path": "bin", "kind": "directory"]]])
    return try BottlePlan(requested: package["name"] as! String, manifests: [manifest], upgrading: upgrading)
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
    #expect(review.packages.first?.resolutionDigest != next.packages.first?.resolutionDigest)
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
                              "Download \(url). Review the staged files and public destinations before publication.",
                              "The formula may invoke verified archive executables in a separate offline sandbox."]
        return package
    }
    var measured = formula("large", dependencies: [])
    measured["download_bytes"] = 1_670_815_736
    let initial = try resolvedPlan(measured).review(requested: "formula.vendor.tools.large", upgrading: false,
                                                    job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8))
    let item = try #require(initial.packages.first)
    let approved = try #require(item.downloadBytes)
    #expect(approved == 1_670_815_736)
    #expect(throws: (any Error).self) {
        try DownloadSizeRequest(package: item.name, sha256: item.bottleDigest, limit: approved).review(for: initial)
    }
    #expect(try DownloadSizeRequest(package: item.name, sha256: item.bottleDigest, limit: approved + 1)
        .review(for: initial).downloadSize?.limit == approved + 1)
    let consumer = formula("consumer", dependencies: ["fixture"])
    let plan = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [resolvedFixture(), consumer]))
    let review = try plan.review(requested: "formula.vendor.tools.consumer", upgrading: false,
                                 job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8))
    #expect(review.packages.map(\.name) == ["fixture", "formula.vendor.tools.consumer"])
    let artifact = try #require(review.packages.last)
    let request = DownloadSizeRequest(package: artifact.name, sha256: artifact.bottleDigest, limit: 1 << 30)
    let large = try request.review(for: review)
    #expect(large.downloadSize == request)
    let url = "https://example.com/archive"
    let redirect = ReviewedInput(url: "https://cdn.example.com/file", pin: artifact.bottleDigest, origin: url)
    let supplement = DownloadSizeRequest(package: artifact.name, sha256: artifact.bottleDigest, limit: 0, inputs: [redirect])
    let next = try supplement.review(for: review)
    #expect(next.job == review.job && next.digest != review.digest)
    #expect(next.preparationNotices?.contains(redirect.description) == true)
    var changed = supplement
    changed.inputs = [.init(url: "https://other.example.com/file", pin: artifact.bottleDigest, origin: url)]
    #expect(try changed.review(for: review).digest != next.digest)
    changed.inputs = [.init(url: "http://example.com/file", pin: artifact.bottleDigest, origin: url)]
    #expect(throws: (any Error).self) { try changed.review(for: review) }
    let increased = DownloadSizeRequest(package: artifact.name, sha256: artifact.bottleDigest, limit: request.limit + 1)
    #expect(try increased.review(for: review).digest != large.digest)
    #expect(throws: (any Error).self) {
        try DownloadSizeRequest(package: artifact.name, sha256: String(repeating: "e", count: 64), limit: request.limit).review(for: review)
    }
    #expect(throws: (any Error).self) {
        try DownloadSizeRequest(package: artifact.name, sha256: artifact.bottleDigest, limit: 512 << 20).review(for: review)
    }
    for limit: UInt64 in [(4 << 30) + 1, .max] {
        let offer = DownloadSizeRequest(package: artifact.name, sha256: artifact.bottleDigest, limit: limit)
        #expect(try offer.review(for: review).downloadSize == offer)
    }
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
    var earlier = other
    var earlierNotices = Array((other["notices"] as! [String]).dropLast())
    earlierNotices.append("For requested completions, the worker may run other completion with bash, zsh or fish in a separate sandbox.")
    earlier["notices"] = earlierNotices
    let stored = try #require(SandboxedFormula("formula.vendor.tools.other"))
    #expect(stored.valid(version: earlier["version"] as! String, url: earlier["bottle_url"] as! String,
                         tag: earlier["bottle_tag"] as! String, notices: earlierNotices))
    #expect(throws: (any Error).self) { try resolvedPlan(earlier) }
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
                   "Download \(url). Review the staged files and public destinations before publication."]
    let identity = PreparedGeneration.Identity(recipe: "homebrew-formula-v1", name: store, version: "1.0",
        bottle_url: url, bottle_digest: digest, bottle_tag: tag, metadata_digest: digest, dependencies: [],
        preparation_digest: digest, preparation_notices: notices, keg_only: false)
    let job = UUID(), connection = UUID()
    func review(_ commands: [String], directory: String = "bin", links: [String: String] = [:], source: String = "class Widget < Formula; end",
                destination: String = "https://cdn.example.com/widget", extra: [PreparedGeneration.Entry] = []) throws -> BottleReview {
        var candidate = identity
        candidate.formula_review = FormulaPublication(source_url: "https://github.com/vendor/homebrew-tools/blob/" + tag.dropFirst(7) + "/widget.rb",
            source: source, downloads: [.init(urls: [url, destination], sha256: digest)])
        let encoded = String(decoding: try JSONEncoder().encode(candidate), as: UTF8.self)
        let dir = PreparedGeneration.Entry(path: directory, kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
        let files = commands.map { command -> PreparedGeneration.Entry in
            if let target = links[command] {
                return .init(path: directory + "/" + command, kind: "symlink", digest: nil, size: nil, executable: nil, target: target)
            }
            return PreparedGeneration.Entry(path: directory + "/" + command, kind: "file", digest: digest, size: 8, executable: true, target: nil)
        }
        let manifest = PreparedGeneration(format: 1, identity: encoded, entries: [dir] + files + extra)
        let plan = try BottlePlan(requested: store, manifests: [JSONEncoder().encode(manifest)])
        let paths = commands.map { "/opt/bru/" + directory + "/" + $0 }.joined(separator: ", ")
        #expect(plan.commandPublicationNotices == (commands == ["widget"] && directory == "bin" ? [] : ["Install vendor/tools/widget commands at " + paths]))
        return try plan.review(job: job, state: "fixture")
    }
    let expected = try review(["widget", "widget-helper"]), changed = try review(["widget", "widget-other"])
    let single = try review(["widget"])
    #expect(single.formulaReviews?[store]?.downloads.first?.urls.last == "https://cdn.example.com/widget")
    #expect(single.formulaFiles?[store] == ["bin/widget"])
    #expect(single.digest != (try review(["widget"], source: "# rewritten formula")).digest)
    #expect(single.digest != (try review(["widget"], destination: "https://other.example.com/widget")).digest)
    #expect(throws: (any Error).self) { try review(["widget"], destination: "http://cdn.example.com/widget") }
    let readme = PreparedGeneration.Entry(path: "bin/README.md", kind: "file", digest: digest, size: 8, executable: false, target: nil)
    let privateDirs = ["Frameworks", "Frameworks/A"].map {
        PreparedGeneration.Entry(path: $0, kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
    }
    let aliasDir = PreparedGeneration.Entry(path: "Frameworks/Current", kind: "symlink", digest: nil, size: nil, executable: nil, target: "A")
    let withPrivateFiles = try review(["widget"], extra: [readme, aliasDir] + privateDirs)
    #expect(!withPrivateFiles.destinations.contains("/opt/bru/bin/README.md"))
    #expect(throws: (any Error).self) {
        try review(["widget", "alias"], links: ["alias": "../Frameworks/Current"], extra: [aliasDir] + privateDirs)
    }
    let libraryDirs = ["lib", "lib/platform"].map {
        PreparedGeneration.Entry(path: $0, kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
    }
    for target in ["..", "../..", "../../.."] {
        let alias = PreparedGeneration.Entry(path: "lib/platform/legacy", kind: "symlink", digest: nil, size: nil, executable: nil, target: target)
        if target == ".." {
            #expect(try review(["widget"], extra: libraryDirs + [alias]).destinations.contains("/opt/bru/lib/platform/legacy"))
        } else {
            #expect(throws: (any Error).self) { try review(["widget"], extra: libraryDirs + [alias]) }
        }
    }
    let linked = try review(["widget", "widgetx"], links: ["widgetx": "widget"])
    #expect(linked.destinations.contains("/opt/bru/bin/widgetx"))
    for target in ["../widget", "/bin/widget", "/opt/bru/etc/widget", "../../../etc/widget", "widgetx", "missing"] {
        #expect(throws: (any Error).self) { try review(["widget", "widgetx"], links: ["widgetx": target]) }
    }
    #expect(throws: (any Error).self) { try review(["bru", "widget"], links: ["bru": "widget"]) }
    let alias = try review(["short"])
    #expect(alias.destinations.contains("/opt/bru/bin/short"))
    #expect(alias.digest != (try review(["widget"])).digest)
    #expect(throws: (any Error).self) { try review(["bru"]) }
    #expect(throws: (any Error).self) { try review(["BRU"]) }
    #expect(throws: (any Error).self) { try review(["BRU"], directory: "sbin") }
    #expect(try review(["WidgetAdmin"], directory: "sbin").destinations.contains("/opt/bru/sbin/WidgetAdmin"))
    #expect(expected.destinations.contains("/opt/bru/bin/widget-helper"))
    #expect(expected.digest != changed.digest)
    var approval = BottleApproval(review: expected, connection: connection)
    #expect(throws: (any Error).self) {
        try approval.consume(job: job.uuidString, digest: changed.digest, connection: connection, connected: true)
    }
}

@Test func serviceDefinitionMustMatchApprovedArguments() throws {
    var package = resolvedFixture()
    let definition: [String: Any] = ["arguments": ["bin/fixture", "-l", "localhost"], "keep_alive": true, "prefix_workdir": true]
    package["service"] = definition
    let plan = try resolvedPlan(package)
    try plan.validate(preparedResolvedFixture(package))
    var changed = definition
    changed["arguments"] = ["bin/fixture", "-l", "0.0.0.0"]
    package["service"] = changed
    #expect(throws: (any Error).self) { try plan.validate(preparedResolvedFixture(package)) }
    changed["arguments"] = ["../fixture"]
    package["service"] = changed
    #expect(throws: (any Error).self) { try resolvedPlan(package) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_DOWNLOAD_REVIEW_FIXTURE"] != nil))
func reviewsPinnedDownloadSizeRequest() throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_DOWNLOAD_REVIEW_FIXTURE"]))
    let plan = try ResolvedBottlePlan(data: Data(contentsOf: root.appendingPathComponent("resolved.json")))
    let base = try plan.review(requested: try #require(ProcessInfo.processInfo.environment["IRNBRU_DOWNLOAD_REVIEW_ROOT"]),
                               upgrading: false, job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8))
    let request = try JSONDecoder().decode(DownloadSizeRequest.self, from: Data(contentsOf: root.appendingPathComponent("out/download-review-0.json")))
    let review = try request.review(for: base)
    let connection = UUID()
    var approval = BottleApproval(review: review, connection: connection)
    try approval.consume(job: base.job.uuidString, digest: review.digest, connection: connection, connected: true)
    try JSONEncoder().encode(review).write(to: root.appendingPathComponent("verified-review.json"))
}

@Test func standaloneCaskChecksSourceAndConflictsInBothDirections() throws {
    let digest = String(repeating: "a", count: 64)
    func resolve(_ name: String, conflicts: [String], source: String = "claude") throws -> ResolvedBottlePlan {
        let package: [String: Any] = ["name": name, "version": "1.0", "bottle_url": "https://example.org/claude",
            "bottle_tag": "arm64_golden_gate", "bottle_digest": digest, "metadata_digest": digest,
            "dependencies": [], "keg_only": false, "cask_binaries": ["claude": source],
            "tap_conflicts": conflicts, "notices": []]
        return try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [package]))
    }
    let stable = try resolve("claude-code", conflicts: ["claude-code@latest"])
    let latest = try resolve("claude-code@latest", conflicts: [])
    let installedLatest = Data(#"{"packages":[{"name":"claude-code@latest","version":"1","path":"/opt/bru/opt/claude-code@latest","source":"homebrew/cask"}]}"#.utf8)
    let installedStable = Data(#"{"packages":[{"name":"claude-code","version":"1","path":"/opt/bru/opt/claude-code","source":"homebrew/cask","tapConflicts":"claude-code@latest"}]}"#.utf8)
    let review = try stable.review(requested: "claude-code", upgrading: false, job: UUID(), inventory: Data(#"{"packages":[]}"#.utf8))
    #expect(review.destinations == ["/opt/bru/bin/claude"])
    #expect(throws: (any Error).self) {
        try stable.review(requested: "claude-code", upgrading: false, job: UUID(), inventory: installedLatest)
    }
    #expect(throws: (any Error).self) {
        try latest.review(requested: "claude-code@latest", upgrading: false, job: UUID(), inventory: installedStable)
    }
    #expect(throws: (any Error).self) { try resolve("claude-code", conflicts: [], source: "bin/claude") }
}

@Test func batchesPublishOnlyApprovedSurvivors() throws {
    var second = resolvedFixture()
    second["name"] = "second"
    let resolution = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [resolvedFixture(), second]))
    let original = "fixture\nsecond"
    let plan = try preparedResolvedFixture(resolvedFixture(), upgrading: false)
    let skipped = ["second": "Build failed"]
    #expect(try BottlePlan.survivingRequest(original, skipped: skipped, batch: true) == "fixture")
    #expect(throws: (any Error).self) { try BottlePlan.survivingRequest(original, skipped: skipped, batch: false) }
    for invalid in [["foreign": "bad"], ["second": "line\nSkipped fixture"], ["fixture": "bad", "second": "bad"]] {
        #expect(throws: (any Error).self) { try BottlePlan.survivingRequest(original, skipped: invalid, batch: true) }
    }
    try resolution.validate(plan, skipped: ["second"])
    #expect(throws: (any Error).self) { try resolution.validate(plan) }
    #expect(throws: (any Error).self) { try resolution.validate(plan, skipped: ["fixture"]) }
    #expect(throws: (any Error).self) { try resolution.validate(plan, skipped: ["unknown"]) }
    let upgrade = try preparedResolvedFixture(resolvedFixture())
    let receipts = ["fixture": upgrade.generations[0].data]
    let (survivor, review) = try resolution.preparedReview(requested: original, upgrading: true, batch: true,
        manifests: receipts, skipped: skipped, hooks: []) { plan in
        try plan.review(job: UUID(), state: "state")
    }
    #expect(survivor.upgrading && review.upgrading)
    #expect(review.requested == "fixture")
    #expect(review.skippedPackages == skipped)
    #expect(throws: InstallError.self) {
        try resolution.preparedReview(requested: original, upgrading: true, batch: false,
            manifests: receipts, skipped: skipped, hooks: []) { _ in
                Issue.record("Single request accepted a partial plan")
                throw InstallError.canceled
            }
    }
    var changed = resolvedFixture()
    changed["metadata_digest"] = String(repeating: "c", count: 64)
    #expect(throws: (any Error).self) { try resolution.validate(preparedResolvedFixture(changed, upgrading: false), skipped: ["second"]) }
}

@Test(arguments: [false, true]) func batchPreflightAttributesConflictsToAllRequestingRootsOnly(upgrading: Bool) throws {
    func input(_ name: String, dependencies: [String] = []) -> [String: Any] {
        var result = resolvedFixture()
        result["name"] = name
        result["dependencies"] = dependencies
        return result
    }
    let inputs = [input("shared"), input("one", dependencies: ["shared"]), input("two", dependencies: ["one"]), input("independent")]
    let resolution = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: inputs))
    let request = "one\nindependent\ntwo"
    do {
        _ = try resolution.initialReview(requested: request, upgrading: upgrading, batch: true, job: UUID(),
                                        inventory: Data(#"{"packages":[]}"#.utf8)) {
            throw InstallError.conflict(["shared"], "Path occupied")
        }
        Issue.record("Unexpected approval")
    } catch {
        #expect(error.localizedDescription == "Affected packages: one, two\nPath occupied")
    }
    #expect(throws: InstallError.self) {
        try resolution.initialReview(requested: request, upgrading: upgrading, batch: true, job: UUID(), inventory: Data()) {
            throw InstallError.canceled
        }
    }
}

@Test func batchPreparedReviewRejectsExtraReceiptsAndInventoryErrors() throws {
    let item = resolvedFixture()
    let resolution = try resolvedPlan(item)
    let receipt = try preparedResolvedFixture(item, upgrading: false).generations[0].data
    var reviewed = false
    for manifests in [["fixture": receipt, "extra": receipt], ["fixture": receipt]] {
        #expect(throws: InstallError.self) {
            try resolution.preparedReview(requested: "fixture", upgrading: false, batch: true,
                                          manifests: manifests, skipped: [:], hooks: []) { _ in
                reviewed = true
                throw InstallError.message("Inventory changed")
            }
        }
        #expect(reviewed == (manifests.count == 1))
    }
}

@Test(arguments: [true, false]) func runningUpgradePolicyAppliesToPreparedBatch(skipRunning: Bool) throws {
    let first = resolvedFixture()
    var second = first
    second["name"] = "second"
    let resolution = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [first, second]))
    let manifests = try ["fixture": preparedResolvedFixture(first).generations[0].data,
                         "second": preparedResolvedFixture(second).generations[0].data]
    let job = UUID()
    let (_, review) = try resolution.preparedReview(requested: "fixture\nsecond", upgrading: true, batch: true,
        manifests: manifests, skipped: [:], hooks: [], skipRunning: skipRunning) { plan in
        try plan.review(job: job, state: "inventory", running: plan.requestedNames.contains("fixture") ? ["fixture"] : [])
    }
    #expect(review.upgrading && review.job == job)
    if skipRunning {
        #expect(review.requested == "second")
        #expect(review.skippedPackages?["fixture"]?.contains("--allow-running") == true)
        #expect(review.running == nil)
    } else {
        #expect(review.requested == "fixture\nsecond")
        #expect(review.skippedPackages == nil)
        #expect(review.running == ["fixture"])
    }
}
