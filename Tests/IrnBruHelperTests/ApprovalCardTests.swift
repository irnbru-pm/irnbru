import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import IrnBruCore
import IrnBruUI
@testable import IrnBruAuthorization
@testable import IrnBruHelper
import Testing

private final class TestApprovalCard: ApprovalCard {
    override var isKeyWindow: Bool { ApprovalPresentation.shared.keyWindow === self }
}

// These panels share three process-wide slots, including while a test awaits.
@Suite(.serialized, AppKitTestLoop()) @MainActor struct ApprovalCardTests {
    private func requestBody(_ layout: NSStackView) throws -> ApprovalTextScrollView {
        let card = try #require(layout.arrangedSubviews.compactMap { $0 as? NSBox }.first)
        let overview = try #require(card.contentView?.subviews.first as? NSStackView)
        return try #require(overview.arrangedSubviews.last as? ApprovalTextScrollView)
    }

    @Test func disclosureNamesTheOneTimeActionAndThePersistentException() {
        var summary = ApprovalSummary(id: UUID(), title: "Disclose GitHub token?", credential: "example",
            launcher: "Editor", classification: "Secret Disclosure", details: "", remembersApproval: false, canDenyTwoMinutes: false)
        summary.disclosesGitHubToken = true
        summary.reusesCommandRead = true
        summary.hasUnendorsedIntermediary = true
        let path = "/opt/bru/python/3.14/bin/python3"
        summary.intermediaryPath = path
        summary.intermediaryIdentity = .protectedPath(path)
        #expect(summary.primaryAllowAction == "allowOnce")
        #expect(summary.approvalTitle(trusting: false) == "Disclose Once")
        #expect(summary.approvalTitle(trusting: true) == "Disclose Once & Trust python3…")
        #expect(summary.trustIdentity == "Root-protected · " + path)
        #expect(summary.intermediaryWarning?.contains("Root can replace") == true)
        #expect(summary.windowNotice?.contains("five minutes") == true)
    }

    @Test func appleTrustStartsCheckedAndRequiresConfirmation() throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .gpg, target: target, targetCodeHash: Data(),
                                         ancestors: [], launchers: [], arguments: [], workingDirectory: "/")
        let launcher = VerifiedLauncher(execution: target, identifier: "test", requirement: "test", runtime: .hardened, name: "Editor")
        var summary = ApprovalSummary(id: UUID(), title: "Allow GPG signing?", credential: "work",
            launcher: launcher.name, classification: "Local Write", details: "", remembersApproval: false, canDenyTwoMinutes: false)
        summary.hasUnendorsedIntermediary = true
        summary.intermediaryPath = "/bin/zsh"
        summary.intermediaryIdentity = .signed(requirement: "fixture", identifier: "com.apple.zsh", runtime: .hardened)
        #expect(!summary.defaultsToTrust)
        summary.appleSignedIntermediary = true
        var decisions: [String] = []
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
                                details: {}, decide: { decisions.append($0) })
        defer { card.close() }
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let buttons = descendants(try #require(card.contentView)).compactMap { $0 as? NSButton }
        let trust = try #require(buttons.first { $0.title == "Always Trust zsh for Editor" })
        let approve = try #require(buttons.first { $0.title == "Allow Once & Trust zsh…" })
        #expect(trust.state == .on)
        #expect(decisions.isEmpty)
        approve.performClick(nil)
        #expect(decisions == ["allowIntermediary"])
        let confirmation = try #require(ApprovalCard.trustConfirmation(summary, launcher: launcher))
        #expect(confirmation.buttons.map(\.title) == ["Cancel", "Approve Once & Save Trust"])
        trust.performClick(nil)
        approve.performClick(nil)
        #expect(decisions.last == "allowOnce")
        summary.intermediaryIdentity = .protectedPath("/opt/bru/python")
        #expect(!summary.defaultsToTrust)
    }

    @Test(arguments: [ManagedTarget.gpg, .blessedScriptRun])
    func intermediaryCardSeparatesPermanentConsentFromOrdinaryApproval(kind: ManagedTarget) throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: kind, target: target, targetCodeHash: Data(),
                                         ancestors: [], launchers: [], arguments: [], workingDirectory: "/")
        var summary = ApprovalSummary(id: UUID(), title: kind == .gpg ? "Allow GPG signing?" : "Run Blessed Script?",
            credential: kind == .gpg ? "work" : "/tmp/script.sh",
            launcher: "Example", classification: "Local Write", details: "", remembersApproval: false, canDenyTwoMinutes: false)
        summary.hasUnendorsedIntermediary = true
        summary.intermediaryPath = "/bin/zsh"
        summary.intermediaryIdentity = .signed(requirement: "zsh", identifier: "com.apple.zsh", runtime: .hardened)
        let slot = try #require(ApprovalCard.availableSlot)
        var decision: String?
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, details: {}, decide: { decision = $0 })
        defer { card.close() }
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let children = descendants(try #require(card.contentView))
        let buttons = children.compactMap { $0 as? NSButton }
        let labels = children.compactMap { ($0 as? NSTextField)?.stringValue }
        #expect(labels.contains { $0.contains("any project") && $0.contains("without asking") })
        #expect(labels.contains { $0.contains("/bin/zsh") && $0.contains("com.apple.zsh") })
        #expect(summary.intermediaryWarning?.contains("other paths") == true)
        #expect(buttons.contains { $0.title == "Learn More ↗" })
        let menu = try #require(buttons.compactMap { $0 as? NSPopUpButton }.first)
        #expect(!menu.isHidden && menu.isEnabled)
        #expect(menu.itemTitles.contains("Request Details…"))
        let approve = try #require(buttons.first { $0.title == "Allow Once" })
        let trust = try #require(buttons.first { $0.title == "Always Trust zsh for Example" })
        #expect(trust.state == .off)
        trust.performClick(nil)
        #expect(decision == nil)
        #expect(approve.title == "Allow Once & Trust zsh…")
        approve.performClick(nil)
        #expect(decision == "allowIntermediary")
        trust.performClick(nil)
        #expect(approve.title == "Allow Once")
        approve.performClick(nil)
        #expect(decision == "allowOnce")
    }

    @Test func deviceFarmApprovalShowsProfileAndUploadRiskWithoutArgumentValues() throws {
        _ = NSApplication.shared
        let evidence = ExecutionEvidence(kind: .aws, target: try ProcessExecution.capture(getpid()), targetCodeHash: Data(),
            ancestors: [], launchers: [], arguments: ["--profile", "axexo", "devicefarm", "create-upload",
                "--project-arn", "private-project", "--name", "private.apk", "--type", "ANDROID_APP"], workingDirectory: "/")
        let chain = try AWSProfileChain.parse("", selectedProfile: "axexo", storedProfiles: ["axexo"])
        let request = try CredentialRequest(operation: .use, key: AWSProfiles.key("axexo"), credentialRevision: nil,
            evidence: evidence, tool: .aws, awsChain: chain)
        #expect(request.classification == .secretDump)
        var summary = ApprovalSummary(id: request.id, title: "Use elevated AWS authority?",
            credential: try #require(request.awsProfileDisplayName), launcher: "Unverified Launcher",
            classification: operationClassificationTitle(request.classification), details: "",
            remembersApproval: false, canDenyTwoMinutes: false)
        summary.approvalReason = "IrnBru could not verify a launcher for this request."
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
            details: {}, decide: { _ in })
        defer { card.close() }
        func labels(_ view: NSView) -> [String] {
            if let field = view as? NSTextField { return [field.stringValue] }
            return view.subviews.flatMap { labels($0) }
        }
        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        let fields = labels(layout)
        #expect(fields.contains("axexo"))
        #expect(fields.contains("aws devicefarm create-upload"))
        #expect(!fields.joined().contains("private"))
        let scroll = try requestBody(layout)
        let body = try #require(scroll.documentView as? NSTextView)
        #expect(body.string.contains("presigned URL"))
        #expect(body.string.contains("could not verify a launcher"))
        #expect(!scroll.hasVerticalScroller)
    }

    @Test func blessingKeepsItsReviewFirstLayout() throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .scriptRunner, target: target, targetCodeHash: Data(),
            ancestors: [], launchers: [], arguments: [], workingDirectory: "/")
        let summary = ApprovalSummary(id: UUID(), title: "Bless Script?", credential: "/work/release.sh",
            launcher: "Terminal", classification: "Script Blessing", details: "",
            remembersApproval: false, canDenyTwoMinutes: false)
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
            allowTitle: "Review…", canConfigure: true, showsDetails: false, isBlessing: true,
            details: {}, decide: { _ in })
        defer { card.close() }
        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        #expect(layout.arrangedSubviews.first is NSBox)
        let body = try #require(layout.arrangedSubviews[2] as? ApprovalTextScrollView)
        #expect(body.text.string.contains("Process Chain"))
        let actions = try #require(layout.arrangedSubviews.last as? NSStackView)
        let titles = actions.arrangedSubviews.compactMap { ($0 as? NSButton)?.title }
        #expect(titles.contains("Review…"))
    }

    @Test func scriptApprovalCardShowsTheCallerAndRoutesConfigureGate() throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .scriptRunner, target: target, targetCodeHash: Data(),
            ancestors: [try ProcessExecution.capture(getppid())], launchers: [], arguments: [], workingDirectory: "/work")
        var summary = ApprovalSummary(id: UUID(), title: "Run Blessed Script?", credential: "/work/release.sh",
            launcher: "Unverified Launcher", classification: "Script execution", details: "",
            remembersApproval: false, canDenyTwoMinutes: false)
        summary.approvalReason = "Allow this invocation."
        let slot = try #require(ApprovalCard.availableSlot)
        let sheet = NSPanel()
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, allowTitle: "Allow Once",
                                canConfigure: true, details: {}, decide: { _ in })
        defer { card.close() }
        card.configure = { $0.beginSheet(sheet) }

        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        let scroll = try requestBody(layout)
        let chain = try #require(scroll.documentView as? NSTextView)
        #expect(chain.string.contains("Allow this invocation."))
        #expect(chain.accessibilityLabel() == "Approval reason and process chain")
        try #require(chain.string.hasSuffix(" → " + URL(fileURLWithPath: target.path).lastPathComponent + " \(target.pid)"))
        let storage = try #require(chain.textStorage)
        let arrow = (chain.string as NSString).range(of: "→", options: .backwards).location
        #expect(storage.attribute(.foregroundColor, at: arrow, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
        #expect(storage.attribute(.foregroundColor, at: storage.length - 1, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
        #expect(!scroll.hasVerticalScroller)
        #expect(card.contentView?.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "IRNBRU" } == true)
        #expect(ApprovalCard.callerDetails(evidence, launcher: nil).contains("Working directory: /work"))
        let actions = try #require(layout.arrangedSubviews.last as? NSStackView)
        let buttonTitles = actions.arrangedSubviews.compactMap { ($0 as? NSButton)?.title }
        #expect(buttonTitles.contains("Allow Once"))
        let more = try #require(actions.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first)
        #expect(more.itemTitles.contains("Configure Gate…"))
        let menu = try #require(more.menu)
        #expect(!card.isConfiguring)
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        #expect(card.isConfiguring)
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        #expect(!card.isConfiguring)

        more.selectItem(withTitle: "Configure Gate…")
        more.sendAction(more.action, to: more.target)
        #expect(card.attachedSheet === sheet)
        #expect(card.isConfiguring)
        card.endSheet(sheet)
        #expect(!card.isConfiguring)
    }

    @Test func approvalShowsTheVerifiedLauncherBundleIcon() throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        try #require(FileManager.default.fileExists(atPath: terminal.path))
        var launcher = VerifiedLauncher(execution: target, identifier: "com.apple.Terminal", requirement: "sample",
                                        runtime: .hardened, name: "terminal-executable")
        launcher.bundlePath = terminal.path
        let evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(), ancestors: [],
                                         launchers: [launcher], arguments: [], workingDirectory: "/work")
        var summary = ApprovalSummary(id: UUID(), title: "Allow GitHub credential use?", credential: "work",
                                      launcher: launcher.name, classification: "Read Only", details: "",
                                      remembersApproval: false, canDenyTwoMinutes: false)
        summary.launcherRequirement = launcher.requirement
        let slot = try #require(ApprovalCard.availableSlot)
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, launcher: launcher, details: {}, decide: { _ in })
        defer { card.close() }
        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        let identity = try #require(layout.arrangedSubviews.first as? NSStackView)
        let icon = try #require(identity.arrangedSubviews.first as? NSImageView)
        let labels = try #require(identity.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
        #expect(icon.image?.tiffRepresentation == NSWorkspace.shared.icon(forFile: terminal.path).tiffRepresentation)
        #expect(labels.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue } == ["Terminal", "Verified launcher"])
    }

    @Test func changingReuseEndsLiveReviewsAndInvalidatesPendingTickets() throws {
        let gate = ToolApprovals()
        defer { gate.cancelAll() }
        let process = try ProcessExecution.capture(getpid())
        let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
        let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(),
            ancestors: [], launchers: [launcher], arguments: [], workingDirectory: "/work")
        func ticket() throws -> ToolApprovals.ReviewWindow? {
            try gate.reviewWindow(evidence: evidence, action: "Run", subject: "fixture", revision: nil, binding: ["fixture"])
        }
        var grants = [ActiveGrant]()
        gate.grantsChanged = { grants = $0 }
        gate.setApprovalPreferences(KeychainDefaults(approvalDuration: .one))
        let first = try #require(try ticket())
        #expect(first.summary.approvalDuration == .one)
        gate.openReview(first)
        let id = try #require(gate.matchingReview(first))
        #expect(grants.summaries().first?.remaining == 60)
        gate.setApprovalPreferences(KeychainDefaults(syncEnabled: false, approvalDuration: .one))
        #expect(gate.matchingReview(first) == id)
        gate.setApprovalPreferences(KeychainDefaults(approvalDuration: .ten))
        gate.renewReview(id)
        gate.openReview(first)
        #expect(grants.isEmpty)
        let longer = try #require(try ticket())
        #expect(longer.summary.approvalDuration == .ten)
        gate.openReview(longer)
        #expect(grants.summaries().first?.remaining == 600)
        gate.setApprovalPreferences(KeychainDefaults(approvalDuration: .two))
        #expect(grants.isEmpty)
        gate.openReview(try ticket())
        #expect(grants.summaries().first?.remaining == 120)
        gate.setApprovalPreferences(KeychainDefaults(rememberApprovals: false, approvalDuration: .two))
        #expect(grants.isEmpty)
        #expect(try ticket() == nil)
    }

    @Test(arguments: ApprovalDuration.allCases) func libraryValidationCardExplainsAndRoutesBothChoices(duration: ApprovalDuration) throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
            ancestors: [], launchers: [], arguments: [], workingDirectory: "/work")
        for eligible in [true, false] {
            var summary = ApprovalSummary(id: UUID(), title: "Allow GitHub credential use?", credential: "work",
                launcher: "claude", classification: "Read Only", details: "", remembersApproval: eligible, canDenyTwoMinutes: false)
            summary.launcherRuntime = .hardenedAllowingLibraryValidationDisabled
            summary.approvalDuration = duration
            var decisions: [String] = []
            let slot = try #require(ApprovalCard.availableSlot)
            let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, details: {}, decide: { decisions.append($0) })
            defer { card.close() }
            let layout = try #require(card.contentView?.subviews.first as? NSStackView)
            let scroll = try requestBody(layout)
            let text = try #require(scroll.documentView as? NSTextView)
            #expect(text.string.contains("claude has library validation disabled"))
            #expect(text.string.contains("Code loaded into this process"))
            #expect(text.string.contains("Each successful matching use restarts the \(duration.rawValue)-minute timer.") == eligible)
            let buttons = layout.arrangedSubviews.compactMap { $0 as? NSStackView }
                .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
            let content = try #require(card.contentView)
            content.layoutSubtreeIfNeeded()
            for button in buttons where !button.isHidden {
                #expect(content.bounds.contains(button.convert(button.bounds, to: content)))
            }
            let once = try #require(buttons.first { $0.title == "Allow Once" })
            once.sendAction(once.action, to: once.target)
            #expect(decisions == ["allowOnce"])
            let timed = buttons.first { $0.title == duration.allowTitle }
            #expect((timed != nil) == eligible)
            if let timed {
                timed.sendAction(timed.action, to: timed.target)
                #expect(decisions == ["allowOnce", "allowTimed"])
            }
        }
    }

    @Test(arguments: ["example/project", "example/" + String(repeating: "long-name", count: 12)])
    func gitSSHFieldsAlignWithAccessAndWrap(repository: String) throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .sshClient, target: target, targetCodeHash: Data(),
            ancestors: [], launchers: [], arguments: [], workingDirectory: "/")
        let git = try GitSSHOperation.parse(GitSSHOperation.transport + ["github.com", "git-receive-pack '\(repository)'"])
        var summary = ApprovalSummary(id: UUID(), title: "Allow Git push over SSH?", credential: "work",
            launcher: "Terminal", classification: "Remote Write", details: "",
            remembersApproval: true, canDenyTwoMinutes: false)
        summary.signingKeyName = "work"
        summary.gitSSHDetails = "Destination: github.com\nRepository: \(repository)\nService: git-receive-pack"
        summary.gitPushWindow = true
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
                                gitSSH: git, details: {}, decide: { _ in })
        defer { card.close() }
        let content = try #require(card.contentView)
        content.layoutSubtreeIfNeeded()
        let layout = try #require(content.subviews.first as? NSStackView)
        let body = try requestBody(layout)
        #expect(!body.text.string.contains("Destination:"))
        #expect(body.text.string.contains("Git pushes"))
        let overview = try #require(body.superview as? NSStackView)
        let rows = overview.arrangedSubviews.compactMap { $0 as? NSStackView }
        let expected = [("Access", "Remote Write"), ("Signing key", "work"), ("Destination", "github.com"),
                        ("Repository", repository), ("Service", "git-receive-pack")]
        try #require(rows.count == expected.count)
        var columns = Set<CGFloat>()
        for (row, pair) in zip(rows, expected) {
            #expect((row.arrangedSubviews.first as? NSImageView)?.image != nil)
            let fields = row.arrangedSubviews.compactMap { $0 as? NSTextField }
            #expect(fields.map(\.stringValue) == [pair.0, pair.1])
            let value = try #require(fields.last)
            let frame = value.convert(value.bounds, to: content)
            columns.insert(frame.minX)
            #expect(content.bounds.contains(frame))
            if pair.0 == "Repository", repository.count > 50 { #expect(frame.height > 30) }
        }
        #expect(columns.count == 1)
    }

    @Test func timedApprovalFitsTheEntireProcessChain() throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let parent = try ProcessExecution.capture(getppid())
        let evidence = ExecutionEvidence(kind: .sshClient, target: target, targetCodeHash: Data(),
            ancestors: [parent], launchers: [], arguments: [], workingDirectory: "/work")
        var summary = ApprovalSummary(id: UUID(), title: "Allow SSH authentication?", credential: "work",
            launcher: "Terminal", classification: "SSH Authentication", details: "",
            remembersApproval: true, canDenyTwoMinutes: true)
        summary.signingKeyName = "work"
        summary.launcherRuntime = .hardened
        summary.sshKeyWindowNotice = "With timed approval, Terminal can use work to authenticate to any host that accepts this key. Connections can stay open afterward."
        summary.approvalReason = "This key requires approval."
        summary.gitSSHDetails = "Destination: github.com\nRepository: example/project\nService: git-upload-pack"
        let slot = try #require(ApprovalCard.availableSlot)
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, details: {}, decide: { _ in })
        defer { card.close() }
        let content = try #require(card.contentView)
        content.layoutSubtreeIfNeeded()
        let layout = try #require(content.subviews.first as? NSStackView)
        let scroll = try requestBody(layout)
        let text = try #require(scroll.documentView as? NSTextView)
        let manager = try #require(text.textLayoutManager)
        manager.ensureLayout(for: manager.documentRange)
        #expect(manager.usageBoundsForTextContainer.maxY <= scroll.contentSize.height)
        #expect(text.frame.height <= scroll.contentSize.height)
        #expect(!scroll.hasVerticalScroller)
        let nextSlot = try #require(ApprovalCard.availableSlot)
        let next = ApprovalCard(summary: summary, evidence: evidence, slot: nextSlot, details: {}, decide: { _ in })
        defer { next.close() }
        #expect(!card.frame.intersects(next.frame))
    }

    @Test func ordinarySSHCardExplainsBundledGit() throws {
        let fork = "/Applications/Fork.app/Contents"
        let chain = [fork + "/Resources/git-instance/bin/git", fork + "/MacOS/Fork"]
        let message = try #require(SSHService.ordinaryGitNotice(ancestorPaths: chain))
        #expect(message.contains("Fork is using its bundled Git"))
        #expect(message.contains("/usr/bin/git"))
        #expect(SSHService.ordinaryGitNotice(ancestorPaths: ["/bin/zsh"]) == nil)
    }

    @Test(arguments: [false, true]) func hardenedLauncherApprovalUsesTheReviewedWindowChoice(hasIntermediary: Bool) throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .aws, target: target, targetCodeHash: Data(),
                                         ancestors: [], launchers: [], arguments: [], workingDirectory: "/")
        for enabled in [true, false] {
            var summary = ApprovalSummary(id: UUID(), title: "Allow AWS credential use?", credential: "work",
                launcher: "portal-sessiond", classification: "Read Only", details: "", remembersApproval: enabled, canDenyTwoMinutes: false)
            summary.launcherRuntime = .hardened
            summary.hasUnendorsedIntermediary = hasIntermediary
            let slot = try #require(ApprovalCard.availableSlot)
            var decision: String?
            let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, details: {}, decide: { decision = $0 })
            defer { card.close() }
            let layout = try #require(card.contentView?.subviews.first as? NSStackView)
            let buttons = layout.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
                .compactMap { $0 as? NSButton }.filter { $0.title.hasPrefix("Allow") }
            let opensByDefault = enabled && !hasIntermediary
            #expect(buttons.map(\.title) == ([opensByDefault ? "Allow" : "Allow Once"]))
            let button = try #require(buttons.first)
            button.sendAction(button.action, to: button.target)
            #expect(decision == (opensByDefault ? "allowTimed" : "allowOnce"))
            if hasIntermediary {
                #expect(summary.windowNotice?.contains("intermediary") == true)
            }
            summary.launcherRuntime = .protectedInstallation
            #expect(summary.offersWindowChoice == (enabled && !hasIntermediary))
            #expect(!summary.opensWindowByDefault)
        }
    }

    @Test func focusFollowsTheVerifiedLauncherAcrossSigningTeams() throws {
        let target = try ProcessExecution.capture(getpid())
        let parent = try ProcessExecution.capture(getppid())
        let evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
            ancestors: [parent], launchers: [], arguments: [], workingDirectory: "/")
        let pairs = ["Portal", "Stargate"].map {
            FocusAssociation(appName: $0, appKey: $0, helperName: "Rex", source: .verifiedLauncher("rex"))
        }
        let saved = try JSONDecoder().decode([FocusAssociation].self, from: JSONEncoder().encode(pairs))
        func matches(_ app: String?, launcher: String?) -> Bool {
            ApprovalCard.matchesAssociation(frontmost: target, evidence: evidence,
                                             launcherKey: launcher, associations: saved) {
                $0 == parent ? "rex" : app
            }
        }
        #expect(matches("Portal", launcher: "rex"))
        #expect(matches("Stargate", launcher: "rex"))
        #expect(!matches("Other", launcher: "rex"))
        #expect(!matches(nil, launcher: "rex"))
        #expect(!matches("Portal", launcher: nil))
        #expect(!matches("Portal", launcher: "other"))
    }

    @Test func approvalKeyboardFocusRespectsPreference() throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let parent = try ProcessExecution.capture(getppid())
        let evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data(),
            ancestors: [parent], launchers: [], arguments: [], workingDirectory: "/")
        let summary = ApprovalSummary(id: UUID(), title: "Use credential?", credential: "work",
            launcher: "Caller", classification: "Read Only", details: "",
            remembersApproval: false, canDenyTwoMinutes: false)
        let pair = FocusAssociation(appName: "App", appKey: "app", helperName: "Helper", source: .bundledHelper("helper"))
        let frontmost = target
        func matches(_ app: String, _ helper: String?) -> Bool {
            ApprovalCard.matchesAssociation(frontmost: frontmost, evidence: evidence, associations: [pair]) {
                if $0 == frontmost { return app }
                return $0 == parent ? helper : nil
            }
        }
        #expect(matches("app", "helper"))
        #expect(!matches("other", "helper"))
        #expect(!matches("app", "other"))
        #expect(!matches("app", nil))
        #expect(!matches("helper", "app"))

        let cases: [(ApprovalWindowFocus, pid_t?, Bool, ApprovalShortcut)] = [
            (.activeApp, nil, false, .enter), (.activeApp, pid_t.max, false, .enter),
            (.activeApp, target.pid, true, .enter), (.activeApp, parent.pid, true, .enter),
            (.never, target.pid, false, .enter), (.always, nil, true, .enter),
            (.always, nil, true, .none), (.always, nil, true, .commandEnter)
        ]
        for (focus, pid, shouldFocus, shortcut) in cases {
            var decisions: [String] = []
            let slot = try #require(ApprovalCard.availableSlot)
            let card = TestApprovalCard(summary: summary, evidence: evidence, slot: slot,
                                    details: {}, decide: { decisions.append($0) })
            defer { card.close() }
            card.present(frontmostPID: pid, focus: focus, shortcut: shortcut)
            #expect((card.defaultButtonCell != nil) == (shouldFocus && shortcut == .enter))
            guard shouldFocus else {
                #expect(!card.isKeyWindow)
                continue
            }
            let nextSlot = try #require(ApprovalCard.availableSlot)
            let next = TestApprovalCard(summary: summary, evidence: evidence, slot: nextSlot, details: {}, decide: { _ in })
            defer { next.close() }
            next.present(frontmostPID: target.pid, focus: .activeApp)
            #expect(next.defaultButtonCell == nil)
            try #require(card.isKeyWindow)
            #expect(NSApp.keyWindow !== card)
            #expect(!NSApp.isActive)
            #expect(card.alphaValue == 0 && card.ignoresMouseEvents)
            func press(_ key: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], repeats: Bool = false) throws {
                let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: 0, windowNumber: card.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: repeats, keyCode: code))
                card.sendEvent(event)
            }
            for (key, code) in [("\r", UInt16(36)), ("\u{3}", UInt16(76))] {
                try press(key, code, repeats: true)
                try press(key, code, .command, repeats: true)
                try press(key, code, [.command, .shift])
                #expect(decisions.isEmpty)
                try press(key, code)
                #expect(decisions == (shortcut == .enter ? ["allowOnce"] : []))
                decisions.removeAll()
                try press(key, code, .command)
                #expect(decisions == (shortcut == .commandEnter ? ["allowOnce"] : []))
                decisions.removeAll()
            }
            try press("\u{1b}", 53)
            #expect(decisions == ["deny"])
        }
    }

    @Test func scriptReviewShowsSigningAndDestructiveGitAccess() throws {
        _ = NSApplication.shared
        let source = """
        #!/bin/sh
        # --- irnbru
        # policies:
        #   gpg: sign
        #   git-ssh: push
        #   ssh-agent: authenticate
        # ---
        """
        let script = try ScriptBlessing(path: "/work/release.sh", contents: Data(source.utf8))
        let panel = ScriptReview(title: "Bless Script?", details: "Review this script.", caller: "Terminal",
                                 invocation: nil, requesterName: "Terminal", verifiedLauncher: nil,
                                 blessing: script, previous: nil, confirm: "Bless Script", offersWindowChoice: false, approvalDuration: .ten) { _ in }
        defer { panel.close() }
        func labels(_ view: NSView) -> [String] {
            if let label = view as? NSTextField { return [label.stringValue] }
            return view.subviews.flatMap(labels)
        }
        let text = labels(try #require(panel.contentView)).joined(separator: "\n")
        #expect(text.contains("GPG: Sign with the selected key"))
        #expect(text.contains("force pushes and ref deletion"))
        #expect(text.contains("Authenticate with any enrolled key at any destination"))
    }

    @Test func scriptReviewFitsShortSourceAndScrollsLongSourceWithTheReview() throws {
        _ = NSApplication.shared
        let longScript = Int((NSScreen.main?.visibleFrame.height ?? 700) / 12) + 100
        for lines in [8, longScript] {
            let source = "#!/bin/sh\n# --- irnbru\n# policies: { inherit: true }\n# ---\n" + String(repeating: "echo hello\n", count: lines)
            let script = try ScriptBlessing(path: "/work/install.sh", contents: Data(source.utf8))
            let panel = ScriptReview(title: "Bless Script?", details: "Review this script.", caller: "Terminal",
                                     invocation: nil, requesterName: "Terminal", verifiedLauncher: nil,
                                     blessing: script, previous: nil, confirm: "Bless Script", offersWindowChoice: lines == longScript, approvalDuration: .ten) { _ in }
            defer { panel.close() }
            let content = try #require(panel.contentView)
            content.layoutSubtreeIfNeeded()
            let stack = try #require(content.subviews.first as? NSStackView)
            let buttons = try #require(stack.arrangedSubviews.last as? NSStackView)
            let titles = buttons.arrangedSubviews.compactMap { ($0 as? NSButton)?.title }
            #expect(titles.contains("Allow for 10 Minutes") == (lines == longScript))
            let review = try #require(stack.arrangedSubviews.first as? NSScrollView)
            let document = try #require(review.documentView)
            let body = try #require(document.subviews.first as? NSStackView)
            let section = try #require(body.arrangedSubviews.last as? NSStackView)
            let box = try #require(section.arrangedSubviews.last as? NSBox)
            let code = try #require(box.contentView?.subviews.first as? NSScrollView)
            let text = try #require(code.documentView as? NSTextView)
            #expect(text.frame.height <= code.contentSize.height)
            #expect((document.frame.height > review.contentSize.height) == (lines == longScript))
        }
    }

    @Test(arguments: [false, true])
    func oversizedApprovalScrollsFromRequestToProcessChainWithFixedActions(dark: Bool) async throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let evidence = ExecutionEvidence(kind: .sshClient, target: target, targetCodeHash: Data(),
            ancestors: [], launchers: [], arguments: [], workingDirectory: "/work")
        let screen = try #require(NSScreen.main?.visibleFrame)
        let lines = Int(screen.height / 10) + 20
        var summary = ApprovalSummary(id: UUID(), title: "Allow SSH authentication?",
            credential: String(repeating: "credential\n", count: lines), launcher: "Terminal",
            classification: "SSH Authentication", details: "", remembersApproval: false, canDenyTwoMinutes: false)
        summary.approvalReason = String(repeating: "Review this request.\n", count: lines)
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
                                details: {}, decide: { _ in })
        defer { card.close() }
        card.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let content = try #require(card.contentView)
        content.layoutSubtreeIfNeeded()
        let layout = try #require(content.subviews.first as? NSStackView)
        let scroll = try #require(layout.arrangedSubviews.first as? NSScrollView)
        let document = try #require(scroll.documentView)
        let actions = try #require(layout.arrangedSubviews.last)
        let footer = actions.convert(actions.bounds, to: content)
        #expect(screen.contains(card.frame))
        #expect(card.accessibilityTitle() == summary.title)
        #expect(content.bounds.contains(footer))
        #expect(scroll.hasVerticalScroller)
        #expect(scroll.documentVisibleRect.minY == 0)
        #expect(document.bounds.height > screen.height * 2)
        document.scrollToVisible(NSRect(x: 0, y: document.bounds.maxY - 1, width: 1, height: 1))
        #expect(scroll.documentVisibleRect.maxY >= document.bounds.maxY - 1)
        #expect(actions.convert(actions.bounds, to: content) == footer)
        let body = try #require(document.subviews.first as? NSStackView)
        let explanation = try requestBody(body)
        let text = try #require(explanation.documentView as? NSTextView)
        #expect(text.frame.height <= explanation.contentSize.height)
        card.orderFrontRegardless()
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                        wheel1: 60, wheel2: 0, wheel3: 0))
        text.scrollWheel(with: try #require(NSEvent(cgEvent: event)))
        for _ in 0..<25 where scroll.documentVisibleRect.maxY >= document.bounds.maxY - 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(scroll.documentVisibleRect.maxY < document.bounds.maxY - 1)
    }

    @Test func touchIDUsesTheApprovalCardsContextAndRestoresActions() throws {
        _ = NSApplication.shared
        let evidence = ExecutionEvidence(kind: .scriptRunner, target: try ProcessExecution.capture(getpid()),
            targetCodeHash: Data(), ancestors: [], launchers: [], arguments: [], workingDirectory: "/work")
        let summary = ApprovalSummary(id: UUID(), title: "Run script?", credential: "/work/test.sh",
            launcher: "Unverified Launcher", classification: "Script execution", details: "",
            remembersApproval: false, canDenyTwoMinutes: false)
        let card = TestApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
                                details: {}, decide: { _ in Issue.record("Unexpected decision") })
        defer { card.close() }
        let context = LAContext()
        let prompt = try #require(card.touchID)
        #expect(throws: CancellationError.self) { try prompt.begin(context, action: "Allow Once") }
        card.orderFrontRegardless()
        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        let actions = try #require(layout.arrangedSubviews.last as? NSStackView)
        let buttons = actions.arrangedSubviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
        try prompt.begin(context, action: "Allow Once")
        let row = try #require(actions.arrangedSubviews.last as? NSStackView)
        let icon = try #require(row.arrangedSubviews.last as? LAAuthenticationView)
        #expect(icon.context === context)
        #expect(icon.window === card)
        // Simulate the transient full-to-half opacity change of the system glyph.
        ApprovalPresentation.shared.show(card, takingFocus: true)
        let glyph = NSView(frame: icon.bounds)
        glyph.wantsLayer = true
        icon.addSubview(glyph)
        icon.needsLayout = true
        icon.layoutSubtreeIfNeeded()
        let layer = try #require(glyph.layer)
        layer.opacity = 0.5
        let hold = try #require(layer.animation(forKey: "IrnBru.touchIDBrightness") as? CABasicAnimation)
        #expect(hold.keyPath == "opacity")
        #expect(hold.fillMode == .backwards)
        #expect(hold.duration > 0 && hold.duration <= 0.15)
        #expect(layer.opacity == 0.5)
        layer.opacity = 1
        #expect(layer.animation(forKey: "IrnBru.touchIDBrightness") == nil)
        glyph.removeFromSuperview()
        #expect(icon.frame.width > 0 && icon.frame.height > 0)
        #expect(buttons.allSatisfy { $0.isHidden })
        #expect(throws: CancellationError.self) { try prompt.begin(LAContext(), action: "Allow Once") }
        prompt.end()
        #expect(icon.window == nil)
        #expect(buttons.allSatisfy { !$0.isHidden })
    }

    @Test func requiredTouchIDBindsTheScanToTheSelectedDuration() async throws {
        _ = NSApplication.shared
        let target = try ProcessExecution.capture(getpid())
        let terminal = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal"))
        var launcher = VerifiedLauncher(execution: target, identifier: "com.apple.Terminal", requirement: "sample",
                                        runtime: .hardened, name: "Terminal")
        launcher.bundlePath = terminal.path
        let evidence = ExecutionEvidence(kind: .sshClient, target: target, targetCodeHash: Data(), ancestors: [],
                                         launchers: [launcher], arguments: [], workingDirectory: "/work")
        var summary = ApprovalSummary(id: UUID(), title: "Allow SSH authentication?", credential: "GitHub SSH Key",
            launcher: "Terminal", classification: "SSH Authentication", details: "", remembersApproval: true, canDenyTwoMinutes: true)
        summary.launcherRequirement = launcher.requirement
        summary.signingKeyName = summary.credential
        summary.approvalDuration = .one
        var decisions = [String]()
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: try #require(ApprovalCard.availableSlot),
                                launcher: launcher, requiresTouchID: true, details: {}, decide: { decisions.append($0) })
        defer { card.close() }
        let gate = ToolApprovals()
        let once = TestSensor(), timed = TestSensor()
        gate.machineTouchID = { true }
        gate.makeTouchIDContext = { once.reply == nil ? once : timed }
        card.present(focus: .always)
        card.listenForTouchID(using: gate, action: "Allow Once")
        let layout = try #require(card.contentView?.subviews.first as? NSStackView)
        let footer = try #require(layout.arrangedSubviews.last as? NSStackView)
        let visible = footer.arrangedSubviews.filter { !$0.isHidden }
        #expect(layout.arrangedSubviews.first is NSStackView)
        #expect(layout.arrangedSubviews[1] is NSBox)
        let fingerprint = try #require(visible.last as? LAAuthenticationView)
        let instruction = try #require(visible.dropLast().last as? NSTextField)
        #expect(instruction.stringValue == "Authorize with Touch ID")
        let deny = try #require(visible.compactMap { $0 as? NSButton }.first { $0.title == "Deny" })
        #expect(instruction.font == deny.font)
        #expect(instruction.frame.maxX <= fingerprint.frame.minX)
        #expect(fingerprint.frame.width > 0 && footer.bounds.contains(fingerprint.frame))
        #expect(visible.compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty } == ["Deny"])
        #expect(card.defaultButtonCell == nil)
        let choice = card.touchID.duration
        #expect(choice.title == "Allow matching requests for 1 minute")
        #expect(choice.window === card && choice.state == .off)
        let first = try #require(once.reply)
        choice.performClick(nil)
        #expect(choice.state == .on)
        let second = try #require(timed.reply)
        first(true, nil)
        await Task.yield()
        #expect(decisions.isEmpty)
        let activeSensor = try #require(footer.arrangedSubviews.last as? LAAuthenticationView)
        second(true, nil)
        for _ in 0..<20 where decisions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(decisions == ["allowTimed"])
        // The decision and its consumption can straddle a display update before dismissal.
        #expect(activeSensor.window === card)
        #expect(card.touchID.consumeConfirmation(for: "Allow for 1 Minute"))
        card.contentView?.layoutSubtreeIfNeeded()
        #expect(activeSensor.window === card)
        #expect(card.defaultButtonCell == nil)
        let titles = footer.arrangedSubviews.filter { !$0.isHidden }.compactMap { ($0 as? NSButton)?.title }
        #expect(!titles.contains("Allow Once") && !titles.contains("Allow for 1 Minute"))
        card.close()
        #expect(activeSensor.window == nil)
    }
}
