import AppKit
import Foundation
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
    #expect(OnboardingProgress.steps(hasTools: false) == [.welcome, .helper, .keychain, .ecosystems, .homebrew, .finish])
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
    let footer = try #require(wizard.window.contentView?.subviews.compactMap { $0 as? NSStackView }.first)
    let buttons = footer.arrangedSubviews.compactMap { $0 as? NSButton }
    let next = try #require(buttons.first { $0.title == "Continue" })
    let back = try #require(buttons.first { $0.title == "Back" })
    next.performClick(nil)
    #expect(progress.step == .helper)
    back.performClick(nil)
    #expect(progress.step == .welcome)
    for _ in 0..<5 { next.performClick(nil) }
    #expect(progress.step == .finish)
    #expect(progress.shouldPresent)
    next.performClick(nil)
    #expect(finished)
    #expect(!progress.shouldPresent)
    defaults.set(false, forKey: "onboardingDismissed")
    let dismiss = try #require(buttons.first { $0.title == "Dismiss Setup" })
    dismiss.performClick(nil)
    #expect(!progress.shouldPresent)
}

@Test @MainActor func onboardingHelperSwitchTracksRegistrationAndDispatchesBothDirections() throws {
    _ = NSApplication.shared
    let suite = "onboarding-helper-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    OnboardingProgress(defaults: defaults).step = .helper
    var enabled = 0, disabled = 0, refreshed = 0
    let wizard = Onboarding(peer: { nil }, enableHelper: { enabled += 1 }, reconnect: { refreshed += 1 },
                            disableHelper: { disabled += 1 }, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    wizard.updateHelperControls(status: .notRegistered)
    #expect(wizard.helperSwitch.state == .off)
    wizard.helperSwitch.state = .on
    wizard.helperSwitch.sendAction(wizard.helperSwitch.action, to: wizard.helperSwitch.target)
    #expect(enabled == 1)
    wizard.updateHelperControls(status: .requiresApproval)
    #expect(wizard.helperSwitch.state == .off)
    wizard.updateHelperControls(status: .enabled)
    #expect(wizard.helperSwitch.state == .on)
    wizard.helperSwitch.state = .off
    wizard.helperSwitch.sendAction(wizard.helperSwitch.action, to: wizard.helperSwitch.target)
    #expect(disabled == 1)
    wizard.setHelperBusy(true)
    #expect(!wizard.helperSwitch.isEnabled)
    wizard.setHelperBusy(false)
    #expect(wizard.helperSwitch.isEnabled)
    let root = try #require(wizard.window.contentView)
    root.layoutSubtreeIfNeeded()
    let refresh = try #require(root.subviews.compactMap { $0 as? NSButton }.first)
    #expect(!refresh.isHidden)
    #expect(refresh.imagePosition == .imageOnly)
    #expect(abs(refresh.frame.maxX - (root.bounds.maxX - 28)) < 1)
    refresh.performClick(nil)
    #expect(refreshed == 1)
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
func onboardingMigrationCountIncludesFullPackageDetails(count: Int) throws {
    _ = NSApplication.shared
    let suite = "onboarding-count-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    OnboardingProgress(defaults: defaults).step = .homebrew
    let names = (0..<count).map { "package-\($0)" }
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: names, notes: ["custom: migrate manually."]), finished: {})
    #expect(wizard.migrate.title == "Migrate \(count) \(count == 1 ? "package" : "packages")")
    #expect(wizard.migrate.isEnabled == (count > 0))
    let lines = wizard.packageDetailsText.components(separatedBy: "\n")
    #expect(lines.filter { $0.hasPrefix("package-") } == names)
    #expect(lines.contains("custom: migrate manually."))
    wizard.window.contentView?.layoutSubtreeIfNeeded()
    #expect(wizard.window.contentView!.frame.height < 450)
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
