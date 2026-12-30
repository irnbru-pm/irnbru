import AppKitTestSupport
import IrnBruInstallation

import AppKit
import IrnBruUI
import ServiceManagement
import IrnBruCore
import SwiftUI
import Testing
@testable import IrnBruApp

@MainActor private func row(_ name: String, upgrade: PackagesView.Upgrade? = nil) -> PackagesView.Row {
    .init(name: name, version: "1", source: "test", updates: "test", upgrade: upgrade)
}

@MainActor private func makePackagesView(
    autosaveName: String? = nil,
    performUpgrade: (([PackagesView.Upgrade], @escaping @Sendable (String?, String?) -> Void) -> Void)? = nil
) -> PackagesView {
    PackagesView(peer: { nil }, enableInstaller: {}, autosaveName: autosaveName, performUpgrade: performUpgrade)
}

@Test @MainActor func hiddenPackagesPollsUntilTheInitialScanFinishes() {
    startTestApplication()
    var requests = 0
    let packages = PackagesView(peer: { requests += 1; return nil }, enableInstaller: {}, autosaveName: nil)
    var snapshot = PackageSnapshot()
    snapshot.refreshing = true
    packages.apply(snapshot)
    packages.pollSnapshot()
    #expect(requests == 1)

    snapshot.refreshing = false
    packages.apply(snapshot)
    packages.pollSnapshot()
    #expect(requests == 1)
}

@Test @MainActor func packageRefreshPreservesHelperUpdateStatusUntilConnected() {
    startTestApplication()
    let packages = makePackagesView()
    let message = "Waiting for a package review"
    let review = NSButton(title: "Show Package Review", target: nil, action: nil)
    packages.invalidate(message: message, action: review)
    packages.refresh()
    #expect(packages.toastMessages == [message])
    #expect(review.isDescendant(of: packages.view))
    #expect(!packages.refreshItem.isEnabled)
    packages.apply(PackageSnapshot())
    #expect(!packages.toastMessages.contains(message))
    #expect(!review.isDescendant(of: packages.view))
}

@Test @MainActor func packageContextMenuTargetsItsRowAndHidesUnneededUpgrade() {
    startTestApplication()
    let view = makePackagesView()
    view.rows = [row("current"), row("outdated", upgrade: .bottle("outdated"))]
    view.table.reloadData()
    view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    let menu = NSMenu()
    view.menuNeedsUpdate(menu)
    #expect(menu.items.map(\.title) == ["Uninstall…"])
    #expect(menu.items[0].representedObject as? String == "current")
    view.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    view.menuNeedsUpdate(menu)
    #expect(menu.items.map(\.title) == ["Upgrade", "", "Uninstall…"])
    #expect(menu.items.first?.representedObject as? String == "outdated")
    #expect(menu.items.last?.representedObject as? String == "outdated")
    #expect(view.toolbarItems.map(\.itemIdentifier.rawValue) == ["PackagesSummary", "PackagesUpgrade", "PackagesFilter", "PackagesInstall", "PackagesRefresh", "PackagesInfo"])
    // A selection containing only current packages has nothing to upgrade.
    view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    view.updateUpgradeButton()
    #expect((view.upgradeItem.view as? NSButton)?.isEnabled == false)
}

@Test @MainActor func packageInfoToggleShowsTheCurrentSingleSelection() throws {
    startTestApplication()
    let packages = makePackagesView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 600),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentView = packages.view
    packages.rows = [row("node"), row("gh")]
    packages.table.reloadData()
    let group = try #require(packages.toolbarItems.last as? NSToolbarItemGroup)
    let action = try #require(group.action)
    let scroll = try #require(packages.table.enclosingScrollView)
    #expect(group.selectionMode == .selectAny)
    group.setSelected(true, at: 0)
    #expect(NSApp.sendAction(action, to: group.target, from: group))
    packages.view.layoutSubtreeIfNeeded()
    let inspector = try #require(packages.view.subviews.compactMap { $0 as? NSHostingView<PackageInspector> }.first)
    #expect(inspector.rootView.row == nil)
    #expect(inspector.frame.width == 340)
    #expect(abs(inspector.frame.minX - scroll.frame.maxX) < 1)

    packages.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(inspector.rootView.row?.name == "node")
    packages.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(inspector.rootView.row?.name == "gh")
    packages.table.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
    #expect(inspector.rootView.row == nil)

    group.setSelected(false, at: 0)
    #expect(NSApp.sendAction(action, to: group.target, from: group))
    packages.view.layoutSubtreeIfNeeded()
    #expect(inspector.superview == nil)
    #expect(abs(scroll.frame.width - packages.view.bounds.width) < 1)
}

