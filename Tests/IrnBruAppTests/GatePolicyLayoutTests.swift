import AppKit
@testable import IrnBruApp
@testable import IrnBruAuthorization
import IrnBruUI
import Testing

@Test(arguments: [CredentialTool.gh, .aws, .ssh, .gpg])
@MainActor func launcherPolicyRowsFitTheExecutionCardWithoutNestedScrolling(tool: CredentialTool) throws {
    _ = NSApplication.shared
    let launcher = #"identifier "com.apple.finder" and certificate leaf[subject.OU] = Q6L2SF6YDW"#
    let policy = GateConfiguration(launchers: [
        launcher: LauncherRule(access: .readOnly, runtime: .hardened),
    ])
    let view = GatePolicyTable(tool: tool) { _, _ in }
    var snapshot = ApprovalSnapshot(requests: [], credentials: [], policy: policy, error: nil)
    snapshot.launcherNames = [launcher: "com.apple.finder"]
    view.update(snapshot)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 500),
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
    let launcherIdentity = try #require(policyRows.last?.arrangedSubviews.first as? NSStackView)
    let heading = try #require(launcherIdentity.arrangedSubviews.first as? NSStackView)
    let launcherTitle = try #require(heading.arrangedSubviews[1] as? NSTextField)
    let subtitle = try #require(launcherIdentity.arrangedSubviews.last as? NSTextField)
    #expect(launcherTitle.stringValue == "Finder")
    #expect(subtitle.stringValue == "com.apple.finder Q6L2SF6YDW")
    let text = subtitle.attributedStringValue
    let teamStart = try #require(text.string.range(of: "Q6L2SF6YDW"))
    #expect(text.attribute(.foregroundColor, at: NSRange(teamStart, in: text.string).location, effectiveRange: nil) as? NSColor == .tertiaryLabelColor)
    #expect(heading.arrangedSubviews.compactMap { ($0 as? NSButton)?.toolTip } == ["Settings for Finder"])
    let defaultIdentity = try #require(policyRows[1].arrangedSubviews.first as? NSStackView)
    let defaultHeading = try #require(defaultIdentity.arrangedSubviews.first as? NSStackView)
    let defaultIcon = try #require(defaultHeading.arrangedSubviews.first as? NSImageView)
    #expect(defaultIcon.image != nil)
    let defaultTitle = try #require(defaultHeading.arrangedSubviews.last as? NSTextField)
    #expect(abs(defaultTitle.convert(.zero as NSPoint, to: view).x - launcherTitle.convert(.zero as NSPoint, to: view).x) < 1)
    #expect(subtitle.lineBreakMode == .byWordWrapping)
    let settings = try #require(heading.arrangedSubviews.last as? NSButton)
    settings.performClick(nil)
    let sheet = try #require(window.attachedSheet)
    let stack = try #require(sheet.contentView?.subviews.first as? NSStackView)
    let buttons = try #require(stack.arrangedSubviews.last as? NSStackView)
    let remove = try #require(buttons.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.title == "Remove Launcher…" })
    remove.performClick(nil)
    let confirmation = try #require(window.attachedSheet)
    #expect(confirmation !== sheet)
    window.endSheet(confirmation, returnCode: .alertSecondButtonReturn)
}

@Test @MainActor func gateRowsRequireAnExplicitLauncherReference() {
    _ = NSApplication.shared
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
    let signing = GatePolicyTable(tool: .gpg) { _, _ in }
    var keys = GPGConfiguration()
    keys.launcherSlots[custom] = 2
    signing.update(snapshot)
    for slot in [1, 2, 3, 1] {
        let visible = snapshot.policyLauncherIDs.filter { keys.slot(for: [$0]) == slot }
        signing.visibleLauncherIDs = visible
        #expect(launcherIDs(in: signing) == visible)
        #expect(visible == (slot == 1 ? [parent] : slot == 2 ? [custom] : []))
    }

}

@Test @MainActor func configureGateLoadsAndSavesTheSelectedParentsRule() throws {
    _ = NSApplication.shared
    let parents = [ApprovalLauncher(requirement: "git", name: "git", pid: 2),
                   ApprovalLauncher(requirement: "fork", name: "Fork", pid: 1)]
    let rule = LauncherRule(access: .fullExceptSecretDumps, denial: .noAccess, runtime: .hardened)
    let policy = GateConfiguration(defaultAccess: .noAccess, launchers: ["fork": rule])
    var saved: GateEdit?
    let editor = GateEditor(policy: policy, tool: .ssh, parents: parents) { saved = $0 }
    let stack = try #require(editor.window.contentView?.subviews.first as? NSStackView)
    let menus = stack.arrangedSubviews.compactMap { $0 as? NSPopUpButton }
    let parent = try #require(menus.first { $0.accessibilityLabel() == "Verified parent" })
    let access = try #require(menus.first { $0.accessibilityLabel() == "Automatic access" })
    let denial = try #require(menus.first { $0.accessibilityLabel() == "Denied operations" })
    #expect(parent.itemTitles == ["git (PID 2)", "Fork (PID 1)"])
    #expect(access.titleOfSelectedItem == "Inherit default")
    parent.selectItem(at: 1)
    parent.sendAction(parent.action, to: parent.target)
    #expect(access.titleOfSelectedItem == "Allow Authentication")
    #expect(denial.titleOfSelectedItem == "Deny all operations")
    denial.selectItem(at: 0)
    let buttons = try #require(stack.arrangedSubviews.last as? NSStackView)
    let save = try #require(buttons.arrangedSubviews.last as? NSButton)
    save.performClick(nil)
    #expect(saved?.launcher == "fork")
    #expect(saved?.rule.access == .fullExceptSecretDumps)
    #expect(saved?.rule.denial == nil)
}

