import AppKit
import LocalAuthentication
import IrnBruUI
import IrnBruInstallation
import Testing
@testable import IrnBruHelper

@Suite(.serialized, AppKitTestLoop()) struct PackageReviewDetailsTests {
    @Test @MainActor func upgradeGroupsFormulaPoliciesAndKeepsPinsInspectable() throws {
        _ = NSApplication.shared
        let commit = String(repeating: "a", count: 40)
        let digest = String(repeating: "b", count: 64)
        let names = ["gogcli", "goplaces", "wacli", "gifgrep", "imsg", "sag", "widget"]
        let packages: [[String: Any]] = names.enumerated().map { index, name in
            let owner = index < 3 ? "openclaw" : "example"
            let url = "https://example.org/\(name).zip"
            let mode = index == 6 ? "with the selected Xcode in an offline sandbox" : "in a file-only sandbox"
            var notes = ["Run \(owner)/tap/\(name) from commit-\(commit) \(mode).",
                         "Download \(url). Review the staged files and public destinations before publication.",
                         "The formula may invoke verified archive executables in a separate offline sandbox."]
            if index == 6 { notes.append("The formula declares a service. Installation does not start it.") }
            return ["name": "formula.\(owner).tap.\(name)", "version": "0.50.1", "bottle_url": url,
                    "bottle_digest": digest, "bottle_tag": "commit-" + commit, "metadata_digest": digest,
                    "dependencies": [], "notices": notes, "keg_only": false, "download_bytes": 13_800_000]
        }
        let stores = packages.compactMap { $0["name"] as? String }
        let inventory = stores.map { ["name": $0, "version": "0.50.0", "path": "/opt/bru/opt/" + $0] }
        let plan = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: packages))
        let review = try plan.review(requested: stores.joined(separator: "\n"), upgrading: true, job: UUID(),
                                     inventory: JSONSerialization.data(withJSONObject: ["packages": inventory]))
        let view = PackageReviewDetails(review: try JSONDecoder().decode(BottleReview.self, from: JSONEncoder().encode(review)))
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let table = view.table
        #expect(table.numberOfRows == 7)
        #expect(table.tableColumns.map(\.title) == ["Package", "Version", "Download"])
        #expect((table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)?.stringValue == "gogcli")
        #expect((table.view(atColumn: 2, row: 0, makeIfNecessary: true) as? NSTextField)?.alignment == .right)
        #expect(table.visibleRect.contains(table.rect(ofRow: 6)))
        let labels = view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n")
        #expect(labels.contains("openclaw/tap @ aaaaaaaa   ·   gogcli, goplaces, wacli"))
        #expect(labels.contains("widget runs with the selected Xcode"))
        #expect(labels.components(separatedBy: "file-only sandbox").count == 2)
        #expect(review.preparationNotices?.count == 1)
        #expect(review.preparationNotices?.first?.contains("service") == true)
        let notes = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first
        #expect(notes?.string == "widget: The formula declares a service. Installation does not start it.")
        view.showVerification()
        let rows = (0..<table.numberOfRows).compactMap {
            (view.tableView(table, viewFor: table.tableColumns.first, row: $0) as? NSTextField)?.stringValue
        }
        #expect(rows.contains(stores[0] + " · Formula commit: " + commit))
        #expect(rows.contains(stores[0] + " · Download: https://example.org/gogcli.zip"))
        view.tabs.selectedSegment = 0
        _ = view.tabs.sendAction(view.tabs.action!, to: view.tabs.target)
        #expect(table.numberOfColumns == 3)
        #expect(table.headerView != nil)
    }

    @Test @MainActor func resolvedDownloadsAppearOnlyInVerification() throws {
        _ = NSApplication.shared
        let digest = String(repeating: "a", count: 64)
        let url = "https://ghcr.io/v2/homebrew/core/cargo-binstall/blobs/sha256:" + digest
        let tool = "https://example.org/compiler"
        let package: [String: Any] = [
            "name": "cargo-binstall", "version": "1.30.0", "bottle_url": url,
            "bottle_digest": digest, "bottle_tag": "arm64_tahoe", "metadata_digest": digest,
            "dependencies": [], "notices": [], "keg_only": false, "download_bytes": 5_000_000,
            "planned_inputs": [["url": url, "pin": digest]],
            "build_inputs": [["url": tool, "pin": String(repeating: "b", count: 64)]]
        ]
        let plan = try ResolvedBottlePlan(data: JSONSerialization.data(withJSONObject: [package]))
        let review = try plan.review(requested: "cargo-binstall", upgrading: true, job: UUID(),
                                     inventory: Data(#"{"packages":[]}"#.utf8))
        #expect(review.preparationNotices?.isEmpty == true)
        let view = PackageReviewDetails(review: try JSONDecoder().decode(BottleReview.self, from: JSONEncoder().encode(review)))
        let window = NSWindow(contentRect: view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        #expect(view.table.enclosingScrollView?.frame.minY == 0)
        #expect(!view.subviews.contains { $0 is PackageInformationView })
        #expect(!view.subviews.contains { ($0 as? NSTextField)?.stringValue == "Installation notes" })
        let label = try #require(view.table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTextField)
        let cell = try #require(label.cell)
        #expect(abs(cell.drawingRect(forBounds: label.bounds).midY - label.bounds.midY) < 1)
        view.tabs.selectedSegment = 2
        _ = view.tabs.sendAction(view.tabs.action!, to: view.tabs.target)
        let rows = (0..<view.table.numberOfRows).compactMap {
            (view.tableView(view.table, viewFor: nil, row: $0) as? NSTextField)?.stringValue
        }
        #expect(rows.contains("cargo-binstall · Download: " + url))
        #expect(rows.contains("cargo-binstall · Build dependency: " + tool))
        #expect(rows.contains("cargo-binstall · Bottle SHA-256: " + digest))
        #expect(rows.allSatisfy { !$0.contains("\n") })
    }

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

    @Test @MainActor func stagedTapReviewShowsDownloadsSourceAndFiles() throws {
        _ = NSApplication.shared
        let name = "formula.example.tools.widget"
        let download = "https://cdn.example.org/widget.tgz"
        let digest = String(repeating: "a", count: 64)
        let json: [String: Any] = [
            "current": false, "upgrading": false, "previous": [], "job": UUID().uuidString,
            "requested": name, "packages": [["name": name, "version": "1", "generation": digest, "bottleDigest": digest]],
            "preparationNotices": [
                "\(name): Download \(download). Review the staged files and public destinations before publication.",
                "postgresql@19: $ initdb-19 -D /var/postgresql@19\n\n# Run as the database owner."
            ],
            "removedDestinations": [], "destinations": ["/opt/bru/bin/widget"], "state": "state", "digest": digest,
            "formulaFiles": [name: ["bin/widget"]],
            "formulaReviews": [name: ["source": "def install\n  bin.install 'widget'\nend",
                                      "source_url": "https://github.com/example/homebrew-tools/blob/pin/widget.rb",
                                      "downloads": [["urls": ["https://example.org/widget", download], "sha256": digest]]]]
        ]
        let review = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
        let view = PackageReviewDetails(review: review)
        let notes = view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first
        #expect(notes?.string.contains(download) == true)
        #expect(notes?.string.contains(digest) == false)
        let content = try #require(notes?.attributedString())
        #expect(content.string.contains("Review the prepared files and where they’ll be installed on this Mac."))
        #expect(!content.string.contains("publication"))
        let command = (content.string as NSString).range(of: "$ initdb-19")
        let comment = (content.string as NSString).range(of: "# Run as the database owner.")
        #expect(content.string.contains("postgresql@19\n$ initdb-19 -D /var/postgresql@19\n\n# Run as the database owner."))
        if command.location != NSNotFound, comment.location != NSNotFound {
            let font = content.attribute(.font, at: command.location, effectiveRange: nil) as? NSFont
            #expect(font == .monospacedSystemFont(ofSize: 13, weight: .regular))
            let color = content.attribute(.foregroundColor, at: comment.location, effectiveRange: nil) as? NSColor
            #expect(color == .secondaryLabelColor)
        }
        for (tab, expected) in [(2, name + " · SHA-256: " + digest), (3, "  bin.install 'widget'"), (4, "bin/widget")] {
            view.tabs.selectedSegment = tab
            _ = view.tabs.sendAction(view.tabs.action!, to: view.tabs.target)
            let values = (0..<view.table.numberOfRows).compactMap { row in
                (view.tableView(view.table, viewFor: view.table.tableColumns.first, row: row) as? NSTextField)?.stringValue
            }
            #expect(values.contains(expected))
        }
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

    @Test @MainActor func packageModalAllowsMainQueueWork() async throws {
        _ = NSApplication.shared
        let window = ApprovalConfirmation(title: "Review packages?", details: "Scrolling responsiveness test", confirm: "Continue")
        let layout = try #require(window.contentView?.subviews.first as? NSStackView)
        let footer = try #require(layout.arrangedSubviews.last as? NSStackView)
        let button = try #require(footer.arrangedSubviews.compactMap { $0 as? NSButton }.last)
        let screen = NSScreen.main?.visibleFrame
        var servicedMainQueue = false
        let timeout = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated { NSApp.stopModal(withCode: .abort) }
        }
        defer { timeout.invalidate(); window.orderOut(nil) }
        let gate = ToolApprovals()
        var authenticated = false
        gate.machineAuthentication = { prompt, action in
            let prompt = try #require(prompt)
            #expect(prompt === window.touchID)
            #expect(action == "Continue")
            try prompt.begin(LAContext(), action: action)
            prompt.end()
            authenticated = true
        }
        let response = try await PackageReview.present(window, authentication: gate, willPresent: {
            RunLoop.main.add(timeout, forMode: .modalPanel)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                servicedMainQueue = true
                #expect(NSApp.modalWindow === window)
                #expect(!NSApp.isActive)
                #expect(window.alphaValue == 0 && window.ignoresMouseEvents)
                #expect(window.level == .floating)
                if let screen {
                    #expect(abs(window.frame.maxX - (screen.maxX - 16)) <= 1)
                    #expect(abs(window.frame.maxY - (screen.maxY - 4)) <= 1)
                }
                _ = button.sendAction(button.action, to: button.target)
            }
        })
        #expect(authenticated)
        #expect(servicedMainQueue)
        #expect(response == .alertFirstButtonReturn)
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