@Test(arguments: [false, true]) @MainActor
func bulkUpgradeSubmitsAllOutdatedSourcesTogether(useMenuCommand: Bool) async throws {
    startTestApplication()
    var calls: [[PackagesView.Upgrade]] = []
    let gh = PackagesView.Upgrade.tool("gh", candidate: "new", replacing: "old")
    let aws = PackagesView.Upgrade.tool("aws", candidate: "new", replacing: "old")
    let view = makePackagesView(performUpgrade: { target, reply in
        calls.append(target)
        reply("Updated", nil)
    })
    view.rows = [row("current")]
    #expect(!view.canUpgradeOutdatedPackages)
    view.rows += [row("a", upgrade: .bottle("a")), row("gh", upgrade: gh), row("awscli", upgrade: aws)]
    view.table.reloadData()
    view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    let button = try #require(view.upgradeItem.view as? NSButton)
    #expect(button.title == "Upgrade Selected")
    #expect(!button.isEnabled)
    if useMenuCommand {
        #expect(view.canUpgradeOutdatedPackages)
        view.upgradeOutdatedPackages()
    } else {
        view.table.deselectAll(nil)
        #expect(button.title == "Upgrade All")
        #expect(button.isEnabled)
        #expect((view.upgradeItem.view as? NSButton)?.image?.accessibilityDescription == "3 outdated")
        view.upgradeSelectedOrAll()
    }
    #expect(!view.canUpgradeOutdatedPackages)
    for _ in 0..<100 {
        if !calls.isEmpty { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(calls == [[.bottle("a"), gh, aws]])
}

@Test @MainActor func packagesTableFillsResizedPaneWithoutFooter() throws {
    startTestApplication()
    let key = "PackageVisibleColumns"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.removeObject(forKey: key)
    let packages = makePackagesView()
    #expect(packages.table.tableColumn(withIdentifier: .init("Source"))?.isHidden == true)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentView = packages.view
    packages.view.layoutSubtreeIfNeeded()
    let scroll = packages.table.enclosingScrollView!
    let description = try #require(packages.table.tableColumn(withIdentifier: .init("Description")))
    let oldDescriptionWidth = description.width
    #expect(oldDescriptionWidth >= description.minWidth)
    #expect(abs(packages.table.frame.width - scroll.contentSize.width) < 1)
    let oldHeight = scroll.frame.height
    let oldBottom = scroll.frame.minY
    #expect(abs(oldBottom) < 1)
    window.setContentSize(NSSize(width: 940, height: 800))
    packages.view.layoutSubtreeIfNeeded()
    #expect(abs(description.width - oldDescriptionWidth - 200) < 1)
    #expect(abs(scroll.frame.height - oldHeight - 200) < 1)
    #expect(abs(scroll.frame.minY - oldBottom) < 1)
    #expect(abs(scroll.frame.width - packages.view.bounds.width) < 1)
    let toasts = packages.view.subviews.compactMap { $0 as? NSStackView }.first!
    #expect(abs(toasts.frame.maxX - packages.view.bounds.maxX + 16) < 1)
    #expect(abs(toasts.frame.minY - 16) < 1)
    #expect(toasts.frame.height > 24)
    let card = toasts.arrangedSubviews.first!
    let box = try #require(card as? NSBox)
    let close = try #require(box.contentView?.subviews.compactMap { $0 as? NSButton }.first)
    let buttonFrame = close.convert(close.bounds, to: card)
    let topInset = card.isFlipped ? buttonFrame.midY : card.bounds.maxY - buttonFrame.midY
    let rightInset = card.bounds.maxX - buttonFrame.midX
    #expect(abs(topInset - rightInset) < 1)
    #expect(abs(rightInset - 13) < 1)
    #expect(card.frame.height > 24)

    window.setContentSize(NSSize(width: 740, height: 600))
    packages.view.layoutSubtreeIfNeeded()
    #expect(abs(description.width - oldDescriptionWidth) < 1)
    #expect(abs(packages.table.frame.width - scroll.contentSize.width) < 1)
}

@Test @MainActor func packageRowTextIsVerticallyCenteredInEveryColumn() throws {
    startTestApplication()
    let packages = makePackagesView()
    packages.rows = [row("jq")]
    for column in packages.table.tableColumns {
        let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
        cell.frame = NSRect(x: 0, y: 0, width: 180, height: 34)
        cell.layoutSubtreeIfNeeded()
        let label = try #require(cell.textField)
        #expect(abs(label.frame.midY - cell.bounds.midY) < 0.5)
        #expect(label.frame.height < cell.bounds.height)
    }
}

@Test @MainActor func cachedPackagesStayVisibleAndUpdatesMatchInstalledVersion() {
    startTestApplication()
    let packages = makePackagesView()
    var snapshot = IrnBruCore.PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"jq","version":"1"}]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"jq","installed":"1","latest":"2","majorUpgradeDeadline":1,"status":"available"}]}"#.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.first?.upgrade == .bottle("jq"))
    snapshot.refreshing = true
    snapshot.errors["updates"] = "Offline"
    packages.apply(snapshot)
    #expect(packages.rows.count == 1)
    #expect(packages.rows.first?.upgrade == .bottle("jq"))
    snapshot.inventory = Data(#"{"packages":[{"name":"jq","version":"2"}]}"#.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.first?.version == "2")
    #expect(packages.rows.first?.upgrade == nil)
}

@Test @MainActor func installerNoticeShowsImmediateProgressAndAllowsRetry() {
    #expect(InstallerRegistration.actionTitle(status: .enabled) == "Repair Privileged Helper")
    #expect(InstallerRegistration.actionTitle(status: .notRegistered) == "Enable Privileged Helper…")
    #expect(InstallerRegistration.actionTitle(status: .requiresApproval) == "Enable Privileged Helper…")
    let packages = makePackagesView()
    #expect(!packages.installer.isDescendant(of: packages.view))
    packages.installerSetupStarted()
    #expect(!packages.installer.isDescendant(of: packages.view))
    #expect(!packages.refreshItem.isEnabled)
    packages.apply(PackageSnapshot())
    #expect(packages.toastMessages.contains("Enabling privileged helper…") || packages.toastMessages.contains("Repairing privileged helper…"))
    #expect(!packages.refreshItem.isEnabled)
    packages.installerSetupFinished(message: "Registration failed")
    #expect(packages.installer.isEnabled && packages.installer.isDescendant(of: packages.view))
}

@Test @MainActor func packageHeadersSortBothWaysAndKeepSelectionAcrossRefresh() {
    startTestApplication()
    let packages = makePackagesView()
    packages.rows = [
        .init(name: "alpha", version: "2", source: "Z", updates: "Up to date"),
        .init(name: "beta", version: "10", source: "A", updates: "New version available"),
    ]
    packages.table.reloadData()
    packages.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    for (key, first) in [("Package", "alpha"), ("Installed", "alpha"), ("Source", "beta")] {
        #expect(packages.table.tableColumns.first { $0.identifier.rawValue == key }?.sortDescriptorPrototype != nil)
        for ascending in [true, false] {
            packages.table.sortDescriptors = [NSSortDescriptor(key: key, ascending: ascending)]
            #expect(packages.rows.first?.name == (ascending ? first : (first == "alpha" ? "beta" : "alpha")))
            #expect(packages.rows[packages.table.selectedRow].name == "alpha")
            packages.apply(PackageSnapshot())
            #expect(packages.rows.first?.name == (ascending ? first : (first == "alpha" ? "beta" : "alpha")))
        }
    }
}

@Test @MainActor func repeatedInventoryRefreshReplacesDelegatedPythonRows() {
    let view = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"uv-python@3.15","version":"3.15.2","source":"astral/uv"}]}"#.utf8)
    for _ in 0..<3 {
        view.apply(snapshot)
        #expect(view.rows.map(\.name) == ["uv-python@3.15"])
    }
    snapshot.inventory = Data(#"{"packages":[]}"#.utf8)
    view.apply(snapshot)
    #expect(view.rows.isEmpty)
}

