import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import IrnBruUI
import IrnBruInstallation
import Testing
@testable import IrnBruHelper
@testable import IrnBruAuthorization

final class TestSensor: LAContext, @unchecked Sendable {
    var reply: (@Sendable (Bool, Error?) -> Void)?
    override func canEvaluatePolicy(_ policy: LAPolicy, error: NSErrorPointer) -> Bool {
        policy == .deviceOwnerAuthenticationWithBiometrics
    }
    override func evaluatePolicy(_ policy: LAPolicy, localizedReason: String,
                                 reply: @escaping @Sendable (Bool, Error?) -> Void) {
        self.reply = reply
    }
}

extension PackageReviewDetailsTests {
@Suite(.serialized) @MainActor struct PackageOperationWindowTests {
    private func review(names: [String] = ["node"], requested: String = "node", upgrading: Bool = true, previous: [[String: String]] = []) throws -> BottleReview {
        try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: [
            "current": false, "upgrading": upgrading, "previous": previous, "job": UUID().uuidString,
            "requested": requested, "packages": names.map { ["name": $0, "version": "2", "generation": "", "bottleDigest": "digest"] },
            "removedDestinations": [], "destinations": [], "state": "state", "digest": "digest", "resolved": true
        ]))
    }
    @Test func queuedTapReviewsAdvanceAfterCancelAndSkipDisconnectedCallers() async throws {
        _ = NSApplication.shared
        let first = try PackageOperationWindow(name: "one/tools/widget", action: "Install", cancel: {})
        defer { first.complete() }
        var opened: [String] = []
        var started = 0
        let stale = Task {
            started += 1
            return try await PackageReview.enqueueTap {
                opened.append("disconnected")
                throw InstallError.canceled
            }
        }
        while started < 1 { await Task.yield() }
        let second = Task {
            started += 1
            return try await PackageReview.enqueueTap {
                opened.append("second")
                return try PackageOperationWindow(name: "two/tools/widget", action: "Install", cancel: {})
            }
        }
        while started < 2 { await Task.yield() }
        #expect(opened.isEmpty)
        first.cancel()
        await #expect(throws: InstallError.self) { try await stale.value }
        let operation = try await second.value
        defer { operation.complete() }
        #expect(opened == ["disconnected", "second"])
        let name = "formula.two.tools.widget"
        let manifest = try review(names: [name, "dependency"], requested: name, upgrading: false)
        try await operation.review(manifest, willPresent: {
            #expect(operation.window.title == "Install two/tools/widget")
            #expect(operation.status.stringValue.contains("Publisher unverified for two/tools/widget"))
            #expect(operation.status.stringValue.contains("checksum"))
            #expect(operation.window.isVisible)
            #expect(!operation.confirmButton.isHidden && operation.confirmButton.isEnabled)
            operation.approve()
        })
    }

    @Test func initialReviewHighlightsLargeKnownDownloadsAndLabelsPartialTotals() throws {
        let encoded = try JSONEncoder().encode(review(names: ["large", "small", "unknown"]))
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var packages = try #require(json["packages"] as? [[String: Any]])
        packages[0]["downloadBytes"] = 1_670_815_736
        packages[1]["downloadBytes"] = 1024
        json["packages"] = packages
        let manifest = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
        let view = PackageReviewDetails(review: manifest, installing: true)
        let summary = try #require(view.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("Primary downloads") })
        #expect(summary.textColor == .systemRed)
        #expect(summary.stringValue.contains("1 unknown size"))
        let large = try #require(view.tableView(view.table, viewFor: nil, row: 0) as? NSTextField)
        #expect(large.stringValue.contains("Large"))
        #expect(large.textColor == .systemRed)
        let small = try #require(view.tableView(view.table, viewFor: nil, row: 1) as? NSTextField)
        #expect(small.textColor == .labelColor)
    }
    @Test func upgradesExcludeRetainedDependenciesButCountSameVersionDownloads() throws {
        let names = ["existing", "rebuilt", "node"]
        let previous = names.map { ["name": $0, "version": "2", "generation": "old", "bottleDigest": "digest"] }
        let data = try JSONEncoder().encode(review(names: names, previous: previous))
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var packages = try #require(json["packages"] as? [[String: Any]])
        packages[0]["retained"] = true
        packages[1]["retained"] = false
        packages[2]["downloadBytes"] = 1024
        json["packages"] = packages
        let review = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
        let view = PackageReviewDetails(review: review)
        #expect(view.packageCount == 2)
        #expect(view.installedNames == ["existing"])
        #expect(view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.contains {
            $0.contains("1 unknown size · 1 already installed")
        })
        view.showVerification()
        #expect((0..<view.table.numberOfRows).contains {
            (view.tableView(view.table, viewFor: nil, row: $0) as? NSTextField)?.stringValue == "existing · Generation: already installed"
        })
    }

    @Test func tapPublisherDisclosureCoversChangedDependenciesOnly() throws {
        let names = ["node", "formula.owner.tap.kept", "formula.owner.tap.rebuilt", "formula.other.tools.source"]
        let previous = names.map { ["name": $0, "version": "2", "generation": "old", "bottleDigest": "digest"] }
        let encoded = try JSONEncoder().encode(review(names: names, previous: previous))
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var packages = try #require(json["packages"] as? [[String: Any]])
        packages[1]["retained"] = true
        packages[2]["retained"] = false
        packages[3]["bottleDigest"] = String(repeating: "a", count: 40)
        json["packages"] = packages
        var manifest = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
        let publishers = try #require(TapPublisherReview(manifest))
        #expect(publishers.items.count == 2)
        #expect(publishers.summary.contains("checksums or Git commits"))
        #expect(publishers.items[names[2]]?.evidence == "checksum")
        #expect(publishers.items[names[3]]?.evidence == "Git commit")
        let view = PackageReviewDetails(review: manifest)
        view.showVerification()
        let rows = (0..<view.table.numberOfRows).compactMap {
            (view.tableView(view.table, viewFor: nil, row: $0) as? NSTextField)?.stringValue
        }
        #expect(publishers.messages.allSatisfy { rows.contains($0) })
        let commit = String(repeating: "b", count: 40)
        json["resolved"] = false
        json["formulaReviews"] = [names[2]: ["source": "source", "source_url": "url", "downloads": [], "git_revision": commit]]
        manifest = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(TapPublisherReview(manifest)?.items[names[2]]?.evidence == "Git commit")
        manifest.removing = true
        #expect(TapPublisherReview(manifest) == nil)
        manifest.removing = false
        manifest.cleaning = true
        #expect(TapPublisherReview(manifest) == nil)
        #expect(try TapPublisherReview(review()) == nil)
    }

    @Test func hookSelectionShowsSourceAndStartsOff() throws {
        let name = "formula.example.tap.widget"
        let source = "def post_install\n  (prefix/\"marker\").write(\"selected\")\nend"
        var manifest = try review(names: [name])
        manifest.postInstallHooks = [name: source]
        let view = PackageReviewDetails(review: manifest)
        let options = try #require(view.subviews.compactMap { $0 as? NSBox }.first)
        let stacks = try #require(options.contentView).subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSStackView }
        let stack = try #require(stacks.first)
        let button = try #require(stack.arrangedSubviews.compactMap { $0 as? NSButton }.first)
        let labels = stack.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains(source))
        #expect(view.compactSummary == nil)
        #expect(view.selectedHooks.isEmpty)
        button.performClick(nil)
        #expect(view.selectedHooks == [name])
        #expect(PackageReviewDetails(review: manifest).selectedHooks.isEmpty)
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_DOWNLOAD_REVIEW_FIXTURE"] != nil))
    func showsDownloadExceptionForPinnedArtifact() async throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_DOWNLOAD_REVIEW_FIXTURE"]))
        let manifest = try JSONDecoder().decode(BottleReview.self, from: Data(contentsOf: dir.appendingPathComponent("verified-review.json")))
        let artifact = try #require(manifest.downloadSize)
        let operation = try PackageOperationWindow(name: manifest.requested, action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        try await operation.review(manifest) {
            #expect(operation.window.isVisible)
            #expect(operation.window.title == "Approve larger download")
            #expect(operation.confirmButton.title == "Allow Download")
            let details = PackageReviewDetails(review: manifest)
            let notes = details.subviews.compactMap { (($0 as? NSScrollView)?.documentView as? NSTextView)?.string }.joined()
            #expect(notes.contains(artifact.sha256))
            #expect(notes.contains(String(artifact.limit)))
            if let row = manifest.packages.firstIndex(where: { $0.name == artifact.package }) {
                let label = details.tableView(details.table, viewFor: nil, row: row) as? NSTextField
                #expect(label?.textColor == .systemRed)
            } else { Issue.record("Missing reviewed artifact") }
            Task { @MainActor in operation.approve() }
        }
    }
    @Test(arguments: [false, true])
    func managedPackageVerificationExpandsAndCollapses(upgrade: Bool) throws {
        _ = NSApplication.shared
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 414, height: 32), compact: true)
        information.show(description: "GitHub command-line tool", homepage: "https://cli.github.com")
        let target = try ProcessExecution.capture(getpid())
        let name = String(repeating: "Long requester ", count: 24) + "Terminal"
        let launcher = VerifiedLauncher(execution: target, identifier: "test.fixture", requirement: "fixture",
                                        runtime: .hardened, name: name)
        let evidence = ExecutionEvidence(kind: .scriptRunner, target: target, targetCodeHash: Data(),
            ancestors: [], launchers: [launcher], arguments: [], workingDirectory: "/")
        let window = ApprovalConfirmation(package: "GitHub CLI", version: "2.103", previous: upgrade ? "2.102" : nil, size: 54_000_000,
            verification: "IrnBru catalog · No credential access granted.", digest: String(repeating: "a", count: 64),
            information: information, upgrade: upgrade, requester: upgrade ? evidence : nil)
        defer { window.close() }
        let stack = try #require(window.contentView?.subviews.first as? NSStackView)
        let footer = try #require(stack.arrangedSubviews.last as? NSStackView)
        #expect((footer.arrangedSubviews.first as? NSButton)?.title == "Cancel")
        let viewport = try #require(stack.arrangedSubviews.first as? NSScrollView)
        let body = try #require(viewport.documentView?.subviews.first as? NSStackView)
        let card = try #require(body.arrangedSubviews[1] as? NSBox)
        let header = try #require(card.contentView?.subviews.first as? NSStackView)
        let more = try #require(footer.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
        #expect(more.itemTitles.contains("Copy SHA-256"))
        let text = try #require(header.arrangedSubviews.last as? NSStackView)
        let disclosure = try #require(text.arrangedSubviews.last as? NSButton)
        #expect(disclosure.title == "Details")
        let identity = body.arrangedSubviews[0]
        #expect(!identity.isHiddenOrHasHiddenAncestor)
        #expect(information.isHiddenOrHasHiddenAncestor)
        if upgrade {
            let row = try #require(identity as? NSStackView)
            let labels = try #require(row.arrangedSubviews.last as? NSStackView)
            #expect((labels.arrangedSubviews.first as? NSTextField)?.toolTip == name)
            #expect((labels.arrangedSubviews.last as? NSTextField)?.stringValue == "Verified launcher")
        } else {
            #expect((identity as? NSTextField)?.stringValue == "Unverified requester")
        }
        let frame = window.frame
        disclosure.performClick(nil)
        #expect(window.frame.height > frame.height)
        #expect(window.frame.maxY == frame.maxY)
        #expect(!information.isHiddenOrHasHiddenAncestor)
        #expect(window.screen?.visibleFrame.contains(window.frame) == true)
        #expect(window.approveButton.visibleRect.contains(window.approveButton.bounds))
        disclosure.performClick(nil)
        #expect(window.frame == frame)
    }

    @Test func oversizedVerificationKeepsActionsVisible() throws {
        _ = NSApplication.shared
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 414, height: 32), compact: true)
        let window = ApprovalConfirmation(package: "Example", version: "1.0", size: 256,
            verification: String(repeating: "Signed artifact\n", count: 200), digest: String(repeating: "b", count: 64),
            information: information, upgrade: false)
        defer { window.close() }
        let content = try #require(window.contentView)
        let stack = try #require(content.subviews.first as? NSStackView)
        let viewport = try #require(stack.arrangedSubviews.first as? NSScrollView)
        let document = try #require(viewport.documentView)
        func disclosure(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == "Details" { return button }
            return view.subviews.lazy.compactMap { disclosure(in: $0) }.first
        }
        let button = try #require(disclosure(in: document))
        button.performClick(nil)
        content.layoutSubtreeIfNeeded()
        let footer = try #require(stack.arrangedSubviews.last)
        let frame = footer.convert(footer.bounds, to: content)
        #expect(content.bounds.contains(frame))
        #expect(window.screen?.visibleFrame.contains(window.frame) == true)
        #expect(document.bounds.height > viewport.contentSize.height)
        document.scrollToVisible(NSRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
        #expect(viewport.documentVisibleRect.maxY >= document.bounds.maxY - 1)
        #expect(footer.convert(footer.bounds, to: content) == frame)
    }

    @Test func routineUpgradeDisclosesVerificationOnDemand() async throws {
        _ = NSApplication.shared
        let name = "cargo-binstall"
        let operation = try PackageOperationWindow(name: name, action: "Upgrade", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        var data = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(review())) as? [String: Any])
        data["requested"] = name
        data["previous"] = [["name": name, "version": "1.29.0", "generation": "previous", "bottleDigest": "old"]]
        data["packages"] = [["name": name, "version": "1.30.0", "generation": "", "bottleDigest": String(repeating: "a", count: 64), "downloadBytes": 5_000_000]]
        let manifest = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: data))
        try await operation.review(manifest) {
            defer { operation.approve() }
            let frame = operation.window.frame
            #expect(frame.height < 210) // Separate requester row, inset card and fixed footer.
            #expect(!operation.disclosure.isHiddenOrHasHiddenAncestor)
            #expect(operation.status.stringValue.contains("1.29.0 → 1.30.0"))
            #expect(operation.status.stringValue.contains("download"))
            operation.disclosure.performClick(nil)
            #expect(operation.window.frame.height > frame.height)
            #expect(operation.window.frame.maxY == frame.maxY)
            operation.disclosure.performClick(nil)
            #expect(operation.window.frame == frame)
        }
    }

    @Test func packageRemovalReviewShowsSelectedDurationAndAllowsOnce() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "fixture", action: "Uninstall", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        var summary = ApprovalSummary(id: UUID(), title: "Uninstall", credential: "fixture", launcher: "Test",
            classification: "Uninstall", details: "", remembersApproval: true, canDenyTwoMinutes: false)
        summary.approvalDuration = .ten
        try await operation.review(nil, windowSummary: summary) {
            let buttons = operation.confirmButton.superview?.subviews.compactMap { $0 as? NSButton } ?? []
            #expect(buttons.contains { $0.title == "Allow for 10 Minutes" && !$0.isHidden })
            #expect(operation.status.stringValue.contains("10-minute timer"))
            #expect(operation.confirmButton.title == "Allow Once")
            operation.confirmButton.performClick(nil)
        }
        #expect(!operation.rememberApproval)
    }

    @Test func cleanupReviewRequiresAnExplicitOneTimeDecision() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "Inactive Versions", action: "Clean Up", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        var manifest = try review(names: ["example"], requested: "example", upgrading: false)
        manifest.cleaning = true
        try await operation.review(manifest) {
            #expect(operation.confirmButton.title == "Clean Up")
            #expect(!operation.confirmButton.isHiddenOrHasHiddenAncestor)
            #expect(!operation.rememberApproval)
            #expect(operation.status.stringValue.contains("Delete"))
            operation.confirmButton.performClick(nil)
        }
        #expect(!operation.canceled)
    }

    @Test func disabledTouchIDKeepsApprovalButtonsWithoutStartingAScan() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "uv", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        let gate = ToolApprovals()
        gate.machineTouchID = { false }
        gate.makeTouchIDContext = {
            Issue.record("Disabled Touch ID must not create an authentication context")
            return TestSensor()
        }
        gate.machineAuthentication = { _, _ in }
        let manifest = try review(names: ["uv"], requested: "uv", upgrading: false)
        try await operation.review(manifest, authentication: gate) {
            let footer = operation.cancelButton.superview
            #expect(footer?.subviews.contains { $0 is LAAuthenticationView } == false)
            #expect(!operation.cancelButton.isHiddenOrHasHiddenAncestor)
            #expect(!operation.confirmButton.isHiddenOrHasHiddenAncestor)
            operation.confirmButton.performClick(nil)
        }
        #expect(!operation.canceled)
    }

    @Test func fingerprintApprovesCompactInstallWithoutClickingInstall() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "hyperfine", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        let sensor = TestSensor()
        let gate = ToolApprovals()
        gate.makeTouchIDContext = { sensor }
        gate.machineTouchID = { true }
        gate.machineAuthentication = { _, _ in Issue.record("Unexpected second authentication") }
        let manifest = try review(names: ["hyperfine"], requested: "hyperfine", upgrading: false)
        let request = Task { try await operation.review(manifest, authentication: gate, willPresent: {}) }
        for _ in 0..<50 where sensor.reply == nil { try await Task.sleep(for: .milliseconds(10)) }
        guard sensor.reply != nil else {
            operation.cancel()
            _ = await request.result
            Issue.record("The fingerprint view never started listening")
            return
        }
        let footer = try #require(operation.cancelButton.superview as? NSStackView)
        #expect(footer.arrangedSubviews.first === operation.cancelButton)
        let status = operation.status.convert(operation.status.bounds, to: nil)
        let disclosure = operation.disclosure.convert(operation.disclosure.bounds, to: nil)
        #expect(disclosure.maxY <= status.minY)
        #expect(!operation.disclosure.isHiddenOrHasHiddenAncestor)
        #expect(abs(disclosure.minX - status.minX) <= 2) // NSTextField includes a two-point inset.
        let icon = try #require(footer.arrangedSubviews.compactMap { $0 as? LAAuthenticationView }.first)
        #expect(icon.context === sensor)
        #expect(icon.window === operation.window)
        #expect(!icon.isHiddenOrHasHiddenAncestor && icon.frame.width > 0)
        #expect(footer.bounds.contains(icon.frame))
        #expect(!operation.cancelButton.isHidden)
        #expect(operation.confirmButton.isHidden)
        let labels = footer.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains("Authorize with Touch ID"))
        let reply = try #require(sensor.reply)
        reply(true, nil)
        for _ in 0..<50 where operation.window.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        if operation.window.isVisible { operation.cancel() }
        try await request.value
        #expect(!operation.canceled)
        #expect(icon.window == nil)
    }

    @Test func failedFingerprintRestoresApprovalControls() async throws {
        _ = NSApplication.shared
        let panel = ApprovalConfirmation(title: "Install hyperfine?", details: "2.0.0", confirm: "Install")
        panel.orderFrontRegardless()
        defer { panel.close() }
        let sensor = TestSensor()
        let previous = panel.defaultButtonCell
        panel.touchID.listen({ sensor }, beside: panel.approveButton, action: "Install", required: true)
        #expect(panel.approveButton.isHidden)
        let reply = try #require(sensor.reply)
        reply(false, nil)
        for _ in 0..<20 where panel.approveButton.isHidden { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!panel.approveButton.isHidden)
        #expect(panel.defaultButtonCell === previous)
        #expect(!panel.touchID.consumeConfirmation(for: "Install"))
    }

    @Test func canceledScanCannotApproveAReplacementRequest() async throws {
        _ = NSApplication.shared
        let panel = ApprovalConfirmation(title: "Install hyperfine?", details: "2.0.0", confirm: "Install")
        panel.orderFrontRegardless()
        defer { panel.close() }
        let prompt = try #require(panel.touchID)
        let first = TestSensor(), next = TestSensor()
        prompt.listen({ first }, beside: panel.approveButton, action: "Install", required: true)
        let stale = try #require(first.reply)
        prompt.cancelAuthentication()
        prompt.listen({ next }, beside: panel.approveButton, action: "Install", required: true)
        #expect(next.reply != nil)
        stale(true, nil)
        await Task.yield()
        #expect(!prompt.consumeConfirmation(for: "Install"))
    }

    @Test func cliShowsOnlyCompactFloatingApproval() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        #expect(!operation.window.isVisible)
        operation.progress("Resolving node…")
        #expect(!operation.window.isVisible)
        let screen = try #require(NSScreen.main?.visibleFrame)
        let gate = ToolApprovals()
        var authenticated = false
        gate.machineAuthentication = { prompt, action in
            let prompt = try #require(prompt)
            #expect(operation.window.isVisible)
            try prompt.begin(LAContext(), action: action)
            prompt.end()
            authenticated = true
        }
        try await operation.review(review(), authentication: gate) {
            let window = operation.window
            #expect(window.isVisible)
            #expect(window.level == .floating)
            #expect(!window.hidesOnDeactivate)
            #expect(window.standardWindowButton(.closeButton)?.isHidden != false)
            #expect(window.standardWindowButton(.miniaturizeButton)?.isHidden != false)
            #expect(window.standardWindowButton(.zoomButton)?.isHidden != false)
            #expect(abs(window.frame.maxX - (screen.maxX - 16)) <= 1)
            #expect(abs(window.frame.maxY - (screen.maxY - 4)) <= 1)
            #expect(window.frame.width <= 520)
            #expect(window.frame.height < 480)
            if let content = window.contentView {
                content.layoutSubtreeIfNeeded()
                let buttonFrame = operation.confirmButton.convert(operation.confirmButton.bounds, to: content)
                #expect(content.bounds.contains(buttonFrame))
            }
            operation.approve()
        }
        #expect(!operation.window.isVisible)
        #expect(authenticated)
        operation.progress("Downloading node…")
        operation.fail("Download failed")
        #expect(!operation.window.isVisible)
        #expect(!PackageReview.reviewing)
    }
    enum Requester { case unknown, application, launcher }

    @Test(arguments: [Requester.unknown, .application, .launcher])
    func requesterVisibleBeforeDetails(_ requester: Requester) async throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let name = String(repeating: "Long launcher name ", count: 10) + "Terminal"
        let launcher = VerifiedLauncher(execution: target, identifier: "test.fixture", requirement: "fixture",
                                        runtime: .hardened, name: name)
        var evidence = ExecutionEvidence(kind: .scriptRunner, target: target, targetCodeHash: Data(),
            ancestors: [], launchers: requester == .launcher ? [launcher] : [], arguments: [], workingDirectory: "/")
        if requester == .application { evidence.launcherBehindIntermediary = launcher }
        let expected = requester == .unknown ? "Unverified requester" : name
        for count in [1, 120] {
            let names = ["node"] + (1..<count).map { "dependency-\($0)" }
            let operation = try PackageOperationWindow(name: "node", action: "Install", approvalOnly: true,
                                                       requester: evidence, cancel: {})
            defer { operation.complete() }
            let manifest = try review(names: names, upgrading: false)
            try await operation.review(manifest) {
                let window = operation.window
                @MainActor func visibleLabels(_ view: NSView) -> [String] {
                    guard !view.isHiddenOrHasHiddenAncestor else { return [] }
                    if let field = view as? NSTextField { return [field.stringValue] }
                    return view.subviews.flatMap { visibleLabels($0) }
                }
                let labels = visibleLabels(window.contentView!)
                #expect(labels.contains("Verified launcher") == (requester == .launcher))
                #expect(labels.contains("Verified application · Launcher unverified") == (requester == .application))
                #expect(labels.contains(expected))
                #expect(!operation.rememberApproval)
                if count == 1 {
                    #expect(!operation.disclosure.isHidden)
                    #expect(operation.disclosure.state == .off)
                    operation.disclosure.performClick(nil)
                    #expect(operation.disclosure.state == .on)
                    #expect(visibleLabels(window.contentView!).contains(expected))
                }
                window.contentView?.layoutSubtreeIfNeeded()
                #expect(window.screen?.visibleFrame.contains(window.frame) == true)
                for button in [operation.cancelButton, operation.confirmButton] {
                    #expect(!button.isHiddenOrHasHiddenAncestor)
                    #expect(button.visibleRect.contains(button.bounds))
                }
                operation.approve()
            }
        }
    }
    @Test func batchShowsManagedAndBottleCandidatesInOneReview() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "2 packages", action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        let manifest = try review(names: ["libuv", "ca-certificates", "node"], previous: [
            ["name": "ca-certificates", "version": "2", "generation": "old", "bottleDigest": ""],
            ["name": "libuv", "version": "1", "generation": "old", "bottleDigest": ""]
        ])
        var notices = 0
        let request = Task {
            try await operation.review(manifest, managed: [.gh], requested: ["node", "gh", "ca-certificates", "jq"]) { notices += 1 }
        }
        while operation.confirmButton.isHidden { await Task.yield() }
        #expect(operation.disclosure.isHidden)
        #expect(operation.window.title == "Install 3 packages")
        #expect(operation.confirmButton.title == "Install")
        #expect(operation.status.stringValue.hasPrefix("2 requested, 1 dependency, 2 already installed."))
        #expect(notices == 1)
        let details = PackageReviewDetails(review: manifest, managed: [.gh], installing: true)
        let rows = (0..<details.table.numberOfRows).compactMap {
            (details.tableView(details.table, viewFor: nil, row: $0) as? NSTextField)?.stringValue
        }
        #expect(rows.first?.contains("GitHub CLI") == true)
        #expect(details.tabs.label(forSegment: 0) == "Packages")
        #expect(rows.last?.contains("libuv\t1 → 2\tUnknown\tDependency") == true)
        #expect(!rows.contains { $0.contains("ca-certificates") })
        operation.cancel()
        await #expect(throws: InstallError.self) { try await request.value }
    }
    @Test func finalInstallReviewExplainsSkippedPackages() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Install", cancel: {})
        defer { operation.complete() }
        let plan = try review(names: ["node", "tree"], requested: "node\ntree", upgrading: false)
        var prepared = try review(upgrading: false)
        prepared.resolved = nil
        prepared.skippedPackages = ["tree": "Download failed"]
        let reason = prepared.confirmationReason(after: plan, additionalDownload: false, proposedCommands: [:])
        try await operation.review(prepared, finalReview: reason) {
            #expect(operation.window.title == "Confirm Installation")
            #expect(operation.status.stringValue.contains("One package was skipped."))
            #expect(operation.confirmButton.title == "Install")
            operation.approve()
        }
    }

    @Test func oversizedUpgradeScrollsRunningPackagesAboveTheButtons() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: {})
        defer { operation.complete() }
        let screen = try #require(NSScreen.main?.visibleFrame)
        var manifest = try review()
        manifest.running = (0..<Int(screen.height)).map { "process-\($0)" }
        try await operation.review(manifest, finalReview: "Review the final install paths.") {
            defer { operation.approve() }
            guard let content = operation.window.contentView,
                  let scroll = operation.status.enclosingScrollView,
                  let document = scroll.documentView else {
                Issue.record("Missing package review viewport")
                return
            }
            content.layoutSubtreeIfNeeded()
            #expect(screen.contains(operation.window.frame))
            #expect(document.bounds.height > scroll.contentSize.height)
            #expect(content.bounds.contains(operation.confirmButton.convert(operation.confirmButton.bounds, to: content)))
            #expect(operation.confirmButton.enclosingScrollView == nil)
        }
    }
    @Test func runningUpgradeNamesPackagesAndRequiresConfirmation() async throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: {})
        defer { operation.complete() }
        var manifest = try review()
        manifest.running = ["node"]
        try await operation.review(manifest, finalReview: "Review the final install paths.") {
            #expect(operation.disclosure.isHidden)
            #expect(operation.confirmButton.title == "Upgrade Anyway")
            #expect(operation.status.stringValue.contains("Currently running: node"))
            Task { @MainActor in operation.approve() }
        }
    }
    @Test func rustSourceReviewNamesTheComponentAndShowsVersionOnce() async throws {
        _ = NSApplication.shared
        let name = "rustup.1.100"
        let package = ["name": name, "version": "1.100.1", "generation": "new", "bottleDigest": "digest"]
        let manifest = try JSONDecoder().decode(BottleReview.self, from: JSONSerialization.data(withJSONObject: [
            "current": false, "upgrading": false, "previous": [package], "job": UUID().uuidString,
            "requested": name, "packages": [package], "rustChanges": ["added": ["rust-src"], "removed": []],
            "removedDestinations": [], "destinations": [], "state": "state", "digest": "digest"
        ]))
        let details = PackageReviewDetails(review: manifest, installing: true)
        let row = try #require(details.tableView(details.table, viewFor: nil, row: 0) as? NSTextField)
        #expect(row.stringValue == "Rust (1.100)\t1.100.1")

        let operation = try PackageOperationWindow(name: name, action: "Install", approvalOnly: true, cancel: {})
        defer { operation.complete() }
        try await operation.review(manifest) {
            #expect(operation.window.title == "Add Rust standard library source to Rust 1.100.1")
            #expect(operation.confirmButton.title == "Add rust-src")
            #expect(operation.status.stringValue.contains("all users of this Mac"))
            operation.approve()
        }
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
        let retry = try PackageOperationWindow(name: "node", action: "Upgrade", cancel: {})
        defer { retry.complete() }
        operation.window.close()
        #expect(PackageReview.reviewing)
        operation.progress("Stale progress")
        #expect(operation.status.stringValue == "node is running")
    }
    @Test(arguments: [false, true]) func dismissingInstallReviewCancelsRequest(redCloseButton: Bool) async throws {
        _ = NSApplication.shared
        var cancellations = 0
        let operation = try PackageOperationWindow(name: "2 packages", action: "Install", approvalOnly: true,
                                                   cancel: { cancellations += 1 })
        await #expect(throws: InstallError.self) {
            try await operation.review(review()) {
                if redCloseButton { operation.window.performClose(nil) }
                else { operation.cancelButton.performClick(nil) }
            }
        }
        #expect(cancellations == 1)
        #expect(!PackageReview.reviewing)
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
    @Test func batchResultsReplaceRetryTitleAndKeepAllDetails() throws {
        _ = NSApplication.shared
        let operation = try PackageOperationWindow(name: "81 packages", action: "Upgrade", cancel: {})
        defer { operation.complete() }
        operation.retryPackages(["last"], upgrading: true)
        let failures = (1...80).map { "Skipped package-\($0) — download failed" }
        let report = PackageBatchResult(upgrading: true, completed: ["last"], unchanged: [], failures: failures)
        operation.showResult(report)
        #expect(operation.window.title == "1 upgraded, 80 skipped")
        #expect(operation.status.stringValue == report.details)
        #expect(operation.cancelButton.isEnabled && operation.cancelButton.title == "Close")
        let scroll = try #require(operation.status.enclosingScrollView)
        #expect(try #require(scroll.documentView).frame.height > scroll.contentView.bounds.height)
        #expect(operation.window.frame.height <= (operation.window.screen?.visibleFrame.height ?? 0))
    }
    @Test func batchUpgradeContinuesInSameWindow() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main?.visibleFrame)
        let operation = try PackageOperationWindow(name: "2 packages", action: "Upgrade", cancel: {})
        defer { if operation.window.isVisible { operation.complete() } }
        #expect(operation.window.isVisible)
        #expect(operation.window.level == .floating)
        #expect(!operation.window.hidesOnDeactivate)
        #expect(abs(operation.window.frame.maxX - (screen.maxX - 16)) <= 1)
        #expect(abs(operation.window.frame.maxY - (screen.maxY - 4)) <= 1)
        operation.progress("Resolving packages and checking installation requirements…")
        let resolvingFrame = operation.window.frame
        #expect(resolvingFrame.height < 200)
        #expect(operation.status.stringValue.hasPrefix("Resolving packages"))
        #expect(!operation.spinner.isHidden)
        #expect(operation.cancelButton.isEnabled)
        let content = try #require(operation.window.contentView)
        content.layoutSubtreeIfNeeded()
        let cancelFrame = operation.cancelButton.convert(operation.cancelButton.bounds, to: content)
        #expect(content.bounds.contains(cancelFrame))
        let request = Task { try await operation.review(review(), managed: [.gh], willPresent: {}) }
        while operation.confirmButton.isHidden { await Task.yield() }
        #expect(operation.window.level == .floating)
        #expect(abs(operation.window.frame.maxX - resolvingFrame.maxX) <= 1)
        #expect(abs(operation.window.frame.maxY - resolvingFrame.maxY) <= 1)
        #expect(operation.window.frame.height > resolvingFrame.height)
        operation.approve()
        try await request.value
        operation.progress("Publishing packages…")
        #expect(operation.status.stringValue == "Publishing packages…")
        #expect(operation.window.isVisible)
        #expect(operation.window.level == .normal)
        #expect(!operation.cancelButton.isEnabled)
        operation.retryPackages(["node"], upgrading: true)
        #expect(operation.cancelButton.isEnabled)
        #expect(operation.window.title == "Upgrade node")
        #expect(operation.selectedHooks.isEmpty)
        let retry = Task { try await operation.review(review(), willPresent: {}) }
        while operation.confirmButton.isHidden { await Task.yield() }
        operation.approve()
        try await retry.value
        operation.complete()
        #expect(!operation.window.isVisible)
    }
}

}
