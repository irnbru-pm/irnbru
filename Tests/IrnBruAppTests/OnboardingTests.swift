import AppKit
import Foundation
import IrnBruAuthorization
import Testing
@testable import IrnBruApp

@Test func onboardingReturnsUntilExplicitlyDismissed() throws {
    let suite = "onboarding-tests-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    #expect(progress.shouldPresent)
    #expect(progress.step == .welcome)
    progress.step = .homebrew
    let reopened = OnboardingProgress(defaults: defaults)
    #expect(reopened.shouldPresent)
    #expect(reopened.step == .homebrew)
    reopened.dismiss()
    #expect(!OnboardingProgress(defaults: defaults).shouldPresent)
    #expect(OnboardingProgress.steps(hasTools: false) == [.welcome, .keychain, .homebrew, .finish])
    #expect(OnboardingProgress.steps(hasTools: true) == OnboardingProgress.Step.allCases)
}

@Test func onboardingDiscoveryKeepsCustomTapsOutOfCoreMigration() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for (name, tap) in [("jq", "homebrew/core"), ("custom", "someone/tap"), ("gh", "homebrew/core"), ("awscli", "homebrew/core")] {
        let version = root.appendingPathComponent("Cellar/\(name)/1.0")
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        let receipt = try JSONSerialization.data(withJSONObject: ["source": ["tap": tap], "installed_on_request": true])
        try receipt.write(to: version.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let bin = root.appendingPathComponent("bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let gh = bin.appendingPathComponent("gh")
    try Data().write(to: gh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    let found = OnboardingDiscovery.scan(prefixes: [root.path], paths: [bin.path])
    #expect(found.tools == ["gh"])
    #expect(found.formulae == ["jq"])
    #expect(found.notes.count == 1)
    #expect(found.notes.first?.contains("custom") == true)
    #expect(OnboardingDiscovery.scan(prefixes: [], paths: []).tools.isEmpty)
}

@Test @MainActor func onboardingSheetFitsAndRestoresOptionalStep() throws {
    _ = NSApplication.shared
    let suite = "onboarding-layout-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    for step in OnboardingProgress.Step.allCases {
        progress.step = step
        let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                                discovery: .init(tools: ["gh", "aws"], formulae: ["jq"], notes: []), finished: {})
        wizard.window.contentView?.layoutSubtreeIfNeeded()
        let root = wizard.window.contentView!
        let scroll = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        #expect(document.isFlipped)
        #expect(abs(document.visibleRect.minY) < 1)
        #expect(document.frame.width <= scroll.frame.width)
        #expect(wizard.window.contentView!.frame.width == 540)
        #expect(root.frame.height <= 660)
        if step != .tools { #expect(scroll.frame.height - document.frame.height < 60) }
        #expect(progress.step == step)
        if step == .tools {
            let stack = try #require(document.subviews.first as? NSStackView)
            let tabs = try #require(stack.arrangedSubviews.first as? NSSegmentedControl)
            #expect(tabs.segmentCount == 2)
            tabs.selectedSegment = 1
            tabs.sendAction(tabs.action, to: tabs.target)
            root.layoutSubtreeIfNeeded()
            #expect(root.frame.width == 540)
            #expect(root.frame.height <= 660)
            let headings = stack.arrangedSubviews.compactMap { ($0 as? NSStackView)?.arrangedSubviews.first as? NSTextField }.map(\.stringValue)
            #expect(headings == ["1. Install AWS CLI", "2. Import a profile"])
        }
    }
    progress.step = .tools
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    #expect(progress.step == .finish)
    #expect(wizard.window.title == "Set up IrnBru")
}

@Test @MainActor func onboardingButtonsAdvanceAndFinishOrDismiss() throws {
    _ = NSApplication.shared
    let suite = "onboarding-buttons-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    var finished = false
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: { finished = true })
    wizard.updateHelperControls(status: .enabled)
    let footer = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
    let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
    let next = try #require(buttons.first { $0.title == "Continue" })
    let back = try #require(buttons.first { $0.accessibilityLabel() == "Back" })
    next.performClick(nil)
    #expect(progress.step == .keychain)
    back.performClick(nil)
    #expect(progress.step == .welcome)
    progress.step = .homebrew
    next.performClick(nil)
    #expect(progress.step == .finish)
    #expect(progress.shouldPresent)
    next.performClick(nil)
    #expect(finished)
    #expect(!progress.shouldPresent)
    defaults.set(false, forKey: "onboardingDismissed")
    let dismiss = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Close setup" })
    dismiss.performClick(nil)
    #expect(!progress.shouldPresent)
}

@Test @MainActor func onboardingWelcomeConfirmsHelperAndSkipsSetupWhenEnabled() async throws {
    _ = NSApplication.shared
    let suite = "onboarding-helper-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("helper", forKey: "onboardingStep")
    let progress = OnboardingProgress(defaults: defaults)
    #expect(progress.step == .welcome)
    var enabled = 0
    let wizard = Onboarding(peer: { nil }, enableHelper: { enabled += 1 }, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    wizard.updateHelperControls(status: .notRegistered)
    let footer = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
    let next = try #require(footer.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Enable Helper" })
    #expect(wizard.window.contentView?.subviews.compactMap { $0 as? NSButton }.map { $0.accessibilityLabel() } == ["Close setup"])
    let confirmation = Onboarding.helperConfirmation()
    let link = try #require(confirmation.accessoryView as? NSTextField)
    #expect(link.attributedStringValue.attribute(.link, at: 0, effectiveRange: nil) as? URL == URL(string: "https://github.com/irnbru-pm/irnbru#readme"))
    next.performClick(nil)
    #expect(enabled == 0)
    var sheet = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    for _ in 0..<20 where wizard.window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(enabled == 0)
    #expect(progress.step == .welcome)
    next.performClick(nil)
    sheet = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    for _ in 0..<20 where enabled == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(enabled == 1)
    wizard.setHelperBusy(true)
    #expect(!next.isEnabled)
    wizard.setHelperBusy(false)
    wizard.updateHelperControls(status: .requiresApproval)
    #expect(next.title == "Enable Helper")
    wizard.updateHelperControls(status: .enabled)
    #expect(next.title == "Continue")
    next.performClick(nil)
    #expect(progress.step == .keychain)
    #expect(wizard.window.attachedSheet == nil)
    #expect(enabled == 1)
}

@Test @MainActor func onboardingDefaultsDelegationOnAndPreservesExplicitOptOut() throws {
    _ = NSApplication.shared
    let suite = "onboarding-delegation-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let discovery = OnboardingDiscovery(tools: [], formulae: [], notes: [])
    _ = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults, discovery: discovery, finished: {})
    #expect(defaults.bool(forKey: "preferEcosystemPackageManagers"))
    defaults.set(false, forKey: "preferEcosystemPackageManagers")
    _ = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults, discovery: discovery, finished: {})
    #expect(!defaults.bool(forKey: "preferEcosystemPackageManagers"))
}