@Test @MainActor func dependencyFilterDefaultsOnAndKeepsUpgradeAll() throws {
    let view = makePackagesView()
    let inventory = Data(#"{"packages":[{"name":"node","version":"1"},{"name":"libuv","version":"1"},{"name":"unknown","version":"1"}],"dependencies":["libuv"]}"#.utf8)
    var snapshot = PackageSnapshot()
    snapshot.inventory = inventory
    view.apply(snapshot)
    #expect(view.displayedRows.map(\.name) == ["node", "unknown"])
    #expect(view.rows.count == 3)
    let button = try #require(view.filterItem.view as? NSButton)
    button.clickForTest()
    #expect(view.displayedRows.map(\.name) == ["libuv", "node", "unknown"])
}

@Test @MainActor func explicitlyInstalledDependenciesStayVisible() throws {
    let view = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"node","version":"1"},{"name":"libuv","version":"1"},{"name":"implicit","version":"1"}],"dependencies":["libuv","implicit"],"explicit":["node","libuv"]}"#.utf8)
    view.apply(snapshot)
    #expect(view.displayedRows.map(\.name) == ["libuv", "node"])
    let button = try #require(view.filterItem.view as? NSButton)
    button.clickForTest()
    view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    let menu = NSMenu(); view.menuNeedsUpdate(menu)
    #expect(menu.items.first?.title == "Keep Listed")
    #expect(menu.items.first?.representedObject as? String == "implicit")
    view.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    view.menuNeedsUpdate(menu)
    #expect(!menu.items.contains { $0.title == "Keep Listed" })
}

@Test @MainActor func dependencyFilterKeepsVisiblePackagesSelected() throws {
    startTestApplication()
    let view = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"libuv","version":"1"},{"name":"node","version":"1"},{"name":"ripgrep","version":"1"}],"dependencies":["libuv"]}"#.utf8)
    view.apply(snapshot)
    let button = try #require(view.filterItem.view as? NSButton)
    view.table.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)

    button.clickForTest()
    #expect(view.table.selectedRowIndexes.map { view.displayedRows[$0].name } == ["node", "ripgrep"])

    view.table.selectRowIndexes(IndexSet([0, 2]), byExtendingSelection: false)
    button.clickForTest()
    #expect(view.table.selectedRowIndexes.map { view.displayedRows[$0].name } == ["ripgrep"])
}

