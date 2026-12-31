import Foundation
import Testing
import IrnBruInstallation
@testable import IrnBruHelper

@Test func onlyReviewedCoreClientsRequestManagedDependencies() {
    #expect(managedDependencies(["ruby", "sugarjar"]) == [.gh])
    #expect(managedDependencies(["iamy", "rosa-cli"]) == [.aws])
    #expect(managedDependencies(["sapling", "sugarjar", "rosa-cli"]) == [.gh, .aws])
    #expect(managedDependencies(["formula.owner.tap.sapling", "gh", "sugarjar@1"]).isEmpty)
}

@Test @MainActor func batchKeepsIndependentPackagesTogether() async throws {
    var attempts: [[String]] = [], completed: [String] = []
    let names = ["a", "b", "bad", "d"]
    let failures = try await runPackageBatch(names, batch: true) { group in
        attempts.append(group)
        if group.contains("bad") { throw PackageRequestFailure(message: "Affected packages: bad\ndownload failed") }
        completed += group
    }
    #expect(attempts == [names, ["a", "b", "d"]])
    #expect(completed == ["a", "b", "d"])
    #expect(failures == ["Skipped bad — download failed"])
}

@Test @MainActor func canceledPackageBatchDoesNotRetry() async throws {
    var attempts = 0
    await #expect(throws: InstallError.self) {
        try await runPackageBatch(["a", "b"], batch: true) { _ in
            attempts += 1
            throw InstallError.canceled
        }
    }
    #expect(attempts == 1)
}

@Test @MainActor func migrationRetriesOnlySurvivingRootsTogether() async throws {
    let names = ["python@3.14", "formula.mxcl.made.cig", "formula.mxcl.made.git-cryobank", "formula.dotenvx.brew.dotenvx"]
    var attempts: [[String]] = []
    let failures = try await runPackageBatch(names, batch: true) { group in
        attempts.append(group)
        if group.contains(names[1]) {
            throw PackageRequestFailure(message: "Affected packages: \(names[1])\n\(names[1]): build stopped\ntrace")
        }
    }
    #expect(attempts == [names, [names[0], names[2], names[3]]])
    #expect(failures == ["Skipped \(names[1]) — \(names[1]): build stopped"])
}

