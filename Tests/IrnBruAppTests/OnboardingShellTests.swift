import AppKitTestSupport
import AppKit
import SwiftUI
import Testing
@testable import IrnBruApp

private struct ShellFixture {
    let home: URL
    var rc: URL { home.appendingPathComponent(".zshrc") }
    var shell: OnboardingShell {
        OnboardingShell(executable: "/bin/zsh", home: home, environment: ["PATH": "/opt/bru/bin", "TERM": "dumb"],
                        bru: home.appendingPathComponent("bru").path)
    }

    init() throws {
        let root = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(root) }
        home = URL(fileURLWithPath: String(cString: root)).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        // The probe must resolve the fixture without ever invoking it.
        try FileManager.default.createSymbolicLink(atPath: shell.bru, withDestinationPath: "/usr/bin/false")
        try "echo welcome\nexport PATH=/usr/bin:/bin".write(to: rc, atomically: false, encoding: .utf8)
        // Stand in for the installed bru, even on a build machine without /opt/bru.
        try #"[[ $PATH == /opt/bru/bin:* ]] && export PATH="$HOME:$PATH""#
            .write(to: home.appendingPathComponent(".zlogin"), atomically: false, encoding: .utf8)
    }

    func clean() { try? FileManager.default.removeItem(at: home) }
}

@Test @MainActor func onboardingShellRepairRequiresConsentAndRechecksBeforeShowingShortCommand() async throws {
    startTestApplication()
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    let original = try Data(contentsOf: fixture.rc)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    OnboardingProgress(defaults: defaults).step = .finish
    for skip in [true, false] {
        let wizard = Onboarding(peer: { nil }, install: { _, _ in }, enableHelper: {}, shell: fixture.shell,
                                defaults: defaults, discovery: .init(tools: [], formulae: [], notes: []), finished: {})
        wizard.updateHelperControls(status: .enabled, setupComplete: true)
        let root = try #require(wizard.window.contentView)
        let host = try #require(root.subviews.compactMap { $0 as? NSHostingView<OnboardingTour> }.first)
        let model = host.rootView.model
        let buttons = root.subviews.compactMap { $0 as? NSStackView }.flatMap { $0.arrangedSubviews.compactMap { $0 as? NSButton } }
        for _ in 0..<200 where model.shell == .checking { try await Task.sleep(for: .milliseconds(20)) }
        guard case .offer(let edit) = model.shell else { Issue.record("Expected an edit, got \(model.shell)"); return }
        #expect(edit.path == ".zshrc")
        #expect(try Data(contentsOf: fixture.rc) == original)
        let update = try #require(buttons.first { $0.title == "Update .zshrc" })
        #expect(update.keyEquivalent.isEmpty)
        let button = try #require(buttons.first { $0.title == (skip ? "Skip" : "Update .zshrc") && !$0.isHidden })
        button.clickForTest()
        for _ in 0..<200 where model.shell == .updating { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.shell.command == (skip ? "/opt/bru/bin/bru doctor" : "bru doctor"))
        #expect(update.title == "Finish")
        let expected = skip ? original : original + Data("\n# IrnBru\n\(edit.line)\n".utf8)
        #expect(try Data(contentsOf: fixture.rc) == expected)
    }
}

@Test func onboardingShellRefusesStaleAndLinkedFiles() async throws {
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    guard case .offer(let edit) = await fixture.shell.check() else { Issue.record("Expected a repair"); return }
    let changed = "export PATH=/bin\n"
    try changed.write(to: fixture.rc, atomically: true, encoding: .utf8)
    #expect(await edit.apply() == false)
    let target = fixture.home.appendingPathComponent("dotfiles")
    try FileManager.default.moveItem(at: fixture.rc, to: target)
    try FileManager.default.createSymbolicLink(at: fixture.rc, withDestinationURL: target)
    #expect(await fixture.shell.check() == .fallback)
    #expect(try String(contentsOf: target, encoding: .utf8) == changed)
}

@Test func onboardingShellFallsBackAfterTimeoutOrIneffectiveRepair() async throws {
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    try "export PATH=/bin".write(to: fixture.home.appendingPathComponent(".zlogin"), atomically: false, encoding: .utf8)
    guard case .offer(let edit) = await fixture.shell.check() else { Issue.record("Expected a repair"); return }
    #expect(await edit.apply())
    #expect(await fixture.shell.check() == .fallback)
    #expect(await edit.apply() == false)
    try "while true; do :; done".write(to: fixture.rc, atomically: true, encoding: .utf8)
    var shell = fixture.shell
    shell.timeout = .milliseconds(150)
    #expect(await shell.check() == .fallback)
}

@Test func onboardingShellDoesNotShadowBashProfile() async throws {
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    try FileManager.default.moveItem(at: fixture.rc, to: fixture.home.appendingPathComponent(".profile"))
    let shell = OnboardingShell(executable: "/bin/bash", home: fixture.home, environment: [:], bru: fixture.shell.bru)
    guard case .offer(let edit) = await shell.check() else { Issue.record("Expected a repair"); return }
    #expect(edit.path == ".profile")
    #expect(await edit.apply())
    #expect(!FileManager.default.fileExists(atPath: fixture.home.appendingPathComponent(".bash_profile").path))
}

@Test func onboardingShellCreatesMissingStartupFileOnlyAfterApproval() async throws {
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    try FileManager.default.moveItem(at: fixture.rc, to: fixture.home.appendingPathComponent(".zprofile"))
    guard case .offer(let edit) = await fixture.shell.check() else { Issue.record("Expected a repair"); return }
    #expect(!FileManager.default.fileExists(atPath: fixture.rc.path))
    #expect(await edit.apply())
    #expect(await fixture.shell.check() == .ready)
    #expect(await edit.apply() == false)
}

@Test func onboardingShellChecksResolutionEvenIfAnotherBruIsOnPath() async throws {
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    let bin = fixture.home.appendingPathComponent("other")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("bru").path, withDestinationPath: "/usr/bin/true")
    try #"export PATH="$HOME/other:/bin""#.write(to: fixture.rc, atomically: false, encoding: .utf8)
    guard case .offer = await fixture.shell.check() else { Issue.record("Unexpected bru should not pass"); return }
    try #"export PATH="$HOME:/bin""#.write(to: fixture.rc, atomically: false, encoding: .utf8)
    #expect(await fixture.shell.check() == .ready)
}

@Test(arguments: ["/opt/homebrew", "/custom/brew"])
func onboardingShellOffersRepairWhenHomebrewShadowsManagedTools(prefix: String) async throws {
    let fixture = try ShellFixture()
    defer { fixture.clean() }
    let config = """
    export HOMEBREW_PREFIX="\(prefix)"
    export PATH="$HOMEBREW_PREFIX/bin:$HOME:/bin"
    """
    try config.write(to: fixture.rc, atomically: false, encoding: .utf8)
    guard case .offer(let edit) = await fixture.shell.check() else {
        Issue.record("Finding bru alone should not hide a Homebrew conflict")
        return
    }
    #expect(edit.homebrewFirst)
    #expect(try String(contentsOf: fixture.rc, encoding: .utf8) == config)
    #expect(await edit.apply())
    #expect(await fixture.shell.check() == .ready)
}