@Test @MainActor func upgradeFailureIsPresentedInAToast() async throws {
    startTestApplication()
    let packages = makePackagesView(performUpgrade: { _, reply in
        reply(nil, "node is running; upgrade deferred.")
    })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = packages.view
    packages.rows = [row("node", upgrade: .tool("gh", candidate: "new", replacing: "old"))]
    packages.upgradeSelectedOrAll()
    for _ in 0..<100 {
        if packages.toastMessages.contains(where: { $0.contains("node is running") }) { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(window.attachedSheet == nil)
    #expect(packages.toastMessages.contains("node is running; upgrade deferred."))
}

@Test @MainActor func cliSetupDialogRequiresExplicitActionAndValidURL() {
    #expect(InstallerRegistration.isSetupRequest(URL(string: "irnbru://setup-helper")!))
    for value in ["irnbru://setup-helper?install=node", "irnbru://other", "https://setup-helper", "irnbru://setup-helper/path"] {
        #expect(!InstallerRegistration.isSetupRequest(URL(string: value)!))
    }
    for (status, title) in [(SMAppService.Status.enabled, "Repair Privileged Helper"), (.notRegistered, "Enable Privileged Helper…"), (.requiresApproval, "Open System Settings…")] {
        let alert = InstallerRegistration.setupAlert(status: status)
        #expect(alert.buttons.map(\.title) == [title, "Cancel"])
        #expect(alert.informativeText.contains("retry your command"))
    }
}

@Test @MainActor func upgradeProgressIsImmediateAndSurvivesSnapshots() async throws {
    var finish: (@Sendable (String?, String?) -> Void)?
    let packages = makePackagesView(performUpgrade: { _, reply in finish = reply })
    packages.rows = [row("node", upgrade: .bottle("node"))]
    packages.upgradeSelectedOrAll()
    #expect(packages.toastMessages.contains("Preparing package upgrades…"))
    #expect((packages.upgradeItem.view as? NSButton)?.title == "Working…")
    packages.apply(PackageSnapshot())
    #expect(packages.toastMessages.contains("Preparing package upgrades…"))
    #expect(!packages.refreshItem.isEnabled)
    for _ in 0..<100 {
        if finish != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(finish != nil)
    finish?("Updated", nil)
    for _ in 0..<100 {
        if (packages.upgradeItem.view as? NSButton)?.title == "Upgrade All" { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect((packages.upgradeItem.view as? NSButton)?.title == "Upgrade All")
}

@Test(arguments: ["Installation canceled.", "node is running; upgrade deferred."])
@MainActor func bottleBatchFailureDoesNotCreateADuplicateErrorSheet(_ failure: String) async throws {
    startTestApplication()
    var attempted = 0
    let packages = makePackagesView(performUpgrade: { _, reply in
        attempted += 1
        reply(nil, failure)
    })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = packages.view
    packages.rows = [row("node", upgrade: .bottle("node")), row("other", upgrade: .bottle("other"))]
    packages.upgradeSelectedOrAll()
    for _ in 0..<100 {
        if (packages.upgradeItem.view as? NSButton)?.title == "Upgrade All" { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(attempted == 1)
    #expect((packages.upgradeItem.view as? NSButton)?.title == "Upgrade All")
    #expect(window.attachedSheet == nil)
}

@Test @MainActor func packagesSidebarBadgeMatchesUpgradeAllAndExcludesDeferredUpdates() throws {
    startTestApplication()
    let packages = makePackagesView()
    let savedPage = UserDefaults.standard.string(forKey: "selectedNavigationPage")
    defer { UserDefaults.standard.set(savedPage, forKey: "selectedNavigationPage") }
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [packages.view]),
        ("General", "gearshape", [NSView()]),
    ])
    _ = navigation.view
    navigation.selectGeneral()
    packages.outdatedCountChanged = navigation.setOutdatedCount
    var deferred = row("deferred", upgrade: .bottle("deferred"))
    deferred.deferredUntil = .distantFuture
    packages.rows = [row("current"), row("ready", upgrade: .bottle("ready")), deferred]
    packages.updateUpgradeButton()
    let cell = try #require(navigation.tableView(NSTableView(), viewFor: nil, row: 0) as? NSTableCellView)
    let badge = try #require(cell.subviews.compactMap { $0 as? NSImageView }.first { $0 !== cell.imageView })
    #expect(badge.image?.accessibilityDescription == "1 outdated")
    #expect(!badge.isHidden)
    let button = try #require(packages.upgradeItem.view as? NSButton)
    #expect(button.image?.accessibilityDescription == badge.image?.accessibilityDescription)
    let selectedCount = try #require(cell.subviews.compactMap { $0 as? NSTextField }.first { $0 !== cell.textField })
    #expect(selectedCount.isHidden)
    navigation.selectPackages()
    #expect(badge.isHidden)
    #expect(!selectedCount.isHidden)
    #expect(selectedCount.stringValue == "1")
    #expect(selectedCount.textColor == .secondaryLabelColor)
    let title = try #require(cell.textField)
    #expect(cell.accessibilityChildren() as? [NSView] == [title, selectedCount])
    #expect(selectedCount.accessibilityLabel() == "outdated")
    navigation.selectGeneral()
    #expect(!badge.isHidden)
    #expect(selectedCount.isHidden)
    #expect(cell.accessibilityChildren() as? [NSView] == [title, badge])
    navigation.selectPackages()
    packages.rows = [deferred]
    #expect(selectedCount.isHidden)
    packages.updateUpgradeButton()
    #expect(button.image == nil)
    #expect(badge.isHidden)
}

@Test @MainActor func upgradeBadgeAndActionFollowMultipleSelection() async throws {
    startTestApplication()
    var calls: [[PackagesView.Upgrade]] = []
    let view = makePackagesView(performUpgrade: { target, reply in
        calls.append(target); reply("Updated", nil)
    })
    view.rows = [row("a", upgrade: .bottle("a")), row("b"), row("c", upgrade: .bottle("c")), row("d", upgrade: .bottle("d"))]
    view.table.reloadData(); view.updateUpgradeButton()
    #expect(view.table.allowsMultipleSelection)
    #expect((view.upgradeItem.view as? NSButton)?.image?.accessibilityDescription == "3 outdated")
    view.table.selectRowIndexes(IndexSet([0, 1, 2]), byExtendingSelection: false)
    #expect((view.upgradeItem.view as? NSButton)?.image?.accessibilityDescription == "2 outdated")
    view.table.sortDescriptors = [NSSortDescriptor(key: "Package", ascending: false)]
    #expect(Set(view.table.selectedRowIndexes.map { view.displayedRows[$0].name }) == ["a", "b", "c"])
    #expect((view.upgradeItem.view as? NSButton)?.image?.accessibilityDescription == "2 outdated")
    view.upgradeSelectedOrAll()
    for _ in 0..<100 {
        if !calls.isEmpty { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(calls == [[.bottle("c"), .bottle("a")]])
}

@Test @MainActor func outdatedDependenciesStayVisibleUntilCurrent() throws {
    let view = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"node","version":"1"},{"name":"libuv","version":"1"},{"name":"implicit","version":"1"}],"dependencies":["libuv","implicit"],"explicit":["node"]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"libuv","installed":"1","latest":"2","majorUpgradeDeadline":1,"status":"available"}]}"#.utf8)
    view.apply(snapshot)
    #expect(view.displayedRows.map(\.name) == ["libuv", "node"])
    #expect(view.displayedRows.first?.upgrade == .bottle("libuv"))
    snapshot.updates = Data(#"{"packages":[{"name":"libuv","installed":"1","latest":"1","status":"current"}]}"#.utf8)
    view.apply(snapshot)
    #expect(view.displayedRows.map(\.name) == ["node"])
    let button = try #require(view.filterItem.view as? NSButton)
    button.clickForTest()
    #expect(view.displayedRows.map(\.name) == ["implicit", "libuv", "node"])
}

@Test @MainActor func packageSummaryHidesZeroCountWhileLoading() {
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.refreshing = true
    packages.apply(snapshot, installerStatus: .enabled)
    #expect(packages.summaryLabels.isEmpty)

    snapshot.inventory = Data(#"{"packages":[]}"#.utf8)
    packages.apply(snapshot, installerStatus: .enabled)
    #expect(packages.summaryLabels.isEmpty)

    snapshot.refreshing = false
    packages.apply(snapshot, installerStatus: .enabled)
    #expect(packages.summaryLabels == ["0 installed"])

    packages.installerSetupStarted()
    #expect(packages.summaryLabels.isEmpty)
}

@Test @MainActor func packageSummaryHidesZeroCountWhenInventoryIsUnavailable() {
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    packages.apply(snapshot, installerStatus: .enabled)
    #expect(packages.summaryLabels.isEmpty)

    snapshot.inventory = Data(#"{"packages":[]}"#.utf8)
    packages.apply(snapshot, installerStatus: .enabled)
    #expect(packages.summaryLabels == ["0 installed"])
    for status in [SMAppService.Status.notRegistered, .notFound, .requiresApproval] {
        packages.apply(snapshot, installerStatus: status)
        #expect(packages.summaryLabels.isEmpty)
    }

    for source in ["inventory", "gh", "aws"] {
        snapshot.errors = [source: "Installer catalog differs from this app. Update the installer before continuing."]
        packages.apply(snapshot, installerStatus: .enabled)
        #expect(packages.summaryLabels.isEmpty)
    }
}

@Test @MainActor func packageBadgesAndDismissedToastsSurvivePolling() throws {
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"node","version":"1"},{"name":"libuv","version":"1"}],"dependencies":["libuv"]}"#.utf8)
    snapshot.checkedAt = Date()
    snapshot.errors["updates"] = "Offline"
    packages.apply(snapshot)
    #expect(packages.summaryLabels.prefix(2) == ["2 installed", "1 package hidden"])
    #expect(packages.summaryLabels.contains { $0.hasPrefix("Checked ") })
    let heading = try #require(packages.summaryItem.view as? NSStackView)
    let badges = try #require(heading.arrangedSubviews.last as? NSStackView)
    #expect(heading.fittingSize.width > 100)
    #expect(heading.fittingSize.height > 0)
    #expect(!packages.summaryItem.isBordered)
    #expect(packages.summaryItem.isNavigational)
    for view in badges.arrangedSubviews {
        let label = try #require(view as? NSTextField)
        #expect(label.textColor == .secondaryLabelColor)
        #expect(label.font?.pointSize == NSFont.smallSystemFontSize)
    }

    func buttons(_ view: NSView) -> [NSButton] {
        (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
    }
    let dismiss = try #require(buttons(packages.view).first { $0.identifier?.rawValue == "snapshot" })
    dismiss.clickForTest()
    #expect(packages.toastMessages.isEmpty)
    packages.apply(snapshot)
    #expect(packages.toastMessages.isEmpty)
    snapshot.errors = [:]
    packages.apply(snapshot)
    snapshot.errors["updates"] = "Offline"
    packages.apply(snapshot)
    #expect(packages.toastMessages == ["Showing last available results. Offline"])
    let filter = try #require(packages.filterItem.view as? NSButton)
    filter.clickForTest()
    #expect(!packages.summaryLabels.contains("1 package hidden"))
    packages.invalidate()
    #expect(packages.summaryLabels.isEmpty)
}


@Test @MainActor func approvingCurrentInstallerInvalidatesCachedConnectionFailure() {
    let view = PackagesView(peer: { nil }, enableInstaller: {}, autosaveName: nil)
    view.installerVerified(changed: false)
    #expect(!view.refreshAfterInstallerChange)

    var snapshot = PackageSnapshot()
    snapshot.errors = ["inventory": "Installer disconnected"]
    view.apply(snapshot, installerStatus: .requiresApproval)
    view.installerSetupFinished(message: "Awaiting approval")
    #expect(view.toastMessages.contains("Awaiting approval"))

    // A disconnected menu peer must leave the forced refresh queued for reconnection.
    view.installerVerified(changed: false)
    #expect(view.refreshAfterInstallerChange)
    #expect(!view.toastMessages.contains("Awaiting approval"))
    #expect(!view.installer.isDescendant(of: view.view))
    view.apply(snapshot, installerStatus: .enabled)
    #expect(view.toastMessages.contains("The privileged helper needs an update."))
}

@Test @MainActor func helperNoticeExplainsTheRequiredActionAndClearsOnRecovery() {
    var clicks = 0
    let view = PackagesView(peer: { nil }, enableInstaller: { clicks += 1 }, autosaveName: nil)
    var snapshot = PackageSnapshot()
    snapshot.errors = ["inventory": "Installer disconnected; installation review canceled.", "updates": "Update check failed", "gh": "Helper unavailable"]
    for status in [SMAppService.Status.notRegistered, .notFound, .requiresApproval, .enabled] {
        view.apply(snapshot, installerStatus: status)
        let enabled = status == .enabled
        #expect(view.toastMessages == [enabled ? "The privileged helper needs an update." : "Enable the privileged helper to manage packages."])
        #expect(view.installer.title == InstallerRegistration.actionTitle(status: status))
        #expect(view.installer.isDescendant(of: view.view))
    }
    view.installer.clickForTest()
    #expect(clicks == 1)
    view.installerSetupFinished(message: "Registration failed")
    view.apply(snapshot, installerStatus: .enabled)
    #expect(view.toastMessages == ["Registration failed"])
    snapshot.inventory = Data(#"{"packages":[]}"#.utf8)
    snapshot.errors = [:]
    view.apply(snapshot, installerStatus: .enabled)
    #expect(view.toastMessages.isEmpty)
    #expect(!view.installer.isDescendant(of: view.view))
    snapshot.errors = ["inventory": "Invalid inventory"]
    view.apply(snapshot, installerStatus: .enabled)
    #expect(view.toastMessages == ["Showing last available results. Invalid inventory"])
}

@Test @MainActor func packageDescriptionsDisplayAndSortWithOlderSnapshotSupport() throws {
    startTestApplication()
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"a","version":"2"},{"name":"b","version":"1"},{"name":"uncatalogued-fixture","version":"1"}]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"a","installed":"1","status":"current","description":"Zebra\ntool"},{"name":"b","installed":"1","status":"current","description":"Apple tool"},{"name":"uncatalogued-fixture","installed":"1","status":"current"}]}"#.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.map(\.description) == ["Zebra tool", "Apple tool", ""])
    let column = try #require(packages.table.tableColumns.first { $0.title == "Description" })
    let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
    #expect(cell.textField?.stringValue == "Zebra tool")
    packages.table.sortDescriptors = [NSSortDescriptor(key: "Description", ascending: true)]
    #expect(packages.rows.map(\.name) == ["uncatalogued-fixture", "b", "a"])
}

