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
        let receipt = try JSONSerialization.data(withJSONObject: ["source": ["tap": tap]])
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
        #expect(wizard.window.contentView!.frame.width == 740)
        #expect(progress.step == step)
    }
    progress.step = .tools
    let wizard = Onboarding(peer: { nil }, enableHelper: {}, defaults: defaults,
                            discovery: .init(tools: [], formulae: [], notes: []), finished: {})
    #expect(progress.step == .finish)
    #expect(wizard.window.title == "Set up IrnBru")
}