@Test(arguments: [0, 1, 137]) @MainActor
func onboardingMigrationListsPackagesAndUpdatesPrimaryAction(count: Int) throws {
    _ = NSApplication.shared
    let suite = "onboarding-count-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.step = .homebrew
    let names = (0..<count).map { "package-\($0)" }
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: names, notes: ["custom: migrate manually."]), finished: {})
    let root = try #require(wizard.window.contentView)
    let footer = try #require(root.subviews.compactMap { $0 as? NSStackView }.first)
    let next = try #require(footer.arrangedSubviews.last as? NSButton)
    let scroll = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first)
    let content = try #require(scroll.documentView?.subviews.first as? NSStackView)
    let checkboxes = content.arrangedSubviews.compactMap { $0 as? NSButton }
    let actions = try #require(content.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
    let bulk = actions.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Deselect All" }
    #expect(checkboxes.map(\.title) == names)
    #expect(checkboxes.allSatisfy { $0.state == .on })
    #expect(actions.arrangedSubviews.contains { ($0 as? NSButton)?.title == "Manual migration details" })
    #expect(next.title == (count == 0 ? "Skip" : count == 1 ? "Migrate 1 pkg" : "Migrate \(count) pkgs"))
    #expect(next.isEnabled)
    root.layoutSubtreeIfNeeded()
    #expect(root.frame.height <= 660)
    if count > 0 {
        let bulk = try #require(bulk)
        next.performClick(nil)
        #expect(progress.step == .homebrew)
        let sheet = try #require(wizard.window.attachedSheet)
        #expect(!content.arrangedSubviews.contains { ($0 as? NSTextField)?.stringValue == "Reconnect to the helper before migrating." })
        wizard.window.endSheet(sheet)
        bulk.performClick(nil)
        #expect(checkboxes.allSatisfy { $0.state == .off })
        #expect(next.title == "Skip")
        #expect(bulk.title == "Select All")
        checkboxes[0].performClick(nil)
        #expect(next.title == "Migrate 1 pkg")
        #expect(checkboxes.dropFirst().allSatisfy { $0.state == .off })
        if count > 1 { bulk.performClick(nil) }
        #expect(checkboxes.allSatisfy { $0.state == .on })
        #expect(bulk.title == "Deselect All")
        bulk.performClick(nil)
    } else {
        #expect(bulk == nil)
    }
    next.performClick(nil)
    #expect(progress.step == .finish)
}