@Test(arguments: [("1_2", "2_12"), ("1+bru.2", "2+bru.12")])
@MainActor func availableUpdateAppearsInInstalledColumnWithOrangeTarget(installed: String, available: String) throws {
    startTestApplication()
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"jq","version":"\#(installed)"}]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"jq","installed":"\#(installed)","latest":"\#(available)","majorUpgradeDeadline":1,"status":"available"}]}"#.utf8)
    packages.apply(snapshot)
    #expect(!packages.table.tableColumns.contains { $0.title == "Updates" })
    let column = try #require(packages.table.tableColumns.first { $0.title == "Installed" })
    let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
    let value = try #require(cell.textField?.attributedStringValue)
    #expect(value.string == "\(installed) → \(available)")
    #expect(value.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor)
    let target = installed.utf16.count + " → ".utf16.count
    #expect(value.attribute(.foregroundColor, at: target - 2, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
    #expect(value.attribute(.foregroundColor, at: target, effectiveRange: nil) as? NSColor == .irnBruOrangeInk)
    for index in 1..<installed.utf16.count {
        #expect(value.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor == .tertiaryLabelColor)
    }
    let suffix = NSRange(location: target + 1, length: available.utf16.count - 1)
    var run = NSRange()
    let tint = try #require(value.attribute(.foregroundColor, at: suffix.location, effectiveRange: &run) as? NSColor)
    #expect(run == suffix)
    for name in [NSAppearance.Name.aqua, .darkAqua] {
        let appearance = try #require(NSAppearance(named: name))
        appearance.performAsCurrentDrawingAppearance {
            let background = name == .darkAqua ? NSColor.black : NSColor.white
            let tinted = tint.withAlphaComponent(1).usingColorSpace(.sRGB)!
            #expect(tinted.redComponent > tinted.greenComponent)
            #expect(tinted.greenComponent > tinted.blueComponent)
            func brightness(_ color: NSColor) -> CGFloat {
                let opaque = color.withAlphaComponent(1)
                return background.blended(withFraction: color.alphaComponent, of: opaque)!
                    .usingColorSpace(.genericGray)!.whiteComponent
            }
            #expect(abs(brightness(tint) - brightness(.tertiaryLabelColor)) < 0.03)
        }
    }
    cell.backgroundStyle = .emphasized
    #expect(cell.textField?.cell?.backgroundStyle == .emphasized)
    let selected = NSMutableAttributedString(attributedString: value)
    selected.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: target, length: 1))
    selected.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: suffix)
    #expect(cell.textField?.attributedStringValue == selected)
    cell.backgroundStyle = .normal
    #expect(cell.textField?.attributedStringValue == value)
    let latestColumn = try #require(packages.table.tableColumn(withIdentifier: .init("Latest version")))
    let latestCell = try #require(packages.tableView(packages.table, viewFor: latestColumn, row: 0) as? NSTableCellView)
    let latest = try #require(latestCell.textField?.attributedStringValue)
    #expect(latest.string == available)
    #expect(latest.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == .tertiaryLabelColor)
    latestCell.backgroundStyle = .emphasized
    #expect(latestCell.textField?.attributedStringValue == latest)
    snapshot.inventory = Data(#"{"packages":[{"name":"jq","version":"\#(available)"}]}"#.utf8)
    packages.apply(snapshot)
    let updated = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
    #expect(updated.textField?.stringValue == available)
    #expect(packages.rows.first?.updateVersion == nil)
}