@Test func migrationConsentBindsCommandsAndSurvivingResolutions() throws {
    let name = "formula.mxcl.made.git-cryobank"
    let job = UUID()
    let paths = ["bin/cryobank", "bin/git-freeze", "bin/git-thaw"]
    let links = ["git-cryobank": Set(paths)]
    func review(_ names: [String], pin: String = "pin", state: String = "inventory",
                files: [String]? = nil, id: UUID = job, upgrading: Bool = false) throws -> BottleReview {
        var json: [String: Any] = [
            "current": false, "upgrading": upgrading, "previous": [], "job": id.uuidString,
            "requested": names.joined(separator: "\n"), "state": state, "digest": "job digest",
            "packages": names.map { ["name": $0, "version": "1", "generation": "", "bottleDigest": "archive", "resolutionDigest": pin] },
            "removedDestinations": [], "destinations": (files ?? []).map { "/opt/bru/" + $0 }, "resolved": files == nil
        ]
        if let files {
            json["formulaFiles"] = [name: files]
            json["formulaReviews"] = [name: ["source": "source", "source_url": "url", "downloads": []]]
        } else {
            json["formulaSources"] = [name: "source"]
        }
        return try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
    }
    let original = BatchApproval(try review([name, "tree"]), links: links)
    let upgrade = BatchApproval(try review([name, "tree"], upgrading: true), links: links)
    #expect(!original.coversRetry(upgrade))
    #expect(!upgrade.coversRetry(upgrade))
    #expect(try !upgrade.coversPublication(review([name, "tree"], files: paths, upgrading: true)))
    let fresh = BatchApproval(try review([name, "tree"]), links: [:])
    #expect(fresh.commands[name] == ["bin/git-cryobank"])
    #expect(try fresh.coversPublication(review([name, "tree"], files: ["bin/git-cryobank"])))
    #expect(try !fresh.coversPublication(review([name, "tree"], files: paths)))
    let retry = BatchApproval(try review([name], id: UUID()), links: links)
    #expect(original.coversRetry(retry))
    #expect(try !original.coversRetry(BatchApproval(review([name], pin: "changed"), links: links)))
    #expect(try !original.coversRetry(BatchApproval(review([name], state: "changed"), links: links)))
    #expect(try !original.coversRetry(BatchApproval(review([name, "extra"]), links: links)))
    #expect(try !original.coversRetry(BatchApproval(review([name]), links: ["git-cryobank": ["bin/other"]])))
    #expect(try original.coversPublication(review([name, "tree"], files: paths)))
    #expect(try !original.coversPublication(review([name, "tree"], files: paths + ["bin/other"])))
    #expect(try !original.coversPublication(review([name, "tree"], files: paths, id: UUID())))
    #expect(try !original.coversPublication(review([name], files: paths)))
    var partial = try review([name], files: paths)
    partial.skippedPackages = ["tree": "Failed"]
    #expect(original.coversPublication(partial))
    partial.skippedPackages = ["unapproved": "Failed"]
    #expect(!original.coversPublication(partial))
    var changed = try review([name], files: paths + ["bin/new"])
    let reason = changed.confirmationReason(after: original.review, additionalDownload: false, proposedCommands: original.commands)
    #expect(reason.contains("mxcl/made/git-cryobank"))
    #expect(reason.contains("differ from the original command list"))
    changed.skippedPackages = ["tree": "Failed"]
    #expect(!original.coversPublication(changed))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_MIGRATION_REPLAY"] != nil))
func migrationReplayNeedsOnlyInitialApproval() throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_MIGRATION_REPLAY"]))
    let output = root.appendingPathComponent("out")
    let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: output.appendingPathComponent("plan.json"))) as! [String: Any]
    let names = try #require(marker["requested"] as? [String])
    let generations = try #require(marker["generations"] as? [String: String])
    #expect((marker["skipped"] as? [String: String])?.isEmpty == true)
    #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("download-review-0.json").path))
    let resolution = try ResolvedBottlePlan(data: Data(contentsOf: root.appendingPathComponent("resolved.json")))
    let job = UUID()
    let request = names.joined(separator: "\n")
    let review = try resolution.review(requested: request, upgrading: false, job: job, inventory: Data(#"{"packages":[]}"#.utf8))
    let manifests = try Dictionary(uniqueKeysWithValues: generations.map {
        ($0.key, try Data(contentsOf: output.appendingPathComponent("pkg/\($0.key)/\($0.value).json")))
    })
    let (_, final) = try resolution.preparedReview(requested: request, upgrading: false, batch: true,
        manifests: manifests, skipped: [:], hooks: []) { try $0.review(job: job, state: "prepared") }
    let proposal = BatchApproval(review, links: [
        "cig": ["bin/cig"], "swift-sh": ["bin/swift-sh", "bin/swift-sh-edit"],
        "git-cryobank": ["bin/cryobank", "bin/git-freeze", "bin/git-thaw"],
        "dotenvx": ["bin/dotenvx", "bin/git-dotenvx"]
    ])
    #expect(proposal.commands.count == 4)
    #expect(proposal.coversPublication(final))
}

@Test @MainActor func migrationNeverBisectsUnattributedFailures() async {
    var attempts = 0
    await #expect(throws: PackageRequestFailure.self) {
        try await runPackageBatch(["a", "b"], batch: true) { _ in
            attempts += 1
            throw PackageRequestFailure(message: "Inventory changed")
        }
    }
    #expect(attempts == 1)
}

@Test @MainActor func batchDropsRejectedRootsBeforeOneReview() async throws {
    var approvals = [[String]]()
    let failures = try await runPackageBatch(["tap", "core", "tool"], batch: true) { group in
        if group.contains("tap") {
            throw PackageRequestFailure(message: "Affected packages: tap, tool\ntap: unavailable\ntool: conflict")
        }
        approvals.append(group)
    }
    #expect(approvals == [["core"]])
    #expect(failures == ["Skipped tap — tap: unavailable", "Skipped tool — tool: conflict"])
}

@Test func batchSummaryCountsOutcomesOnce() {
    let report = PackageBatchResult(upgrading: true, completed: ["a", "b", "c"], unchanged: ["c", "unconfirmed"],
                                    failures: ["Skipped d — download failed\nmore details"])
    #expect(report.summary == "2 upgraded, 1 already current, 1 skipped")
    #expect(report.details.contains("Upgraded a, b"))
    #expect(!report.details.contains("unconfirmed"))
    #expect(PackageBatchResult(upgrading: false, completed: [], unchanged: [], failures: ["Skipped a"]).summary == "0 installed, 1 skipped")
    #expect(PackageBatchResult(upgrading: true, completed: ["a"], unchanged: [], failures: []).summary == "1 upgraded")
}

@Test func cliUpgradeBatchValidatesNamesAndKeepsSourcesDistinct() throws {
    let batch = try #require(CLIUpgradeBatch(Data(#"{"bottles":["cf","node"],"tools":["gh"]}"#.utf8)))
    #expect(batch.bottles == ["cf", "node"])
    #expect(batch.tools == [.gh])
    for invalid in [#"{"bottles":["a\nb"],"tools":["gh"]}"#, #"{"bottles":["a","a"],"tools":[]}"#,
                    #"{"bottles":["a"],"tools":["jq"]}"#, #"{"bottles":[],"tools":["gh","gh"]}"#] {
        #expect(CLIUpgradeBatch(Data(invalid.utf8)) == nil)
    }
}
