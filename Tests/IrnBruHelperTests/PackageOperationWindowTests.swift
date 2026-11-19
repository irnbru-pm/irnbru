import AppKit
import IrnBruInstallation
import Testing
@testable import IrnBruHelper

extension PackageReviewDetailsTests {
@Suite(.serialized) @MainActor struct PackageOperationWindowTests {
    private func review(names: [String] = ["node"]) throws -> BottleReview {
        try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: [
            "current": false, "upgrading": true, "previous": [], "job": UUID().uuidString,
            "requested": "node", "packages": names.map { ["name": $0, "version": "2", "generation": "", "bottleDigest": "digest"] },
            "removedDestinations": [], "destinations": [], "state": "state", "digest": "digest", "resolved": true
        ]))
    }
    @Test func cliShowsOnlyApproval() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        #expect(!operation.window.isVisible)
        operation.progress("Resolving node…")
        #expect(!operation.window.isVisible)
        let request = Task { try await operation.review(review(), willPresent: {}) }
        while operation.confirmButton.isHidden { await Task.yield() }
        #expect(operation.window.isVisible)
        operation.approve()
        try await request.value
        #expect(!operation.window.isVisible)
        operation.progress("Downloading node…")
        operation.fail("Download failed")
        #expect(!operation.window.isVisible)
        #expect(!PackageReview.reviewing)
    }
    @Test func batchShowsManagedAndBottleCandidatesInOneReview() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "2 packages", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        var notices = 0
        let request = Task {
            try await operation.review(review(names: ["libuv", "node"]), managed: [.gh], requestedCount: 2) { notices += 1 }
        }
        while operation.confirmButton.isHidden { await Task.yield() }
        #expect(operation.window.title == "Install 3 packages")
        #expect(operation.confirmButton.title == "Install 3 Packages")
        #expect(operation.status.stringValue.hasPrefix("2 requested, 1 dependency."))
        #expect(notices == 1)
        let details = PackageReviewDetails(review: try review(names: ["libuv", "node"]), managed: [.gh], batch: true)
        let rows = (0..<details.table.numberOfRows).compactMap {
            (details.tableView(details.table, viewFor: nil, row: $0) as? NSTextField)?.stringValue
        }
        #expect(rows.first?.contains("GitHub CLI") == true)
        #expect(details.tabs.label(forSegment: 0) == "Packages (3)")
        #expect(rows.last?.contains("Dependency") == true)
        operation.cancel()
        await #expect(throws: InstallError.self) { try await request.value }
    }
    @Test func cliPreflightFailureStaysHidden() throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        operation.fail("Cannot resolve node")
        #expect(!operation.window.isVisible)
        #expect(!PackageReview.reviewing)
    }
    @Test func immediatelyVisibleAndProgressFailureShareWindow() throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: {})
        defer { operation.complete() }
        #expect(operation.window.isVisible)
        #expect(throws: (any Error).self) { try PackageOperationWindow(name: "other", action: "Install", cancel: {}) }
        #expect(operation.confirmButton.isHidden)
        #expect(!operation.spinner.isHidden)
        operation.progress("Downloading node…")
        #expect(operation.status.stringValue == "Downloading node…")
        operation.fail("node is running")
        #expect(operation.status.stringValue == "node is running")
        #expect(operation.spinner.isHidden)
        #expect(operation.cancelButton.title == "Close")
        #expect(operation.window.attachedSheet == nil)
        operation.progress("Stale progress")
        #expect(operation.status.stringValue == "node is running")
    }
    @Test func cancelStopsReviewWithoutApproval() async throws {
        _ = NSApplication.shared
        var canceled = false
        let operation = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: { canceled = true })
        defer { operation.complete() }
        let request = Task { try await operation.review(review(), willPresent: {}) }
        while operation.confirmButton.isHidden { await Task.yield() }
        operation.cancel()
        await #expect(throws: (any Error).self) { try await request.value }
        #expect(canceled)
        #expect(!operation.window.isVisible)
    }
    @Test func approvalAndInvalidationHaveDistinctOutcomes() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: {})
        defer { operation.complete() }
        let request = Task { try await operation.review(review(), willPresent: {}) }
        while operation.confirmButton.isHidden { await Task.yield() }
        operation.fail("Approval settings changed")
        await #expect(throws: (any Error).self) { try await request.value }
        operation.approve()
        #expect(operation.status.stringValue == "Approval settings changed")
        #expect(operation.window.isVisible)
    }
    @Test func approvalContinuesInSameWindow() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: {})
        defer { operation.complete() }
        let request = Task { try await operation.review(review(), willPresent: {}) }
        while operation.confirmButton.isHidden { await Task.yield() }
        operation.approve()
        try await request.value
        operation.progress("Publishing packages…")
        #expect(operation.status.stringValue == "Publishing packages…")
        #expect(operation.window.isVisible)
        #expect(!operation.cancelButton.isEnabled)
    }
}

}