@Test @MainActor func packageTableRestoresNativeColumnLayoutAndSorting() throws {
    let key = "PackageVisibleColumns"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set(["Package", "Installed", "Source", "Size", "Status"], forKey: key)
    let autosaveName = UUID().uuidString
    let packages = makePackagesView(autosaveName: autosaveName)
    defer { packages.table.autosaveName = nil }
    #expect(packages.table.tableColumns.filter { !$0.isHidden }.map(\.title) == ["Package", "Installed", "Source", "Size", "Status"])
    let menu = try #require(packages.table.headerView?.menu)
    packages.menuNeedsUpdate(menu)
    #expect(menu.items.map(\.title) == packages.table.tableColumns.map(\.title))
    #expect(menu.items.first?.isEnabled == false)
    let size = try #require(menu.items.first { $0.title == "Size (MiB)" })
    packages.toggleColumn(size)
    packages.menuNeedsUpdate(menu)
    #expect(menu.items.first { $0.title == "Size (MiB)" }?.state == .on)
    let packageColumn = try #require(packages.table.tableColumn(withIdentifier: .init("Package")))
    let sizeColumn = try #require(packages.table.tableColumn(withIdentifier: .init("Size")))
    sizeColumn.width = 55
    packageColumn.width = 180
    packages.table.moveColumn(packages.table.column(withIdentifier: .init("Size (MiB)")), toColumn: 1)
    packages.table.sortDescriptors = [NSSortDescriptor(key: "Installed", ascending: false)]

    let reopened = makePackagesView(autosaveName: autosaveName)
    #expect(reopened.table.tableColumns.first { $0.title == "Size (MiB)" }?.isHidden == false)
    #expect(reopened.table.tableColumns.prefix(2).map(\.title) == ["Package", "Size (MiB)"])
    #expect(reopened.table.tableColumn(withIdentifier: .init("Size"))?.width == 55)
    #expect(reopened.table.tableColumn(withIdentifier: .init("Package"))?.width == 180)
    #expect(reopened.table.sortDescriptors == [NSSortDescriptor(key: "Installed", ascending: false)])
}

@Test @MainActor func packageToolbarRestoresInfoAndDependencyFilter() throws {
    let autosaveName = UUID().uuidString
    let packages = makePackagesView(autosaveName: autosaveName)
    defer {
        packages.table.autosaveName = nil
        UserDefaults.standard.removeObject(forKey: "\(autosaveName)HideDependencies")
        UserDefaults.standard.removeObject(forKey: "\(autosaveName)ShowInfo")
    }
    let filter = try #require(packages.filterItem.view as? NSButton)
    let info = try #require(packages.toolbarItems.last as? NSToolbarItemGroup)
    #expect(filter.state == .on)
    #expect(info.isSelected(at: 0))
    #expect(packages.view.subviews.contains { $0 is NSHostingView<PackageInspector> })
    filter.clickForTest()
    info.setSelected(false, at: 0)
    #expect(NSApp.sendAction(try #require(info.action), to: info.target, from: info))

    let reopened = makePackagesView(autosaveName: autosaveName)
    let reopenedInfo = try #require(reopened.toolbarItems.last as? NSToolbarItemGroup)
    #expect((reopened.filterItem.view as? NSButton)?.state == .off)
    #expect(!reopenedInfo.isSelected(at: 0))
    #expect(!reopened.view.subviews.contains { $0 is NSHostingView<PackageInspector> })

    reopenedInfo.setSelected(true, at: 0)
    #expect(NSApp.sendAction(try #require(reopenedInfo.action), to: reopenedInfo.target, from: reopenedInfo))
    let visible = makePackagesView(autosaveName: autosaveName)
    #expect((visible.toolbarItems.last as? NSToolbarItemGroup)?.isSelected(at: 0) == true)
    #expect(visible.view.subviews.contains { $0 is NSHostingView<PackageInspector> })
}