@Test func onboardingSeparatesExplicitPackagesFromSharedDependencies() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    for prefix in ["arm", "intel"] {
        for (name, requested) in [("jq", true), ("oniguruma", false), ("openssl", false)] {
            let version = root.appendingPathComponent("\(prefix)/Cellar/\(name)/1.0")
            try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
            let receipt: [String: Any] = ["source": ["tap": "homebrew/core"], "installed_on_request": requested, "installed_as_dependency": true]
            try JSONSerialization.data(withJSONObject: receipt).write(to: version.appendingPathComponent("INSTALL_RECEIPT.json"))
        }
    }
    let found = OnboardingDiscovery.scan(prefixes: [root.appendingPathComponent("arm").path, root.appendingPathComponent("intel").path], paths: [])
    #expect(found.formulae == ["jq"])
    #expect(found.indirectDependencyCount == 2)
    #expect(found.notes.isEmpty)
}

@Test @MainActor func onboardingReportsBlockersAndSupportsCredentialOnlySetup() async throws {
    _ = NSApplication.shared
    let suite = "onboarding-migration-review-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let progress = OnboardingProgress(defaults: defaults)
    progress.step = .homebrew
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: ["gh"], formulae: ["poppler", "ripgrep"], notes: []), finished: {})
    let root = try #require(wizard.window.contentView)
    let scroll = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first)
    let content = try #require(scroll.documentView?.subviews.first as? NSStackView)
    let boxes = content.arrangedSubviews.compactMap { $0 as? NSButton }
    let footer = try #require(root.subviews.compactMap { $0 as? NSStackView }.first)
    let next = try #require(footer.arrangedSubviews.last as? NSButton)
    wizard.reviewMigrationFailures(["poppler": "gnupg: unsupported step"])
    let sheet = try #require(wizard.window.attachedSheet)
    #expect(boxes.allSatisfy { $0.state == .on })
    wizard.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    for _ in 0..<20 where boxes.first?.state == .on { try await Task.sleep(for: .milliseconds(25)) }
    #expect(boxes.filter { $0.state == .on }.map(\.title) == ["ripgrep"])
    #expect(next.title == "Migrate 1 pkg")

    let scope = try #require(content.arrangedSubviews.compactMap { $0 as? NSSegmentedControl }.first)
    scope.selectedSegment = 1
    scope.sendAction(scope.action, to: scope.target)
    #expect(next.title == "Set Up Accounts")
    #expect(!content.arrangedSubviews.contains { $0 is NSButton })
    next.performClick(nil)
    #expect(progress.step == .tools)
}

