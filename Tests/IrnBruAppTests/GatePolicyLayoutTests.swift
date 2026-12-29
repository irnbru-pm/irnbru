import AppKitTestSupport
import AppKit
@testable import IrnBruApp
@testable import IrnBruAuthorization
import IrnBruUI
import Testing

@Test @MainActor func configureScriptGateCanOpenTheBlessedScriptsPage() {
    startTestApplication()
    let preference = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: preference)
    defer { UserDefaults.standard.set(saved, forKey: preference) }
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", []), ("Blessed Scripts", "scroll", []), ("General", "gearshape", [])
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.selectTool("scripts")
    #expect(window.title == "Blessed Scripts")
}

@Test(arguments: [GatePolicyTool.gh, .aws, .ssh])
@MainActor func launcherPolicyRowsFitTheExecutionCardWithoutNestedScrolling(tool: GatePolicyTool) throws {
    startTestApplication()
    let launcher = #"identifier "com.apple.finder" and certificate leaf[subject.OU] = Q6L2SF6YDW"#
    let policy = GateConfiguration(launchers: [
        launcher: LauncherRule(access: .readOnly, runtime: .hardened),
    ])
    var submitted: [GateEdit] = []
    let view = GatePolicyTable(tool: tool) { edits, _ in submitted = edits }
    var snapshot = ApprovalSnapshot(requests: [], credentials: [], policy: policy, error: nil)
    snapshot.launcherNames = [launcher: "com.apple.finder"]
    view.update(snapshot)
    let window = HoverTestWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = view
    window.setContentSize(NSSize(width: 520, height: 500))
    view.layoutSubtreeIfNeeded()

    #expect(abs(view.bounds.width - 520) < 1)
    #expect(!view.arrangedSubviews.contains { $0 is NSScrollView })
    let rows = try #require(view.arrangedSubviews.first { $0 is NSStackView } as? NSStackView)
    #expect(abs(rows.bounds.width - view.bounds.width) < 1)
    let header = try #require(rows.arrangedSubviews.first as? NSStackView)
    let columns = try #require(header.arrangedSubviews.last as? NSStackView)
    let lastColumn = try #require(columns.arrangedSubviews.last as? NSTextField)
    if tool == .gh || tool == .aws { #expect(lastColumn.stringValue == "Unknown") }
    #expect(lastColumn.bounds.width > 0)
    #expect(abs(lastColumn.frame.maxX - columns.bounds.maxX) <= 2)
    let policyRows = rows.arrangedSubviews.compactMap { $0 as? NSStackView }
    #expect(policyRows.count == 3)
    let launcherIdentity = try #require(policyRows[1].arrangedSubviews.first)
    let heading = try #require(launcherIdentity.subviews.first as? NSStackView)
    let launcherTitle = try #require(heading.arrangedSubviews[1] as? NSTextField)
    let subtitle = try #require(launcherIdentity.subviews.last as? NSTextField)
    #expect(launcherTitle.stringValue == "Finder")
    #expect(subtitle.stringValue == "com.apple.finder Q6L2SF6YDW")
    let text = subtitle.attributedStringValue
    let teamStart = try #require(text.string.range(of: "Q6L2SF6YDW"))
    #expect(text.attribute(.foregroundColor, at: NSRange(teamStart, in: text.string).location, effectiveRange: nil) as? NSColor == .tertiaryLabelColor)
    let actions = try #require(policyRows[1].subviews.compactMap { $0 as? NSStackView }.first { $0.arrangedSubviews.last is NSButton })
    let show = try #require(actions.arrangedSubviews.first as? NSButton)
    let remove = try #require(actions.arrangedSubviews.last as? NSButton)
    #expect(show.toolTip == "Show Finder in Verified Launchers")
    #expect(show.identifier?.rawValue == launcher)
    #expect(remove.toolTip == "Remove rule for Finder")
    #expect(remove.isHiddenOrHasHiddenAncestor)
    let titleFrame = launcherTitle.convert(launcherTitle.bounds, to: view)
    window.pointer = launcherTitle.convert(.zero as NSPoint, to: nil)
    view.mouseMoved(with: NSEvent())
    #expect(!remove.isHiddenOrHasHiddenAncestor)
    #expect(!show.isHiddenOrHasHiddenAncestor)
    view.layoutSubtreeIfNeeded()
    #expect(launcherTitle.convert(launcherTitle.bounds, to: view) == titleFrame)
    let controls = try #require(policyRows[1].arrangedSubviews.last as? NSStackView)
    let track = try #require(controls.arrangedSubviews.first)
    let buttonFrame = remove.convert(remove.bounds, to: view)
    let trackFrame = track.convert(track.bounds, to: view)
    #expect(show.convert(show.bounds, to: view).maxX < buttonFrame.minX)
    #expect(buttonFrame.maxX < trackFrame.minX)
    #expect(abs(buttonFrame.midY - trackFrame.midY) <= 1)
    #expect(remove.bezelStyle == .glass)
    #expect(!policyRows[1].arrangedSubviews.contains(remove))
    window.pointer = NSPoint(x: -1, y: -1)
    view.mouseExited(with: NSEvent())
    #expect(remove.isHiddenOrHasHiddenAncestor)
    let defaultIdentity = try #require(policyRows.last?.arrangedSubviews.first)
    let defaultHeading = try #require(defaultIdentity.subviews.first as? NSStackView)
    let defaultIcon = try #require(defaultHeading.arrangedSubviews.first as? NSImageView)
    #expect(defaultIcon.image != nil)
    let defaultTitle = try #require(defaultHeading.arrangedSubviews.last as? NSTextField)
    #expect(defaultTitle.stringValue == "Default Policy")
    #expect(abs(defaultTitle.convert(.zero as NSPoint, to: view).x - launcherTitle.convert(.zero as NSPoint, to: view).x) < 1)
    #expect(subtitle.lineBreakMode == .byWordWrapping)
    window.pointer = launcherTitle.convert(.zero as NSPoint, to: nil)
    view.mouseMoved(with: NSEvent())
    remove.clickForTest()
    let confirmation = try #require(window.attachedSheet)
    #expect(submitted.isEmpty)
    window.endSheet(confirmation, returnCode: .alertFirstButtonReturn)
    #expect(submitted.isEmpty)
}

@MainActor private final class HoverTestWindow: NSWindow {
    var pointer = NSPoint(x: -1, y: -1)
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    override var isKeyWindow: Bool { true }
}

@Test @MainActor func scrollingRevealsOnlyTheRuleUnderThePointer() throws {
    startTestApplication()
    let table = GatePolicyTable(tool: .ssh) { _, _ in }
    let rule = LauncherRule(access: .readOnly, runtime: .hardened)
    let policy = GateConfiguration(launchers: ["one": rule, "two": rule, "three": rule])
    table.update(ApprovalSnapshot(requests: [], credentials: [], policy: policy, error: nil))
    let window = HoverTestWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 120),
                                 styleMask: [.titled], backing: .buffered, defer: false)
    let scroll = NSScrollView(frame: window.contentView!.bounds)
    window.contentView = scroll
    table.frame.size = NSSize(width: 520, height: table.fittingSize.height)
    scroll.documentView = table
    table.layoutSubtreeIfNeeded()
    let rows = try #require(table.arrangedSubviews.first as? NSStackView)
    let buttons = rows.arrangedSubviews.flatMap { row in
        row.subviews.compactMap { $0 as? NSStackView }.filter { $0.arrangedSubviews.last is NSButton }
    }
    #expect(buttons.count == 3)
    let clip = scroll.contentView
    window.pointer = clip.convert(NSPoint(x: 50, y: clip.bounds.midY), to: nil)
    for button in buttons {
        let center = button.convert(button.bounds, to: table).midY
        clip.scroll(to: NSPoint(x: 0, y: center - clip.bounds.height / 2))
        #expect(buttons.filter { !$0.isHidden } == [button])
    }
}