@Test @MainActor func outdatedColumnShowsOnlyAvailableVersions() throws {
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"a","version":"1"},{"name":"b","version":"3"}]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"a","installed":"1","latest":"1.1","status":"available"},{"name":"b","installed":"3","latest":"3","status":"current"}]}"#.utf8)
    packages.apply(snapshot)
    let column = try #require(packages.table.tableColumn(withIdentifier: .init("Outdated")))
    #expect(column.isHidden)
    for (index, expected) in ["1.1", ""].enumerated() {
        let cell = try #require(packages.tableView(packages.table, viewFor: column, row: index) as? NSTableCellView)
        #expect(cell.textField?.stringValue == expected)
    }
    packages.table.sortDescriptors = [try #require(column.sortDescriptorPrototype)]
    #expect(packages.displayedRows.map(\.name) == ["b", "a"])
}

@Test @MainActor func packageMetadataColumnsDecodeDisplayAndSortNumerically() throws {
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"a","version":"1","size":"10456000","installedAt":"100000","requestedBy":"parent"},{"name":"b","version":"1","size":"524288","installedAt":"200000"}],"explicit":["a","b"]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"a","installed":"1","latest":"2","majorUpgradeDeadline":1,"status":"available","license":"MIT"}]}"#.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.first?.installReason == "Installed explicitly")
    #expect(packages.rows.first?.size == 10456000)
    #expect(packages.rows.first?.installedAt == Date(timeIntervalSince1970: 100000))
    for (title, text) in [("Requested by", "parent"), ("Install type", "Explicit"), ("License", "MIT"), ("Latest version", "2"), ("Status", "2 available")] {
        let column = try #require(packages.table.tableColumns.first { $0.title == title })
        let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
        #expect(cell.textField?.stringValue == text)
    }
    let size = try #require(packages.table.tableColumn(withIdentifier: .init("Size")))
    #expect(size.headerCell.alignment == .right)
    var numberEdges: [CGFloat] = []
    for (index, expected) in [(0, "10 MB"), (1, "524 kB")] {
        let cell = try #require(packages.tableView(packages.table, viewFor: size, row: index) as? NSTableCellView)
        let value = try #require(cell.textField?.attributedStringValue)
        let storage = NSTextStorage(attributedString: value)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 85, height: 40))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let space = layout.glyphIndexForCharacter(at: value.length - 3)
        numberEdges.append(layout.lineFragmentRect(forGlyphAt: space, effectiveRange: nil).minX
                           + layout.location(forGlyphAt: space).x)
        #expect(value.attribute(.font, at: value.length - 1, effectiveRange: nil) as? NSFont == .systemFont(ofSize: 13))
        #expect(value.string == expected)
        #expect(value.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor)
        #expect(value.attribute(.foregroundColor, at: value.length - 2, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
        #expect(value.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == .monospacedDigitSystemFont(ofSize: 13, weight: .regular))
        let paragraph = value.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        #expect(paragraph?.alignment == .right)
    }
    #expect(abs(numberEdges[0] - numberEdges[1]) < 1)
    let mib = try #require(packages.table.tableColumn(withIdentifier: .init("Size (MiB)")))
    let oneDecimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
    for (index, expected) in [(0, 10.0), (1, 0.5)] {
        let cell = try #require(packages.tableView(packages.table, viewFor: mib, row: index) as? NSTableCellView)
        #expect(cell.textField?.stringValue == expected.formatted(oneDecimal))
    }
    for column in [size, mib] {
        packages.table.sortDescriptors = [try #require(column.sortDescriptorPrototype)]
        #expect(packages.rows.map(\.name) == ["b", "a"])
    }
    packages.table.sortDescriptors = [NSSortDescriptor(key: "Installed on", ascending: true)]
    #expect(packages.rows.map(\.name) == ["a", "b"])
    snapshot.inventory = Data(#"{"packages":[{"name":"legacy","version":"1"}]}"#.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.first?.installReason == nil)
    #expect(packages.rows.first?.size == nil)
    #expect(packages.rows.first?.installedAt == nil)
}

@Test @MainActor func packageSizePrecisionChangesAtDecimalMegabyteThresholds() throws {
    let packages = makePackagesView()
    let column = try #require(packages.table.tableColumn(withIdentifier: .init("Size")))
    let oneDecimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
    for (bytes, expected) in [(1_000_000, 1.0.formatted(oneDecimal) + " MB"),
                              (9_860_000, 9.9.formatted(oneDecimal) + " MB"),
                              (10_000_000, "10 MB")] {
        var package = row("test")
        package.size = Int64(bytes)
        packages.rows = [package]
        let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
        #expect(cell.textField?.stringValue == expected)
    }
}

@Test @MainActor func packageTotalSizeCountsSharedAndHiddenDependenciesOnce() throws {
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"""
        {"packages":[
          {"name":"app","version":"1","size":"1000"},
          {"name":"left","version":"1","size":"2000","requestedBy":"app"},
          {"name":"right","version":"1","size":"3000","requestedBy":"app"},
          {"name":"shared","version":"1","size":"4000","requestedBy":"left, right"},
          {"name":"standalone","version":"1","size":"8000"}
        ],"explicit":["app","standalone"]}
        """#.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.first { $0.name == "shared" }?.installReason == "Installed as a dependency of left, right")
    let column = try #require(packages.table.tableColumn(withIdentifier: .init("Total Size")))
    #expect(column.isHidden)
    let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
    #expect(cell.textField?.stringValue == "10 kB")
    packages.table.sortDescriptors = [try #require(column.sortDescriptorPrototype)]
    #expect(packages.displayedRows.map(\.name) == ["standalone", "app"])
}

@Test @MainActor func deferredMajorCanBeSelectedForExplicitUpgrade() throws {
    startTestApplication()
    var targets: [PackagesView.Upgrade] = []
    let view = makePackagesView(performUpgrade: { selection, _ in targets = selection })
    view.majorUpgradePreferenceChanged(enabled: true)
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"new-major","version":"1"}],"explicit":["new-major"]}"#.utf8)
    snapshot.updates = Data(#"{"packages":[{"name":"new-major","installed":"1","latest":"2.0.0","status":"available","majorUpgradeDeadline":4102444800}]}"#.utf8)
    view.apply(snapshot)
    #expect(view.displayedRows.isEmpty)
    #expect(!view.canUpgradeOutdatedPackages)
    view.upgradeOutdatedPackages()
    #expect(targets.isEmpty)
    view.majorUpgradePreferenceChanged(enabled: false)
    #expect(view.canUpgradeOutdatedPackages)
    #expect(view.displayedRows.map(\.name) == ["new-major"])
    #expect(view.displayedRows.first?.footnoteMarks == "")
    view.majorUpgradePreferenceChanged(enabled: true)
    #expect(!view.canUpgradeOutdatedPackages)
    try #require(view.filterItem.view as? NSButton).clickForTest()
    var deferred = try #require(view.displayedRows.first)
    #expect(deferred.deferredUntil != nil)
    let column = try #require(view.table.tableColumn(withIdentifier: .init("Package")))
    let cell = try #require(view.tableView(view.table, viewFor: column, row: 0) as? NSTableCellView)
    let label = try #require(cell.textField?.attributedStringValue)
    #expect(label.string == "new-major‡")
    #expect(label.attribute(.foregroundColor, at: label.length - 1, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
    deferred.customization = "IrnBru provides a launcher."
    #expect(deferred.footnoteMarks == "†‡")
    view.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    view.upgradeSelectedOrAll()
    #expect(targets == [.bottle("new-major")])
}