@Test func preparationFailureOffersOnlyAffectedSelections() {
    let selected = ["ffmpeg-full", "tree"][...]
    #expect(MigrationCheck.preparationFailures("Affected packages: ffmpeg-full\nlibdeflate: archive failure", requested: selected) == ["ffmpeg-full": "libdeflate: archive failure"])
    #expect(MigrationCheck.preparationFailures("Affected packages: libdeflate\narchive failure", requested: selected) == nil)
}

@Test @MainActor func onboardingMigrationShowsLiveProgressAndStopsAfterDisconnect() throws {
    _ = NSApplication.shared
    let suite = "onboarding-progress-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    OnboardingProgress(defaults: defaults).step = .homebrew
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: ["jq"], notes: []), finished: {})
    wizard.reportMigrationProgress("Unrelated install")
    #expect(wizard.migrationProgress.log.string.isEmpty)
    wizard.beginMigrationProgress(count: 64)
    let progress = wizard.migrationProgress
    #expect(progress.superview != nil)
    #expect(!progress.activity.isHidden)
    #expect(progress.activity.isIndeterminate)
    #expect(progress.status.stringValue == "Checking packages and their dependencies…")
    wizard.reportMigrationProgress("Waiting for approval in the separate installation window…")
    wizard.reportMigrationProgress("Downloading jq: 50%")
    wizard.reportMigrationProgress("Verifying prepared packages against your approval…")
    #expect(progress.status.stringValue == "Verifying prepared packages against your approval…")
    #expect(progress.log.string.contains("Downloading jq: 50%"))
    progress.completePackages(32)
    #expect(progress.count.stringValue == "32 of 64 requested packages completed")
    #expect(wizard.window.attachedSheet == nil)
    wizard.disconnected("Connection lost")
    #expect(progress.activity.isHidden)
    #expect(progress.superview == nil)
    wizard.reportMigrationProgress("Stale update")
    #expect(!progress.log.string.contains("Stale update"))
    if let alert = wizard.window.attachedSheet { wizard.window.endSheet(alert) }
}

@Test @MainActor func onboardingSettingsDraftPreservesRevisionAndExplainsEachChoice() {
    _ = NSApplication.shared
    let revision = UUID()
    let view = OnboardingSettingsView(current: .init(syncEnabled: false, accessibleAfterFirstUnlock: false, revision: revision), delegate: false)
    #expect(view.sync.state == .off)
    #expect(view.unlocked.state == .off)
    #expect(view.ecosystem.state == .off)
    view.sync.state = .on
    #expect(view.configuration == KeychainDefaults(syncEnabled: true, accessibleAfterFirstUnlock: false, revision: revision))
    #expect(view.arrangedSubviews.compactMap { $0 as? NSTextField }.count == 3)
}

@Test @MainActor func onboardingSettingsRestoresOldStepAndRequiresSuccessfulSave() throws {
    _ = NSApplication.shared
    let suite = "onboarding-settings-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("ecosystems", forKey: "onboardingStep")
    defaults.set(false, forKey: "preferEcosystemPackageManagers")
    let progress = OnboardingProgress(defaults: defaults)
    #expect(progress.step == .keychain)
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    let footer = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
    let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
    let configure = try #require(buttons.first { $0.title == "Configure…" })
    #expect(!configure.isHidden)
    let next = try #require(buttons.first { $0.title == "Use IrnBru Defaults" })
    next.performClick(nil)
    #expect(progress.step == .keychain)
    #expect(!defaults.bool(forKey: "preferEcosystemPackageManagers"))
    #expect(next.isEnabled)
    let error = try #require(wizard.window.attachedSheet)
    wizard.window.endSheet(error)
}
