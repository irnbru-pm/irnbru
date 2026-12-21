import Foundation
import Testing
import IrnBruInstallation
@testable import IrnBruHelper

@Test @MainActor func failedPackageRequestRetriesOnlyFailedGroups() async throws {
    var attempts: [[String]] = [], completed: [String] = []
    let names = ["a", "b", "bad", "d"]
    let failures = try await runPackageBatch(names, isolateFailures: true) { group in
        attempts.append(group)
        if group.contains("bad") { throw PackageRequestFailure(message: "download failed") }
        completed += group
    }
    #expect(attempts == [names, ["a", "b"], ["bad", "d"], ["bad"], ["d"]])
    #expect(completed == ["a", "b", "d"])
    #expect(failures == ["Skipped bad — download failed"])
}

@Test @MainActor func canceledPackageBatchDoesNotRetry() async throws {
    var attempts = 0
    await #expect(throws: InstallError.self) {
        try await runPackageBatch(["a", "b"], isolateFailures: true) { _ in
            attempts += 1
            throw InstallError.canceled
        }
    }
    #expect(attempts == 1)
}

@Test @MainActor func migrationRetriesOnlySurvivingRootsTogether() async throws {
    let names = ["python@3.14", "formula.mxcl.made.cig", "formula.mxcl.made.git-cryobank", "formula.dotenvx.brew.dotenvx"]
    var attempts: [[String]] = []
    let failures = try await runPackageBatch(names, isolateFailures: true, migration: true) { group in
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
                files: [String]? = nil, id: UUID = job) throws -> BottleReview {
        var json: [String: Any] = [
            "current": false, "upgrading": false, "previous": [], "job": id.uuidString,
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
    let original = MigrationApproval(try review([name, "tree"]), links: links)
    let retry = MigrationApproval(try review([name], id: UUID()), links: links)
    #expect(original.coversRetry(retry))
    #expect(try !original.coversRetry(MigrationApproval(review([name], pin: "changed"), links: links)))
    #expect(try !original.coversRetry(MigrationApproval(review([name], state: "changed"), links: links)))
    #expect(try !original.coversRetry(MigrationApproval(review([name, "extra"]), links: links)))
    #expect(try !original.coversRetry(MigrationApproval(review([name]), links: ["git-cryobank": ["bin/other"]])))
    #expect(try original.coversPublication(review([name, "tree"], files: paths)))
    #expect(try !original.coversPublication(review([name, "tree"], files: paths + ["bin/other"])))
    #expect(try !original.coversPublication(review([name, "tree"], files: paths, id: UUID())))
    #expect(try !original.coversPublication(review([name], files: paths)))
}