@Test @MainActor func launcherShortcutRevealsItsEntryAfterLoading() throws {
    startTestApplication()
    let previous = UserDefaults.standard.object(forKey: "selectedNavigationPage")
    defer { UserDefaults.standard.set(previous, forKey: "selectedNavigationPage") }
    let id = "target"
    let table = GatePolicyTable(tool: .ssh) { _, _ in }
    table.update(ApprovalSnapshot(requests: [], credentials: [],
        policy: GateConfiguration(launchers: [id: LauncherRule(access: .readOnly, runtime: .hardened)]), error: nil))
    let page = VerifiedLaunchersView { nil }
    let navigation = ToolNavigation(pages: [("SSH Agent", "key", [table]), ("Verified Launchers", "checkmark.shield", [page.view])])
    navigation.revealLauncher = page.reveal
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 320),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.selectTool("ssh")
    window.setContentSize(NSSize(width: 900, height: 320))
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    window.contentView?.layoutSubtreeIfNeeded()

    func shortcut(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.toolTip?.hasSuffix("in Verified Launchers") == true { return button }
        return view.subviews.lazy.compactMap { shortcut(in: $0) }.first
    }
    let button = try #require(shortcut(in: table))
    button.clickForTest()
    #expect(window.title == "Verified Launchers")
    var snapshot = LauncherSettingsSnapshot(settings: LauncherSettings(), known: [:], legacyDetached: [])
    for key in ["first", "second", id] {
        snapshot.settings.launchers[key] = LauncherPreferences(name: key, path: "")
    }
    page.present(snapshot)
    let list = try #require(page.view.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
    let target = try #require(list.arrangedSubviews.compactMap { $0 as? LauncherSettingsRow }.first { $0.name == id })
    #expect(!target.visibleRect.isEmpty)
    #expect((window.firstResponder as? NSView)?.isDescendant(of: target) == true)
}

