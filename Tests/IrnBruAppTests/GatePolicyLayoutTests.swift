import AppKit
import IrnBruAuthorization
import IrnBruUI
import Testing

@Test @MainActor func launcherPolicyRowsFitTheExecutionCardWithoutNestedScrolling() throws {
    _ = NSApplication.shared
    let launcher = #"identifier "com.apple.finder""#
    let policy = GateConfiguration(launchers: [
        launcher: LauncherRule(access: .readOnly, runtime: .hardened),
    ])
    let view = GatePolicyTable(tool: .aws) { _, _ in }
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
    #expect(lastColumn.stringValue == "Unknown")
    #expect(lastColumn.bounds.width > 0)
    #expect(abs(lastColumn.frame.maxX - columns.bounds.maxX) <= 2)
    let policyRows = rows.arrangedSubviews.compactMap { $0 as? NSStackView }
    #expect(policyRows.count == 3)
    let launcherIdentity = try #require(policyRows.last?.arrangedSubviews.first as? NSStackView)
    let labels = try #require(launcherIdentity.arrangedSubviews.last as? NSStackView)
    let fields = labels.arrangedSubviews.compactMap { $0 as? NSTextField }
    #expect(fields.map(\.stringValue) == ["Finder", "com.apple.finder"])
    #expect(fields.last?.lineBreakMode == .byCharWrapping)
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
}
