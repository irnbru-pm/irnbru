import AppKitTestSupport
import AppKit
import IrnBruCore
import SwiftUI
import Testing
@testable import IrnBruApp

@Test @MainActor func serviceActionsFollowTheServicesPageAndSelection() throws {
    startTestApplication()
    let preference = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: preference)
    defer { UserDefaults.standard.set(saved, forKey: preference) }
    UserDefaults.standard.set("Services", forKey: preference)

    let model = ServicesModel { _ in nil }
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("Services", "gearshape.2", [NSHostingView(rootView: FormulaServicesView(model: model))]),
    ])
    navigation.serviceToolbarItems = model.toolbarItems
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
                          styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.splitView.autosaveName = nil
    navigation.installToolbar(on: window)
    let toolbar = try #require(window.toolbar)
    let identifiers = model.toolbarItems.map(\.itemIdentifier)
    #expect(toolbar.items.suffix(5).map(\.itemIdentifier) == [.flexibleSpace] + identifiers)
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    window.setContentSize(NSSize(width: 920, height: 620))
    navigation.splitView.layoutSubtreeIfNeeded()
    navigation.splitView.setPosition(180.5, ofDividerAt: 0)
    window.contentView?.superview?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    #expect(toolbar.visibleItems?.filter { identifiers.contains($0.itemIdentifier) }.map(\.itemIdentifier) == identifiers)
    #expect(model.toolbarItems.map(\.title) == ["Run for This Session", "Start at Login", "Restart and Start at Login", "Stop"])

    model.available = true
    model.rows = [
        FormulaServiceRow(name: "stopped", registered: false, loaded: false, pid: nil, exitCode: nil, eligible: true, issue: nil),
        FormulaServiceRow(name: "running", registered: true, loaded: true, pid: 42, exitCode: nil, eligible: true, issue: nil),
    ]
    #expect(model.toolbarItems.filter(model.validateToolbarItem).isEmpty)
    model.selection = "stopped"
    #expect(model.toolbarItems.map(model.validateToolbarItem) == [true, true, true, false])
    model.selection = "running"
    #expect(model.toolbarItems.map(model.validateToolbarItem) == [false, false, true, true])
    model.busy = true
    #expect(model.toolbarItems.filter(model.validateToolbarItem).isEmpty)

    navigation.selectPackages()
    #expect(!toolbar.items.contains { identifiers.contains($0.itemIdentifier) })
    let sidebar = try #require(navigation.splitViewItems.first?.viewController.view as? NSScrollView)
    let table = try #require(sidebar.documentView as? NSTableView)
    table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(toolbar.items.suffix(5).map(\.itemIdentifier) == [.flexibleSpace] + identifiers)
}