@Test(arguments: ["Example", "Example With A Long Name That Wraps Across Multiple Lines In This Column"])
@MainActor func toolbarToggleControlsLauncherIdentifiers(displayName: String) throws {
    startTestApplication()
    let defaults = UserDefaults.standard
    let previous = defaults.object(forKey: launcherIdentifiersPreference)
    let previousPage = defaults.object(forKey: "selectedNavigationPage")
    defer {
        defaults.set(previous, forKey: launcherIdentifiersPreference)
        defaults.set(previousPage, forKey: "selectedNavigationPage")
    }
    defaults.removeObject(forKey: launcherIdentifiersPreference)
    let launcher = #"identifier "com.example.app" and certificate leaf[subject.OU] = TEAM"#
    let table = GatePolicyTable(tool: .ssh) { _, _ in }
    let policy = GateConfiguration(launchers: [launcher: LauncherRule(access: .readOnly, runtime: .hardened)])
    var snapshot = ApprovalSnapshot(requests: [], credentials: [], policy: policy, error: nil)
    snapshot.launcherNames = [launcher: displayName]
    table.update(snapshot)
    let rows = try #require(table.arrangedSubviews.first as? NSStackView)
    let row = try #require(rows.arrangedSubviews[2] as? NSStackView)
    let identity = try #require(row.arrangedSubviews.first)
    let heading = try #require(identity.subviews.first as? NSStackView)
    let subtitle = try #require(identity.subviews.last as? NSTextField)
    let controls = try #require(row.arrangedSubviews.last as? NSStackView)
    let track = try #require(controls.arrangedSubviews.first)
    let navigation = ToolNavigation(pages: [("SSH Agent", "key", [table]), ("General", "gearshape", [])])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)
    navigation.selectTool("ssh")
    let toolbar = try #require(window.toolbar)
    let toggle = try #require(toolbar.items.first { $0.label == "Show Bundle and Team IDs" }?.view as? NSButton)
    window.contentView?.layoutSubtreeIfNeeded()
    let hiddenHeight = row.frame.height
    let barCenter = track.convert(track.bounds, to: row).midY
    for view in heading.arrangedSubviews.prefix(2) {
        #expect(abs(view.convert(view.bounds, to: row).midY - barCenter) <= 1)
    }
    if displayName != "Example" { #expect(heading.frame.height > 40) }
    #expect(toggle.state == .off)
    #expect(subtitle.isHidden)
    toggle.clickForTest()
    #expect(defaults.bool(forKey: launcherIdentifiersPreference))
    #expect(!subtitle.isHidden)
    window.contentView?.layoutSubtreeIfNeeded()
    #expect(abs(row.frame.height - hiddenHeight) <= 1)
    #expect(heading.convert(heading.bounds, to: row).midY != barCenter)
    navigation.selectGeneral()
    #expect(!toolbar.items.contains { $0.view === toggle })
    navigation.selectTool("ssh")
    #expect(toggle.state == .on)
    toggle.clickForTest()
    #expect(subtitle.isHidden)
}

