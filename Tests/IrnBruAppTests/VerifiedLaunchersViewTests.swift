import AppKitTestSupport
import IrnBruUI
import AppKit
import CProcessInfo
import Testing
@testable import IrnBruApp
@testable import IrnBruAuthorization

@Test @MainActor func launcherRowsShowIconsAndIndependentInlineControls() throws {
    startTestApplication()
    let page = VerifiedLaunchersView { nil }
    #expect(page.toolbarItems.map(\.label) == ["Refresh Launchers", "Add Launcher", "Save Changes"])
    let add = try #require(page.toolbarItems.compactMap { $0 as? NSMenuToolbarItem }.first)
    #expect(!add.showsIndicator)
    #expect(add.menu.items.first?.isHidden == true)
    let items = add.menu.items.dropFirst().filter { !$0.isHidden }
    #expect(items.dropLast(2).map(\.title) == ["ChatGPT / Codex", "Claude / Claude Code", "herdr", "Rex"])
    #expect(items.compactMap { ($0.representedObject as? VerifiedLaunchersView.Preset)?.name }
            == ["ChatGPT", "Claude", "herdr", "Rex"])
    #expect(items.dropLast().last?.isSeparatorItem == true)
    #expect(items.last?.title == "Choose Application or Executable…")
    var snapshot = LauncherSettingsSnapshot(settings: LauncherSettings(), known: [:], legacyDetached: [])
    for name in ["Safari", "Terminal"] {
        let path = try #require(NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple." + name)?.path)
        let id = "identifier \"com.apple.\(name)\""
        var prefs = LauncherPreferences(name: name, path: path)
        if name == "Safari" {
            let nested = "Contents/Frameworks/Example.framework/Helpers/Agent.app/Contents/MacOS/agent"
            prefs.parentSigner = HelperSigner(identifier: "parent", team: "TESTTEAM")
            prefs.helpers = ["Contents/MacOS/Example Helper": "example", nested: "agent"]
            prefs.helperSigners = ["Contents/MacOS/Example Helper": HelperSigner(identifier: "example", team: "TESTTEAM"), nested: HelperSigner(identifier: "agent", team: "OTHERTEAM")]
        }
        snapshot.settings.launchers[id] = prefs
    }
    page.present(snapshot)
    let list = try #require(page.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
    let content = try #require(window.contentView)
    content.addSubview(page.view); page.view.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([
        page.view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
        page.view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        page.view.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
    ])
    content.layoutSubtreeIfNeeded()
    let intro = try #require(page.view.arrangedSubviews.first as? NSGridView)
    let left = try #require(intro.cell(atColumnIndex: 0, rowIndex: 0).contentView as? NSTextField)
    let right = try #require(intro.cell(atColumnIndex: 1, rowIndex: 0).contentView as? NSTextField)
    #expect(left.frame.maxX < right.frame.minX)
    #expect(abs(left.frame.width - right.frame.width) < 1)
    #expect(right.font?.pointSize == NSFont.systemFontSize(for: .small))
    func buttons(_ view: NSView) -> [NSButton] {
        view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap(buttons)
    }
    #expect(list.arrangedSubviews.count == 2)
    for row in list.arrangedSubviews {
        let icon = try #require(row.subviews.compactMap { $0 as? NSImageView }.first)
        #expect(icon.image != nil)
        #expect(row.frame.width == list.frame.width)
        #expect(row.frame.height >= icon.frame.height)
        #expect(buttons(row).contains { $0.title.hasPrefix("Nested helpers") })
    }
    let first = list.arrangedSubviews[0], second = list.arrangedSubviews[1]
    func fields(_ view: NSView) -> [NSTextField] {
        view.subviews.compactMap { $0 as? NSTextField } + view.subviews.flatMap(fields)
    }
    let safari = try #require(snapshot.settings.launchers["identifier \"com.apple.Safari\""]?.path)
    #expect(fields(first).contains { $0.stringValue == safari && $0.isSelectable })
    let helpers = try #require(buttons(first).first { $0.title.hasPrefix("Nested helpers") })
    #expect(helpers.title == "Nested helpers (2)")
    #expect(fields(first).contains { $0.stringValue == safari + "/Contents/MacOS/Example Helper" && $0.isSelectable })
    let labels = fields(first).map(\.stringValue)
    #expect(labels.filter { $0.contains("TESTTEAM") }.count == 1)
    #expect(labels.contains("example"))
    #expect(labels.contains { $0.contains("agent") && $0.contains("OTHERTEAM") })
    #expect(labels.filter { ["Example.framework", "Agent.app"].contains($0) } == ["Example.framework", "Agent.app"])
    #expect(labels.contains("agent"))
    #expect(buttons(first).contains { $0.title == "Add Helper…" })
    let save = try #require(page.toolbarItems.last)
    #expect(!save.isEnabled)
    #expect(!buttons(page.view).contains { $0.title.localizedCaseInsensitiveContains("library validation") })
    page.present(snapshot)
    let other = try #require(buttons(second).first { $0.title == "Allow detached processes" })
    other.clickForTest()
    #expect(save.isEnabled)
    let pending = try #require(page.pendingSettings)
    #expect(pending.launchers["identifier \"com.apple.Terminal\""]?.detached == true)
    #expect(!buttons(page.view).contains { $0.title == "Save Changes" })
    snapshot.settings = pending
    page.present(snapshot)
    #expect(!save.isEnabled)
    if let path = ProcessInfo.processInfo.environment["IRNBRU_LAUNCHER_PREVIEW"] {
        content.wantsLayer = true; content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        content.layoutSubtreeIfNeeded()
        let image = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    page.invalidate()
    #expect(list.arrangedSubviews.isEmpty)
}

