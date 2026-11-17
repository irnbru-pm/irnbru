import AppKit
import AV5Installation
import Testing
@testable import AV5Helper

@Suite(.serialized) struct PackageReviewDetailsTests {
    @Test @MainActor func largePackageReviewUsesReusableRows() throws {
        _ = NSApplication.shared
        let paths = (0..<16_384).map { "/opt/bru/libexec/container-plugins/plugin-\($0)/bin/command" }
        let json: [String: Any] = [
            "current": false, "upgrading": false, "previous": [], "job": UUID().uuidString,
            "requested": "container", "packages": [["name": "container", "version": "1.7.1", "generation": String(repeating: "a", count: 64), "bottleDigest": String(repeating: "b", count: 64)]],
            "preparationNotices": ["container: Stop existing container services before installing or upgrading, then restart them afterward. If no container service is running, no action is needed. For a user-managed service, use container system stop. Install the kernel separately with container system kernel set --recommended before running containers."],
            "removedDestinations": ["/opt/bru/bin/old-container"], "destinations": paths, "state": "state", "digest": "approval-digest"
        ]
        let review = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
        let view = PackageReviewDetails(review: review)
        #expect(view.table.numberOfRows == 1)
        view.tabs.selectedSegment = 1
        _ = view.tabs.sendAction(view.tabs.action!, to: view.tabs.target)
        #expect(view.table.numberOfRows == 16_385)
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.contentView?.layoutSubtreeIfNeeded()
        let start = ContinuousClock.now
        for row in stride(from: 0, to: 16_384, by: 100) {
            view.table.scrollRowToVisible(row)
            view.table.layoutSubtreeIfNeeded()
            view.table.displayIfNeeded()
        }
        print("Large review: 164 scroll/layout steps in \(start.duration(to: .now))")
        #expect(view.table.rows(in: view.table.visibleRect).length < 20)
        let last = view.tableView(view.table, viewFor: view.table.tableColumns.first, row: 16_384) as? NSTextField
        #expect(last?.stringValue == "Remove link: /opt/bru/bin/old-container")
        view.tabs.selectedSegment = 2
        _ = view.tabs.sendAction(view.tabs.action!, to: view.tabs.target)
        #expect(view.table.numberOfRows == 4)
        if ProcessInfo.processInfo.environment["IRNBRU_REVIEW_PREVIEW"] == "1" {
            view.tabs.selectedSegment = 0
            _ = view.tabs.sendAction(view.tabs.action!, to: view.tabs.target)
            view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.05))
            }
            let alert = NSAlert()
            alert.icon = NSImage(systemSymbolName: "shippingbox.fill", accessibilityDescription: "Package installation")
            alert.messageText = "Install container?"
            alert.informativeText = "Homebrew core → /opt/bru\nProtected installation. No credential access is granted. Replaced versions are retained."
            alert.accessoryView = view
            alert.addButton(withTitle: "Install container")
            alert.addButton(withTitle: "Cancel")
            alert.layout()
            let content = alert.window.contentView!
            content.layoutSubtreeIfNeeded()
            let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
            content.cacheDisplay(in: content.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/tmp/irnbru-review-render.png"))
            alert.window.orderOut(nil)
        }
        window.orderOut(nil)
    }

    @Test @MainActor func disconnectedPackageReviewDoesNotAnnounceApproval() async throws {
        let review = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: [
            "current": false, "upgrading": false, "previous": [], "job": UUID().uuidString,
            "requested": "example", "packages": [], "removedDestinations": [],
            "destinations": [], "state": "state", "digest": "digest"
        ]))
        var notices = 0
        await #expect(throws: (any Error).self) {
            try await PackageReview.confirmBottle(review, willPresent: { notices += 1 }, isCurrent: { false })
        }
        #expect(notices == 0)
    }

    @Test @MainActor func disconnectedManagedUpgradeDoesNotAnnounceApproval() async throws {
        let state = InstallationState(installed: Catalog(digest: String(repeating: "a", count: 64), version: "1.0", size: 1),
                                      candidate: Catalog(digest: String(repeating: "b", count: 64), version: "2.0", size: 1))
        var notices = 0
        await #expect(throws: (any Error).self) {
            try await PackageReview.confirmManagedUpgrade(tool: "gh", state: state, willPresent: { notices += 1 }, isCurrent: { false })
        }
        #expect(notices == 0)
    }

    @Test @MainActor func packageModalAllowsMainQueueWork() async {
        _ = NSApplication.shared
        let alert = NSAlert()
        alert.messageText = "Scrolling responsiveness test"
        alert.addButton(withTitle: "Cancel")
        var servicedMainQueue = false
        let timeout = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.abortModal() }
        }
        defer { timeout.invalidate(); alert.window.orderOut(nil) }
        let response = await PackageReview.present(alert, willPresent: {
            RunLoop.main.add(timeout, forMode: .modalPanel)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                servicedMainQueue = true
                NSApp.stopModal(withCode: .cancel)
            }
        })
        #expect(servicedMainQueue)
        #expect(response == .cancel)
    }

    @Test @MainActor func packageReviewCancelsWhenAuthorityChanges() async throws {
        _ = NSApplication.shared
        let state = InstallationState(installed: Catalog(digest: String(repeating: "a", count: 64), version: "1", size: 1),
                                      candidate: Catalog(digest: String(repeating: "b", count: 64), version: "2", size: 1))
        var current = true
        var presented = false
        await #expect(throws: (any Error).self) {
            try await PackageReview.confirmManagedUpgrade(tool: "gh", state: state, willPresent: {
                presented = true
                DispatchQueue.main.async { current = false }
            }, isCurrent: { current })
        }
        #expect(presented)
        #expect(!current)
        #expect(NSApp.modalWindow == nil)
    }

}

@Test @MainActor func onlyExplicitPackageCancellationIsQuiet() throws {
    try PackageReview.checkResponse(.alertFirstButtonReturn, isCurrent: true)
    do {
        try PackageReview.checkResponse(.alertSecondButtonReturn, isCurrent: true)
        Issue.record("Cancel must stop the operation")
    } catch InstallError.canceled {} catch { Issue.record("Expected cancellation, got \(error)") }
    for (response, current) in [(NSApplication.ModalResponse.abort, true), (.alertFirstButtonReturn, false), (.alertSecondButtonReturn, false)] {
        do {
            try PackageReview.checkResponse(response, isCurrent: current)
            Issue.record("Invalid review must fail")
        } catch InstallError.canceled { Issue.record("Invalidation must not be hidden as cancellation") } catch {}
    }
}