@Test @MainActor func gateRowsRequireAnExplicitLauncherReference() {
    startTestApplication()
    let helper = #"identifier "com.example.helper""#
    let parent = #"identifier "com.example.parent""#
    let custom = #"identifier "com.example.custom""#
    let policy = GateConfiguration(launchers: [custom: LauncherRule(access: .readOnly, runtime: .hardened)])
    var snapshot = ApprovalSnapshot(requests: [], credentials: [], policy: policy, error: nil)
    snapshot.launcherNames = [parent: "Parent", helper: "Helper"]
    snapshot.listedLaunchers = [parent, helper]
    let view = GatePolicyTable(tool: .gh) { _, _ in }

    func launcherIDs(in view: NSView) -> Set<String> {
        var ids = Set(view.subviews.flatMap { launcherIDs(in: $0) })
        if let title = view as? NSTextField, let id = title.toolTip { ids.insert(id) }
        return ids
    }
    view.update(snapshot)
    #expect(launcherIDs(in: view) == [parent, helper, custom])
    snapshot.listedLaunchers = [parent]
    view.update(snapshot)
    #expect(launcherIDs(in: view) == [parent, custom])
    snapshot.launcherNames[#"identifier "com.example.new""#] = "New Launcher"
    view.update(snapshot)
    #expect(launcherIDs(in: view) == [parent, custom])

}

@Test @MainActor func configureGateLoadsAndSavesTheSelectedParentsRule() async throws {
    startTestApplication()
    let parents = [ApprovalLauncher(requirement: "git", name: "git", pid: 2, path: "/usr/bin/git"),
                   ApprovalLauncher(requirement: "fork", name: "Fork", pid: 1, path: "/Applications/Fork.app/Contents/MacOS/Fork", bundlePath: "/Applications/Fork.app")]
    let rule = LauncherRule(access: .fullExceptSecretDumps, denial: .noAccess, runtime: .hardened)
    let policy = GateConfiguration(defaultAccess: .noAccess, launchers: ["fork": rule])
    var saved: GateEdit?
    let editor = GateEditor(policy: policy, tool: .ssh, parents: parents) { saved = $0 }
    func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
    let content = try #require(editor.window.contentView)
    let controls = descendants(of: content)
    let menus = controls.compactMap { $0 as? NSPopUpButton }
    let parent = try #require(menus.first { $0.accessibilityLabel() == "Verified parent" })
    let access = try #require(controls.first { $0.accessibilityLabel() == "Allow through" })
    let denial = try #require(controls.first { $0.accessibilityLabel() == "Deny from" })
    let path = try #require(controls.compactMap { $0 as? NSTextField }.first { $0.stringValue == "/usr/bin/git" })
    #expect(menus.count == 1)
    #expect(parent.itemTitles == ["git (PID 2)", "Fork (PID 1)"])
    #expect(access.accessibilityValue() as? String == SecretGateProtection.noAccess.title)
    #expect(denial.accessibilityValue() as? String == "None")
    parent.selectItem(at: 1)
    parent.sendAction(parent.action, to: parent.target)
    #expect(path.stringValue == "/Applications/Fork.app/Contents/MacOS/Fork")
    #expect(editor.launcherFolder == "/Applications/Fork.app/Contents/MacOS")
    #expect(access.accessibilityValue() as? String == "Git pushes")
    #expect(denial.accessibilityValue() as? String == "All operations")
    for _ in 0..<3 { #expect(denial.accessibilityPerformIncrement()) }
    #expect(denial.accessibilityValue() as? String == "None")
    let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == "Save Settings and Approve" })
    content.layoutSubtreeIfNeeded()
    #expect(content.bounds.contains(save.convert(save.bounds, to: content)))
    editor.window.orderFrontRegardless()
    defer { editor.dismiss() }
    save.clickForTest()
    #expect(saved == nil)
    try await confirmExpansion(editor.window)
    #expect(saved?.launcher == "fork")
    #expect(saved?.rule.access == .fullExceptSecretDumps)
    #expect(saved?.rule.denial == nil)
}