@Test @MainActor func updateFailureShowsCatalogDescriptionAndVisibleError() throws {
    let packages = makePackagesView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = packages.view
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"ack","version":"3.10.0"}]}"#.utf8)
    snapshot.errors["updates"] = "Homebrew update check failed."
    packages.apply(snapshot, installerStatus: .enabled)
    packages.view.layoutSubtreeIfNeeded()
    #expect(packages.rows.first?.description.isEmpty == false)
    func label(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue.contains("Homebrew update check failed.") { return field }
        return view.subviews.lazy.compactMap { label(in: $0) }.first
    }
    let error = try #require(label(in: packages.view))
    #expect(packages.summaryLabels.contains("Update check failed"))
    #expect(error.visibleRect.width > 0)
    #expect(error.visibleRect.height > 0)
}

@Test @MainActor func packageColumnsShowSourceAndSortByUnqualifiedName() throws {
    startTestApplication()
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data("""
        {"packages":[
            {"name":"formula.openai.tools.tart","source":"openai/tools","version":"1"},
            {"name":"formula.anomalyco.tap.opencode","source":"anomalyco/tap","version":"1",
             "tapDescription":"Evaluated at installation","tapHomepage":"https://example.org/opencode",
             "tapRevision":"1111111111111111111111111111111111111111"},
            {"name":"npm.@openai+codex","source":"npm","version":"1"},
            {"name":"curl","source":"homebrew/core","version":"1"},
            {"name":"rustup.stable","source":"rustup","version":"1.85.0"},
            {"name":"rustup.1.84.1","source":"rustup","version":"1.84.1"},
            {"name":"npm.acorn","source":"npm","version":"1"}
        ]}
        """.utf8)
    packages.apply(snapshot)
    func value(_ title: String, _ index: Int) throws -> NSAttributedString {
        let column = try #require(packages.table.tableColumn(withIdentifier: .init(title)))
        let cell = try #require(packages.tableView(packages.table, viewFor: column, row: index) as? NSTableCellView)
        return try #require(cell.textField?.attributedStringValue)
    }

    let expected = [
        ("npm/", "@openai/codex", "npm registry"), ("npm/", "acorn", "npm registry"),
        ("", "curl", "Homebrew core"), ("anomalyco/tap/", "opencode", "anomalyco/tap"),
        ("rustup/", "rust@1.84.1", "rustup"),
        ("rustup/", "rust@stable", "rustup"), ("openai/tools/", "tart", "openai/tools"),
    ]
    for (index, (prefix, name, source)) in expected.enumerated() {
        let package = try value("Package", index)
        #expect(package.string == prefix + name)
        #expect(try value("Formula Name", index).string == name)
        #expect(try value("Source", index).string == source)
        if name == "opencode" {
            #expect(try value("Description", index).string == "Evaluated at installation")
            #expect(packages.displayedRows[index].tapHomepage?.absoluteString == "https://example.org/opencode")
        }
        for offset in 0..<prefix.utf16.count {
            #expect(package.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
            #expect(package.attribute(.font, at: offset, effectiveRange: nil) as? NSFont == NSFont.systemFont(ofSize: 13))
        }
        #expect(package.attribute(.foregroundColor, at: prefix.utf16.count, effectiveRange: nil) as? NSColor == .labelColor)
        #expect(package.attribute(.font, at: prefix.utf16.count, effectiveRange: nil) as? NSFont == NSFont.systemFont(ofSize: 13))
    }
    packages.table.sortDescriptors = [NSSortDescriptor(key: "Formula Name", ascending: false)]
    #expect(packages.displayedRows.map(\.formulaName) == expected.reversed().map { $0.1 })
}

@Test @MainActor func installedSourceUsesReceiptDistribution() {
    startTestApplication()
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data("""
        {"packages":[
            {"name":"mise","version":"1","source":"homebrew/core","distribution":"vendor"},
            {"name":"uv","version":"1","source":"homebrew/core"}
        ]}
        """.utf8)
    packages.apply(snapshot)
    #expect(packages.rows.first { $0.name == "mise" }?.source == "Vendor")
    #expect(packages.rows.first { $0.name == "uv" }?.source == "Homebrew core")
}

@Test @MainActor func customizationFootnoteMarksOnlyThePackageDisplayName() throws {
    startTestApplication()
    let packages = makePackagesView()
    var snapshot = PackageSnapshot()
    snapshot.inventory = Data(#"{"packages":[{"name":"rustup","version":"1","customization":"IrnBru provides the launchers."}]}"#.utf8)
    packages.apply(snapshot)
    let row = try #require(packages.rows.first)
    #expect(row.formulaName == "rustup")
    #expect(row.customization == "IrnBru provides the launchers.")
    let column = try #require(packages.table.tableColumn(withIdentifier: .init("Package")))
    let cell = try #require(packages.tableView(packages.table, viewFor: column, row: 0) as? NSTableCellView)
    let value = try #require(cell.textField?.attributedStringValue)
    #expect(value.string == "rustup†")
    #expect(value.attribute(.foregroundColor, at: value.length - 1, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
}