@Test @MainActor func reducingFullSigningAccessRevealsDenialHandle() throws {
    _ = NSApplication.shared
    let table = GatePolicyTable(tool: .gpg) { _, _ in }
    table.update(ApprovalSnapshot(requests: [], credentials: [],
        policy: GateConfiguration(defaultAccess: .readOnlyAndLocalWrites), error: nil))

    let pref = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: pref)
    defer { UserDefaults.standard.set(saved, forKey: pref) }
    let navigation = ToolNavigation(pages: [("GPG Signing", "signature", [table]), ("General", "gearshape", [])])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)
    navigation.selectTool("gpg")
    func handle(_ label: String, in view: NSView) -> NSView? {
        if view.accessibilityLabel() == label { return view }
        return view.subviews.lazy.compactMap { handle(label, in: $0) }.first
    }

    #expect(try #require(handle("Deny from", in: table)).isHidden)
    let allow = try #require(handle("Allow through", in: table))
    #expect(allow.accessibilityPerformDecrement())
    #expect(try !#require(handle("Deny from", in: table)).isHidden)
    let toolbar = try #require(window.toolbar)
    #expect(toolbar.items.suffix(2).map(\.label) == ["Revert", "Review Changes"])
    navigation.selectGeneral()
    #expect(!toolbar.items.contains { $0.label == "Revert" })
    navigation.selectTool("gpg")
    let review = try #require(toolbar.items.last)
    #expect(NSApp.sendAction(try #require(review.action), to: review.target, from: review))
    let sheet = try #require(window.attachedSheet)
    #expect(sheet.title == "Review Changes")
    window.endSheet(sheet)
    let revert = try #require(toolbar.items.first { $0.label == "Revert" })
    #expect(NSApp.sendAction(try #require(revert.action), to: revert.target, from: revert))
    #expect(!toolbar.items.contains { GatePolicyTable.draftItemIDs.contains($0.itemIdentifier) })

}

@Test @MainActor func gpgApprovalKeepsSelectedKeyDuringRefresh() throws {
    _ = NSApplication.shared
    let picker = GPGApprovalKeyPicker()
    var request = ApprovalSummary(id: UUID(), title: "", credential: GPGConfiguration.account(3),
        launcher: "", classification: "", details: "", canGrantTenMinutes: false, canDenyTwoMinutes: false)
    request.gpgKeys = ["Work", "Personal", "Work"]
    picker.show(request)
    #expect(!picker.isHidden && picker.selectedSlot == 3)
    let menu = try #require(picker.arrangedSubviews.last as? NSPopUpButton)
    #expect(menu.itemTitles == ["Work (Key 1)", "Personal", "Work (Key 3)"])
    menu.selectItem(withTag: 2)
    picker.show(request)
    #expect(picker.selectedSlot == 2)
    picker.show(nil)
    #expect(picker.isHidden && picker.selectedSlot == nil)
}

@Test @MainActor func configureGPGGateUsesKeySelectedInSheet() throws {
    _ = NSApplication.shared
    var request = ApprovalSummary(id: UUID(), title: "", credential: GPGConfiguration.account(1),
        launcher: "ChatGPT", classification: "", details: "", canGrantTenMinutes: false, canDenyTwoMinutes: false)
    request.gpgKeys = ["Personal", "Work", "Release"]
    let picker = GPGApprovalKeyPicker(request: request, selectedSlot: 2)
    var approvedSlot: Int?
    let editor = GateEditor(policy: GateConfiguration(), tool: .gpg,
        parents: [ApprovalLauncher(requirement: "chatgpt", name: "ChatGPT", pid: 42)], signingKey: picker) { _ in
            approvedSlot = picker.selectedSlot
        }
    #expect(picker.window === editor.window)
    #expect(picker.selectedSlot == 2)
    let menu = try #require(picker.arrangedSubviews.last as? NSPopUpButton)
    menu.selectItem(withTag: 3)
    let stack = try #require(editor.window.contentView?.subviews.first as? NSStackView)
    let actions = try #require(stack.arrangedSubviews.last as? NSStackView)
    try #require(actions.arrangedSubviews.last as? NSButton).performClick(nil)
    #expect(approvedSlot == 3)
}