@Test(arguments: [GatePolicyTool.gh, .aws, .ssh])
@MainActor func configureGateShowsLauncherIdentityAndFullWidthTrack(tool: GatePolicyTool) throws {
    startTestApplication()
    let relative = "/Applications/Example.app/Contents/MacOS/" + String(repeating: "LongExecutableName", count: 10)
    let path = NSHomeDirectory() + relative
    let launcher = ApprovalLauncher(requirement: "example", name: "Example", pid: 1, path: path)
    let editor = GateEditor(policy: GateConfiguration(), tool: tool, parents: [launcher], hint: .allowThrough(.fullExceptSecretDumps)) { _ in }
    let content = try #require(editor.window.contentView)
    content.layoutSubtreeIfNeeded()
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let views = descendants(content)
    let labels = views.compactMap { $0 as? NSTextField }
    #expect(!views.contains { $0 is NSPopUpButton })
    #expect(labels.contains { $0.stringValue == "Example" })
    let pathLabel = try #require(labels.first { $0.stringValue == "~" + relative })
    #expect(pathLabel.toolTip == path)
    #expect(!labels.contains { $0.stringValue.contains("gate for verified parent") || $0.stringValue == "IRNBRU" })
    #expect(labels.contains { $0.stringValue == "\(tool.title) Gate" })
    #expect(pathLabel.lineBreakMode == .byTruncatingMiddle)
    #expect(pathLabel.maximumNumberOfLines == 1)
    #expect(editor.launcherFolder == (path as NSString).deletingLastPathComponent)
    let reveal = try #require(views.compactMap { $0 as? NSButton }.first { $0.toolTip == "Open Enclosing Folder in Finder" })
    #expect(reveal.imagePosition == .imageOnly)
    #expect(reveal.image != nil)
    #expect(reveal.alternateImage != nil)
    #expect((reveal.cell as? NSButtonCell)?.highlightsBy.contains(.contentsCellMask) == true)
    #expect(reveal.action != nil)
    let pathFrame = pathLabel.convert(pathLabel.bounds, to: content)
    let revealFrame = reveal.convert(reveal.bounds, to: content)
    #expect(revealFrame.minX >= pathFrame.maxX)
    #expect(revealFrame.minX - pathFrame.maxX < 12)
    #expect(abs(revealFrame.midY - pathFrame.midY) < 2)
    // AppKit rounds the two edges to backing pixels independently.
    #expect(revealFrame.width <= 16 + 1 / editor.window.backingScaleFactor)
    #expect(pathLabel.bounds.height < 20)
    #expect(pathLabel.bounds.width < pathLabel.intrinsicContentSize.width)
    #expect(content.bounds.contains(revealFrame))
    #expect(labels.contains { $0.stringValue.contains("orange marker") && $0.stringValue.contains(GatePolicyRegions.title(.fullExceptSecretDumps, tool: tool)) })
    #expect(content.bounds.contains(pathLabel.convert(pathLabel.bounds, to: content)))
    let icon = try #require(views.compactMap { $0 as? NSImageView }.first)
    #expect(icon.image != nil)
    let allow = try #require(views.first { $0.accessibilityLabel() == "Allow through" })
    #expect(allow.accessibilityHelp()?.contains(GatePolicyRegions.title(.fullExceptSecretDumps, tool: tool)) == true)
    let track = try #require(allow.superview)
    #expect(track.bounds.width > 400)
    #expect(content.bounds.contains(track.convert(track.bounds, to: content)))
    let columnTitles = GatePolicyRegions.levels(for: tool).map { GatePolicyRegions.title($0, tool: tool) }
    for title in columnTitles {
        #expect(labels.contains { $0.stringValue == title })
    }
    #expect(labels.contains { $0.stringValue == "Unknown" } == (tool != .ssh))
}

@Test @MainActor func savingGitPushAccessPreservesOtherSSHDenial() async throws {
    startTestApplication()
    let rule = LauncherRule(access: .noAccess, denial: .noAccess, runtime: .hardened)
    let policy = GateConfiguration(defaultAccess: .noAccess, launchers: ["editor": rule])
    var snapshot = ApprovalSnapshot(requests: [], credentials: [], policy: policy, error: nil)
    snapshot.launcherNames = ["editor": "Editor"]
    var saved: [GateEdit] = []
    let table = GatePolicyTable(tool: .ssh) { edits, done in saved = edits; done(nil) }
    table.update(snapshot)
    func handle(_ name: String, in view: NSView) -> NSView? {
        if view.accessibilityLabel() == name { return view }
        return view.subviews.lazy.compactMap { handle(name, in: $0) }.first
    }
    for _ in 0..<2 {
        #expect(try #require(handle("Allow through", in: table)).accessibilityPerformIncrement())
        #expect(try #require(handle("Deny from", in: table)).accessibilityPerformIncrement())
    }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = table
    window.orderFrontRegardless()
    defer { window.close() }
    let save = try #require(table.draftToolbarItems.last)
    #expect(NSApp.sendAction(try #require(save.action), to: save.target, from: save))
    try await confirmExpansion(window)
    let edit = try #require(saved.first)
    #expect(edit.launcher == "editor")
    #expect(edit.rule.access == .fullExceptSecretDumps)
    #expect(edit.rule.denial == .fullIncludingSecretDumps)
}