@Test @MainActor func executionControlAddsRecentLaunchersToTheCurrentGate() throws {
    startTestApplication()
    let id = "example.launcher"
    let recent = "recentVerifiedLauncherIDs"
    let defaults = UserDefaults.standard
    let saved = defaults.object(forKey: recent)
    defer { defaults.set(saved, forKey: recent) }
    defaults.set([id], forKey: recent)
    var settings = LauncherSettings()
    var prefs = LauncherPreferences(name: "Example", path: "/Applications/Example.app")
    prefs.listedTools = ["gh"]
    prefs.detached = true
    prefs.allowLibraryValidationDisabled = true
    prefs.helpers = ["Contents/MacOS/helper": "signed-helper"]
    settings.launchers[id] = prefs
    let snapshot = LauncherSettingsSnapshot(settings: settings, known: [:], legacyDetached: [])
    for gate in ["gh", "aws", "gpg", "ssh-agent/example"] {
        let control = GitHubView(tool: gate) { nil }
        #expect(control.view.arrangedSubviews.contains { $0.accessibilityLabel() == "Add Verified Launcher" })
        control.stopRefreshing()
        let page = VerifiedLaunchersView { nil }
        page.present(snapshot)
        let toolbar = try #require(page.toolbarItems.compactMap { $0 as? NSMenuToolbarItem }.first)
        #expect(toolbar.menu.items.first(where: { !$0.isHidden })?.title == "Recent Launchers")
        let item = try #require(toolbar.menu.items.first { $0.representedObject as? String == id })
        var next = snapshot.settings
        next.addReference(try #require(item.representedObject as? String), to: gate)
        let draft = try #require(next.launchers[id])
        var expected = prefs
        expected.listedTools = Set(["gh", gate])
        #expect(draft == expected)
    }
}

@Test @MainActor func chatGPTPresetEndorsesOnlyCodexAndAperitif() throws {
    let codex = "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
    let helpers = "Contents/Frameworks/Codex Framework.framework/Versions/123/Helpers/"
    let aperitif = helpers + "Codex (Aperitif).app/Contents/MacOS/Codex (Aperitif)"
    let gpu = helpers + "Codex (Aperitif GPU).app/Contents/MacOS/Codex (Aperitif GPU)"
    let helperSigner = HelperSigner(identifier: "com.openai.codex.helper", team: "2DC432GLL2", executableName: "Codex (Aperitif)")
    var gpuSigner = helperSigner
    gpuSigner.executableName = "Codex (Aperitif GPU)"
    var scan = LauncherPreferences(name: "ChatGPT", path: "/Applications/ChatGPT.app")
    scan.parentSigner = HelperSigner(identifier: "com.openai.codex", team: "2DC432GLL2")
    scan.helpers = [codex: "cli", aperitif: "helper", gpu: "gpu", "other": "other"]
    scan.helperSigners = [codex: HelperSigner(identifier: "codex", team: "2DC432GLL2"),
                          aperitif: helperSigner, gpu: gpuSigner,
                          "other": HelperSigner(identifier: "codex", team: "OTHER")]
    scan.scannedExceptions = [aperitif: .hardenedWithLibraryValidationDisabled]
    let preset = VerifiedLaunchersView.presetDefaults("ChatGPT", from: scan).forStorage()
    let selected = try #require(preset.selectedHelpers)
    #expect(Set(selected.keys) == ["cli", "helper"])
    #expect(selected["helper"]?.approvedException == .hardenedWithLibraryValidationDisabled)
    #expect(selected["cli"]?.approvedException == nil)
    #expect(preset.allowLibraryValidationDisabled != true)
    scan.scannedExceptions?[aperitif] = .hardenedRuntimeMissing
    #expect(VerifiedLaunchersView.presetDefaults("ChatGPT", from: scan).selectedHelpers?["helper"] == nil)
}

@Test @MainActor func rexPresetEndorsesOnlyTheSignedServer() {
    var scan = LauncherPreferences(name: "Rex", path: "/Applications/Rex.app")
    scan.bundleIdentifier = "com.superlogical.rex"
    scan.parentSigner = HelperSigner(identifier: "com.superlogical.rex", team: "AG92C3PT77")
    let server = HelperSigner(identifier: "com.superlogical.rex.server", team: "AG92C3PT77", executableName: "rex")
    var other = server
    other.team = "OTHER"
    scan.helpers = ["Contents/Helpers/rex": "server", "other/rex": "other"]
    scan.helperSigners = ["Contents/Helpers/rex": server, "other/rex": other]
    let preset = VerifiedLaunchersView.presetDefaults("Rex", from: scan).forStorage()
    #expect(preset.selectedHelpers?.count == 1)
    #expect(preset.selectedHelpers?["server"]?.allowOutsideBundle == true)
    #expect(preset.selectedHelpers?["server"]?.approvedException == nil)
    scan.parentSigner?.team = "OTHER"
    #expect(!VerifiedLaunchersView.isRex(scan))
    #expect(VerifiedLaunchersView.presetDefaults("Rex", from: scan).selectedHelpers == nil)
}

@Test @MainActor func detachedPresetsRespectSubsequentEdits() throws {
    startTestApplication()
    var rex = LauncherPreferences(name: "Rex", path: "/Applications/Rex.app")
    rex.bundleIdentifier = "com.superlogical.rex"
    rex.parentSigner = HelperSigner(identifier: "com.superlogical.rex", team: "AG92C3PT77")
    for scan in [rex, LauncherPreferences(name: "herdr", path: "/opt/bru/bin/herdr")] {
        let preset = VerifiedLaunchersView.presetDefaults(scan.name, from: scan).forStorage()
        #expect(preset.detached == true)
        let row = LauncherSettingsRow(id: scan.name, preferences: .init(name: scan.name, path: ""),
                                      references: ["gh"], legacy: false, observedPath: nil)
        row.show(scan, preset: scan.name)
        #expect(row.storageDraft.detached == true)
        func checkbox(in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == "Allow detached processes" { return button }
            return view.subviews.lazy.compactMap { checkbox(in: $0) }.first
        }
        let toggle = try #require(checkbox(in: row))
        #expect(toggle.state == .on)
        toggle.clickForTest()
        row.show(scan)
        #expect(row.storageDraft.detached == false)
    }
}

@Test @MainActor func installedLauncherPresetsRecognizeLiveHelpers() async throws {
    for (name, variable) in [("Rex", "IRNBRU_TEST_REX_PID"), ("ChatGPT", "IRNBRU_TEST_APERITIF_PID")] {
        guard let value = ProcessInfo.processInfo.environment[variable] else { continue }
        let execution = try ProcessExecution.capture(try #require(Int32(value)))
        let url = URL(fileURLWithPath: "/Applications/\(name).app")
        let scan = try await VerifiedLaunchersView.scanLauncher(url, preset: name)
        var settings = LauncherSettings()
        settings.launchers[scan.requirement] = VerifiedLaunchersView.presetDefaults(name, from: scan.preferences).forStorage()
        #expect(try verifiedLaunchers(execution, settings: settings).first?.requirement == scan.requirement, "\(name)")
    }
}

@Test @MainActor func launcherSettingsHaveNoInterpreterExceptions() throws {
    startTestApplication()
    let page = VerifiedLaunchersView { nil }
    var settings = LauncherSettings()
    var chatGPT = LauncherPreferences(name: "ChatGPT", path: "")
    chatGPT.parentSigner = HelperSigner(identifier: "com.openai.chat", team: "2DC432GLL2")
    settings.launchers["chatgpt"] = chatGPT
    settings.launchers["other"] = LauncherPreferences(name: "Other", path: "")
    page.present(LauncherSettingsSnapshot(settings: settings, known: [:], legacyDetached: []))

    func buttons(_ view: NSView) -> [NSButton] {
        view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap(buttons)
    }
    let titles = buttons(page.view).map(\.title)
    #expect(!titles.contains("Allow shell-like intermediaries"))
    #expect(!titles.contains("Allow /usr/bin/python3 as an intermediary"))
    #expect(page.pendingSettings == nil)
}

@Test @MainActor func claudePresetIncludesExternalCodeUntilUnchecked() throws {
    startTestApplication()
    var scan = LauncherPreferences(name: "Claude", path: "/Applications/Claude.app")
    scan.bundleIdentifier = "com.anthropic.claudefordesktop"
    scan.parentSigner = HelperSigner(identifier: "com.anthropic.claudefordesktop", team: "Q6L2SF6YDW")
    let fresh = LauncherPreferences(name: "Claude", path: "")
    let row = LauncherSettingsRow(id: "desktop", preferences: fresh, references: ["gh"], legacy: false, observedPath: nil)
    row.show(scan, preset: "Claude")
    func checkbox(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == "Include Claude Code" { return button }
        return view.subviews.lazy.compactMap { checkbox(in: $0) }.first
    }
    let toggle = try #require(checkbox(in: row))
    #expect(!toggle.isHidden && toggle.state == .on)
    let gatePreset = VerifiedLaunchersView.presetDefaults("Claude", from: scan).forStorage()
    #expect(row.storageDraft.selectedHelpers == gatePreset.selectedHelpers)
    #expect(gatePreset.selectedHelpers?[ClaudeCodeHelper.key]?.allowOutsideBundle == true)
    #expect(gatePreset.selectedHelpers?[ClaudeCodeHelper.key]?.approvedException == .hardenedWithLibraryValidationDisabled)
    toggle.clickForTest()
    let saved = row.storageDraft
    #expect(saved.selectedHelpers?.isEmpty == true)
    let reopened = LauncherSettingsRow(id: "desktop", preferences: saved, references: ["gh"], legacy: false, observedPath: nil)
    reopened.show(scan)
    let restored = try #require(checkbox(in: reopened))
    #expect(restored.state == .off && !reopened.hasEdits)
    restored.clickForTest()
    #expect(reopened.storageDraft.selectedHelpers == gatePreset.selectedHelpers)
}

@Test @MainActor func manuallyChosenClaudeCodeChecksSignerAndUsesIndependentPermissions() async throws {
    var scanned = LauncherPreferences(name: "claude", path: "/download/claude.app")
    scanned.helpers = ["nested": "requirement"]
    for (id, team, expected) in [("com.anthropic.claude-code", "Q6L2SF6YDW", true),
                                 ("com.anthropic.claude-code", "OTHER", false),
                                 ("com.anthropic.claudefordesktop", "Q6L2SF6YDW", false)] {
        scanned.parentSigner = HelperSigner(identifier: id, team: team)
        #expect(VerifiedLaunchersView.isClaudeCode(scanned.parentSigner) == expected)
        let defaults = VerifiedLaunchersView.presetDefaults(nil, from: scanned)
        #expect((defaults.allowLibraryValidationDisabled == true) == expected)
        #expect(defaults.helpers.isEmpty)
        if expected { #expect(defaults.name == "Claude Code") }
    }
    if let path = ProcessInfo.processInfo.environment["IRNBRU_TEST_CLAUDE_CODE"] {
        let url = URL(fileURLWithPath: path)
        let scan = try await VerifiedLaunchersView.scanLauncher(url, preset: nil)
        #expect(VerifiedLaunchersView.isClaudeCode(scan.preferences.parentSigner))
        #expect(scan.requirement == ClaudeCodeHelper.key)

        // Spawn directly, suspended before main, so no Claude Desktop ancestor or session is involved.
        let desktopURL = try #require(VerifiedLaunchersView.presetURL("Claude"))
        let desktop = try await VerifiedLaunchersView.scanLauncher(desktopURL, preset: "Claude")
        var settings = LauncherSettings()
        settings.launchers[desktop.requirement] = VerifiedLaunchersView.presetDefaults("Claude", from: desktop.preferences).forStorage()
        let exe = url.appendingPathComponent("Contents/MacOS/claude").path
        let argv = [strdup(exe), nil], envp: [UnsafeMutablePointer<CChar>?] = [nil]
        defer { free(argv[0]) }
        var child: pid_t = 0
        try #require(av_spawn_script(exe, argv, envp, -1, &child) == 0)
        defer { kill(child, SIGKILL); waitpid(child, nil, 0) }
        let execution = try ProcessExecution.capture(child)
        #expect(try verifiedLaunchers(execution, settings: settings).first?.requirement == desktop.requirement)
        settings.launchers[desktop.requirement]?.selectedHelpers = [:]
        #expect(try verifiedLaunchers(execution, settings: settings).first?.requirement == scan.requirement)
    }
}

@Test @MainActor func verifiedLaunchersDropForkAfterItsLastSigningAssignmentIsRemoved() throws {
    startTestApplication()
    let page = VerifiedLaunchersView { nil }
    var settings = LauncherSettings()
    settings.launchers["current"] = LauncherPreferences(name: "Fork", path: "/Applications/Fork.app")
    var old = LauncherPreferences(name: "com.DanPristupov.Fork", path: "")
    old.listedTools = []
    old.automaticSigningSlot = 1
    settings.launchers["old"] = old
    var snapshot = LauncherSettingsSnapshot(settings: settings, known: [:], legacyDetached: [])
    snapshot.gateNamesByLauncher = ["current": ["GitHub CLI"]]
    page.present(snapshot)
    let list = try #require(page.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
    #expect(list.arrangedSubviews.count == 2)
    snapshot.settings.launchers["old"]?.automaticSigningSlot = nil
    page.present(snapshot)
    #expect(list.arrangedSubviews.count == 1)
    snapshot.settings.launchers["old"]?.listedTools = ["gpg", "ssh-agent/removed"]
    page.present(snapshot)
    #expect(list.arrangedSubviews.count == 1)
    snapshot.gateNamesByLauncher?["old"] = ["SSH Agent (work)"]
    snapshot.known["old"] = old.name
    page.present(snapshot)
    #expect(list.arrangedSubviews.count == 2)
}

@Test @MainActor func scanningShowsOnlyEndorsedHelpersWithDescriptiveExceptionText() throws {
    startTestApplication()
    let app = "/Applications/Example.app"
    var scan = LauncherPreferences(name: "Example", path: app)
    let used = "Contents/Helpers/Agent", unused = "Contents/Helpers/Other"
    scan.parentSigner = HelperSigner(identifier: "app", team: "TEAM")
    scan.helpers = [used: "agent", unused: "other"]
    scan.scannedExceptions = [used: .hardenedRuntimeMissing, unused: .hardenedWithLibraryValidationDisabled]
    var saved = LauncherPreferences(name: scan.name, path: "")
    saved.parentSigner = scan.parentSigner
    saved.selectedHelpers = ["agent": SelectedLauncherHelper(name: "Agent", signer: nil)]
    let row = LauncherSettingsRow(id: "app", preferences: saved, references: ["GitHub CLI"], legacy: false, observedPath: nil)
    row.show(scan)
    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    let children = descendants(row)
    let labels = children.compactMap { $0 as? NSTextField }
    #expect(labels.contains { $0.stringValue == "Agent" })
    #expect(!labels.contains { $0.stringValue.contains("Other") })
    #expect(labels.contains { $0.stringValue == LauncherRuntimeProtection.hardenedRuntimeMissing.exposureDescription && $0.textColor == .reviewWarning })
    #expect(!labels.contains { $0.stringValue.contains("Approval required") })
    #expect(row.storageDraft == saved)
    let remove = try #require(children.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "agent" })
    remove.clickForTest()
    #expect(row.storageDraft.selectedHelpers?.isEmpty == true)
}

@Test @MainActor func unassignedLauncherCanBeEnrolledOrRemovedWithoutGrantingGitHubAccess() throws {
    startTestApplication()
    let page = VerifiedLaunchersView { nil }
    var settings = LauncherSettings()
    settings.launchers["editor"] = LauncherPreferences(name: "Editor", path: "/Editor")
    var snapshot = LauncherSettingsSnapshot(settings: settings, known: [:], legacyDetached: [])
    snapshot.gateNamesByLauncher = [:]
    page.present(snapshot)
    #expect(settings.launchers["editor"]?.toolReferences.isEmpty == true)
    let menu = try #require(page.toolbarItems.compactMap { $0 as? NSMenuToolbarItem }.first?.menu)
    #expect(menu.items.contains { $0.representedObject as? String == "editor" })
    func buttons(_ view: NSView) -> [NSButton] {
        view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap(buttons)
    }
    let remove = try #require(buttons(page.view).first { $0.title == "Remove on save" })
    remove.clickForTest()
    let pending = try #require(page.pendingSettings)
    #expect(pending.launchers.isEmpty)
}

@Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/bru/bin/herdr")))
@MainActor func herdrPresetAcceptsInstalledExecutable() async throws {
    let bin = URL(fileURLWithPath: "/opt/bru/bin/herdr")
    let scan = try await VerifiedLaunchersView.scanLauncher(bin, preset: "herdr")
    #expect(scan.preferences.path == bin.resolvingSymlinksInPath().path)
    #expect(scan.preferences.parentSigner == nil)
    #expect(LauncherSettings.defaultIntermediaries(for: scan.requirement)?.count == 1)
}

@Test @MainActor func terminalZshDefaultIsVisibleAndStaysRevokedAfterRescan() async throws {
    startTestApplication()
    let installed = ["/System/Applications/Utilities/Terminal.app", "/Applications/Rex.app",
                     "/Applications/iTerm.app", "/Applications/Ghostty.app"]
    let extra = ProcessInfo.processInfo.environment["IRNBRU_TEST_TERMINALS"]?.components(separatedBy: ":") ?? []
    for path in installed.filter({ FileManager.default.fileExists(atPath: $0) }) + extra {
        let scan = try await LauncherScan.inspect(URL(fileURLWithPath: path))
        let row = LauncherSettingsRow(id: scan.requirement, preferences: .init(name: scan.preferences.name, path: ""),
                                      references: [], legacy: false, observedPath: nil)
        row.show(scan.preferences, preset: path.hasSuffix("/Rex.app") ? "Rex" : nil, adding: true)
        let allowed = try #require(row.storageDraft.allowedIntermediaries, "Missing zsh default for \(path)")
        #expect(allowed.map(\.label) == ["Signed · com.apple.zsh"])
        func buttons(_ view: NSView) -> [NSButton] {
            view.subviews.compactMap { $0 as? NSButton } + view.subviews.flatMap(buttons)
        }
        let revoke = try #require(buttons(row).first { $0.identifier?.rawValue == allowed.first?.key })
        revoke.clickForTest()
        row.show(scan.preferences)
        #expect(row.storageDraft.allowedIntermediaries == nil)
    }
}

@Test @MainActor func revokeOneIntermediaryPreservesOtherRules() throws {
    startTestApplication()
    var prefs = LauncherPreferences(name: "Agent", path: "")
    let signed = IntermediaryIdentity.signed(requirement: "zsh", identifier: "com.apple.zsh", runtime: .hardened)
    prefs.allowedIntermediaries = [signed, .protectedPath("/opt/bru/bin/bash")]
    prefs.detached = false
    let row = LauncherSettingsRow(id: "agent", preferences: prefs, references: [], legacy: false, observedPath: nil)
    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    let button = try #require(descendants(row).compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == signed.key })
    #expect(!row.hasEdits)
    button.clickForTest()
    prefs.allowedIntermediaries = [.protectedPath("/opt/bru/bin/bash")]
    #expect(row.hasEdits)
    #expect(row.storageDraft == prefs)
}
