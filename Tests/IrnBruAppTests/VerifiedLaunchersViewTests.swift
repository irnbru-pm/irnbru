import AppKit
import Testing
@testable import IrnBruApp
@testable import IrnBruAuthorization

@Test @MainActor func launcherTableShowsSettingsAndKeepsSelectionByIdentity() throws {
    _ = NSApplication.shared
    let page = VerifiedLaunchersView { nil }
    let scroll = try #require(page.view.arrangedSubviews.first as? NSScrollView)
    let table = try #require(scroll.documentView as? NSTableView)
    var snapshot = LauncherSettingsSnapshot(settings: LauncherSettings(), known: ["b": "Bravo", "c": "Charlie"], legacyDetached: ["b"])
    var launcher = LauncherPreferences(name: "Charlie", path: "")
    launcher.detached = true
    launcher.helpers = ["Contents/MacOS/tool": "tool"]
    snapshot.settings.launchers["c"] = launcher
    page.present(snapshot)
    func value(_ row: Int, _ column: Int) -> String? {
        (page.tableView(table, viewFor: table.tableColumns[column], row: row) as? NSTextField)?.stringValue
    }
    #expect(table.numberOfRows == 2)
    #expect(value(0, 2) == "Varies by gate")
    #expect(value(1, 1) == "1")
    #expect(value(1, 2) == "Allowed")
    table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    snapshot.known["a"] = "Alpha"
    page.present(snapshot)
    #expect(value(table.selectedRow, 0) == "Charlie")
    page.invalidate()
    #expect(scroll.isHidden)
    #expect(table.numberOfRows == 0)
}