@Test @MainActor func reducingFullSigningAccessRevealsDenialHandle() throws {
    startTestApplication()
    var submitted: [GateEdit] = []
    let table = GatePolicyTable(tool: .ssh) { edits, done in submitted = edits; done(nil) }
    table.update(ApprovalSnapshot(requests: [], credentials: [],
        policy: GateConfiguration(defaultAccess: .fullIncludingSecretDumps), error: nil))

    let pref = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: pref)
    defer { UserDefaults.standard.set(saved, forKey: pref) }
    let navigation = ToolNavigation(pages: [("SSH Agent", "key", [table]), ("General", "gearshape", [])])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)
    navigation.selectTool("ssh")
    func handle(_ label: String, in view: NSView) -> NSView? {
        if view.accessibilityLabel() == label { return view }
        return view.subviews.lazy.compactMap { handle(label, in: $0) }.first
    }

    #expect(try #require(handle("Deny from", in: table)).isHidden)
    let allow = try #require(handle("Allow through", in: table))
    #expect(allow.accessibilityPerformDecrement())
    #expect(try !#require(handle("Deny from", in: table)).isHidden)
    let toolbar = try #require(window.toolbar)
    #expect(toolbar.items.filter { GatePolicyTable.draftItemIDs.contains($0.itemIdentifier) }.map(\.label) == ["Revert", "Save"])
    navigation.selectGeneral()
    #expect(!toolbar.items.contains { $0.label == "Revert" })
    navigation.selectTool("ssh")
    let save = try #require(toolbar.items.first { $0.label == "Save" })
    #expect(NSApp.sendAction(try #require(save.action), to: save.target, from: save))
    #expect(window.attachedSheet == nil)
    #expect(submitted.count == 1)
    #expect(!toolbar.items.contains { GatePolicyTable.draftItemIDs.contains($0.itemIdentifier) })

}

@Test @MainActor func launcherDraftStaysWithItsCredentialAcrossSelectionChanges() async throws {
    startTestApplication()
    var submitted: [GateEdit] = []
    let table = GatePolicyTable(tool: .aws) { edits, done in submitted = edits; done(nil) }
    func snapshot(_ id: String) -> ApprovalSnapshot {
        var value = ApprovalSnapshot(requests: [], credentials: [], policy: GateConfiguration(), error: nil)
        value.selectedGate = id
        return value
    }
    func handle(in view: NSView) -> NSView? {
        if view.accessibilityLabel() == "Allow through" { return view }
        return view.subviews.lazy.compactMap { handle(in: $0) }.first
    }
    let dev = snapshot("aws/dev"), prod = snapshot("aws/prod")
    table.update(dev)
    #expect(try #require(handle(in: table)).accessibilityPerformIncrement())
    #expect(!table.draftToolbarItems.isEmpty)
    table.clearSelection()
    table.update(prod)
    #expect(table.draftToolbarItems.isEmpty)
    table.clearSelection()
    table.update(dev)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = table
    window.orderFrontRegardless()
    defer { window.close() }
    let save = try #require(table.draftToolbarItems.last)
    #expect(NSApp.sendAction(try #require(save.action), to: save.target, from: save))
    try await confirmExpansion(window)
    #expect(submitted.map(\.revision) == [dev.policy.revision])
    #expect(submitted.first?.rule.access == .fullExceptSecretDumps)
}

@MainActor private func confirmExpansion(_ window: NSWindow) async throws {
    let sheet = try #require(window.attachedSheet)
    window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    for _ in 0..<100 where window.attachedSheet != nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    await Task.yield()
}

@Test func expansionNamesOnlyOperationsThatGainAccess() {
    let denied = LauncherRule(access: .fullExceptSecretDumps, denial: .noAccess, runtime: .hardened)
    let expanded = LauncherRule(access: .fullExceptSecretDumps, denial: nil, runtime: .hardened)
    #expect(GatePolicyRegions.addedAuthority(tool: .ssh, from: denied, to: expanded) == [
        "Allow automatically — Git reads, Git pushes",
        "Ask instead of denying — Other SSH",
    ])
    #expect(GatePolicyRegions.addedAuthority(tool: .ssh, from: expanded, to: denied).isEmpty)
    let unknown = LauncherRule(access: .fullExceptSecretDumps, denial: .unknownOnly, runtime: .hardened)
    #expect(GatePolicyRegions.addedAuthority(tool: .gh, from: unknown, to: expanded) == [
        "Ask instead of denying — Unknown",
    ])
}
