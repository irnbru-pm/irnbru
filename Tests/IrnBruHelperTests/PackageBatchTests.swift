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
