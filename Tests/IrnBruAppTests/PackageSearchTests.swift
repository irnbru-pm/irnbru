import AppKitTestSupport
import IrnBruUI

import AppKit

import Testing
@testable import IrnBruApp

@Test @MainActor func packageSearchRanksExactThenPrefixThenSubstring() {
    let names = ["libnode", "node-build", "node", "python"].map { PackageCatalog.Package(name: $0, desc: nil, homepage: nil) }
    #expect(PackageSearchView.matches(names, query: " NODE ") == ["node", "node-build", "libnode"])
    #expect(PackageSearchView.matches(names, query: "  ").isEmpty)
    #expect(PackageSearchView.matches(names, query: "missing").isEmpty)
    #expect(PackageSearchView.matches(names, query: "python") == ["python"])
}

@Test @MainActor func packageSearchUpdatesWhileTypingAndClearsSelection() {
    startTestApplication()
    let picker = PackageSearchView()
    picker.search.stringValue = "node"
    picker.show(packages: ["node", "node-build", "python"].map { .init(name: $0, desc: "A package", homepage: "https://example.com") })
    #expect(picker.results == ["node", "node-build"])
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(picker.selectedPackage == "node")
    var selection: String? = "node"
    picker.selectionChanged = { selection = $0 }
    picker.search.stringValue = "py"
    picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    #expect(picker.results == ["python"])
    #expect(picker.selectedPackage == nil)
    #expect(selection == nil)
    picker.search.stringValue = ""
    picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    #expect(picker.results.isEmpty)
}

@Test @MainActor func catalogRefreshKeepsCurrentSearchAndSelection() {
    startTestApplication()
    let picker = PackageSearchView()
    picker.search.stringValue = "node"
    picker.show(packages: [.init(name: "node", desc: "Old description", homepage: nil)])
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    picker.show(packages: [.init(name: "node", desc: "New description", homepage: nil),
                           .init(name: "node-build", desc: nil, homepage: nil)])
    #expect(picker.search.stringValue == "node")
    #expect(picker.results == ["node", "node-build"])
    #expect(picker.selectedPackage == "node")
}

@Test @MainActor func packageSearchResultsFillAvailableWidth() throws {
    startTestApplication()
    let picker = PackageSearchView(installedSources: ["node": "Homebrew core"])
    let window = NSWindow(contentRect: picker.bounds, styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = picker
    picker.search.stringValue = "node"
    picker.show(packages: [.init(name: "node", desc: "Open-source, cross-platform JavaScript runtime environment", homepage: "https://nodejs.org/")])
    for width in [520.0, 640.0, 420.0] {
        window.setContentSize(NSSize(width: width, height: 430))
        picker.layoutSubtreeIfNeeded()
        let scroll = try #require(picker.table.enclosingScrollView)
        #expect(abs(scroll.frame.width - picker.bounds.width) < 2)
        #expect(abs(picker.table.frame.width - scroll.contentSize.width) < 2)
        let cell = try #require(picker.table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        #expect(cell.frame.width > scroll.contentSize.width - 40)
        let information = try #require(cell.subviews.first { $0 is IrnBruUI.PackageInformationView })
        #expect(information.frame.width > cell.bounds.width - 20)
        let homepage = try #require(information.subviews.compactMap { $0 as? NSButton }.first)
        #expect(homepage.frame.width <= 28)
        #expect(information.bounds.maxX - homepage.frame.maxX <= 12)
        #expect(homepage.image != nil)
        #expect(homepage.accessibilityLabel() == "Homepage: https://nodejs.org/")
        let description = try #require(information.subviews.compactMap { $0 as? NSTextField }.first)
        #expect(description.frame.width > cell.bounds.width - 40)
    }
}

@Test @MainActor func installedSearchResultsCannotBeReviewed() throws {
    startTestApplication()
    let picker = PackageSearchView(installedSources: ["node": "Homebrew core"])
    picker.search.stringValue = "node"
    picker.show(packages: ["node", "node-build"].map { .init(name: $0, desc: "Description", homepage: "https://example.com") })
    let review = NSButton()
    picker.selectionChanged = { review.isEnabled = $0 != nil }
    picker.table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    #expect(review.isEnabled)
    #expect(picker.packageToInstall == "node-build")
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(!review.isEnabled)
    #expect(picker.packageToInstall == nil)
    let cell = try #require(picker.tableView(picker.table, viewFor: picker.table.tableColumns[0], row: 0) as? NSTableCellView)
    #expect(cell.textField?.stringValue == "node  Homebrew core · Installed")
    #expect(picker.table.rowHeight <= 56)
    let information = try #require(cell.subviews.first { $0 is PackageInformationView })
    let description = try #require(information.subviews.compactMap { $0 as? NSTextField }.first)
    let homepage = try #require(information.subviews.compactMap { $0 as? NSButton }.first)
    #expect(description.maximumNumberOfLines == 1)
    let title = try #require(cell.textField)
    #expect(abs(homepage.frame.midY - title.frame.midY) <= 2)
    let descriptionTop = cell.convert(description.frame, from: information).maxY
    #expect((0...3).contains(title.frame.minY - descriptionTop))
}

@Test @MainActor func executableMatchesRankAboveNamePrefixes() {
    let packages: [PackageCatalog.Package] = [
        .init(name: "aws-amplify", desc: nil, homepage: nil),
        .init(name: "awscli", desc: nil, homepage: nil, executables: ["aws", "aws_completer"]),
        .init(name: "ripgrep", desc: nil, homepage: nil, executables: ["rg"]),
        .init(name: "rg-tools", desc: nil, homepage: nil),
    ]
    #expect(PackageSearchView.matches(packages, query: " AWS ") == ["awscli", "aws-amplify"])
    #expect(PackageSearchView.matches(packages, query: "rg") == ["ripgrep", "rg-tools"])
    #expect(PackageSearchView.matches(packages, query: "aws_c") == ["awscli"])
    #expect(PackageSearchView.matches(packages, query: "completer") == ["awscli"])
    let exactName = PackageCatalog.Package(name: "aws", desc: nil, homepage: nil)
    #expect(PackageSearchView.matches(packages + [exactName], query: "aws") == ["aws", "awscli", "aws-amplify"])
}

@Test @MainActor func installedAWSCLICannotBeSelectedForInstallation() {
    startTestApplication()
    let picker = PackageSearchView(installedSources: ["awscli": "IrnBru Isotope"])
    picker.search.stringValue = "awscli"
    picker.show(packages: [.init(name: "awscli", desc: "AWS CLI", homepage: nil)])
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(picker.selectedPackage == "awscli")
    #expect(picker.packageToInstall == nil)
}

@Test @MainActor func packageDiscoveryYieldsToSearchAndReturnsWhenCleared() throws {
    startTestApplication()
    let feed = Data("""
        {"schema":1,"recentlyDiscovered":[{"provider":"brew","packageKey":"brew:new"}],
         "trending":[{"provider":"brew","packageKey":"brew:node"},
                     {"provider":"brew","packageKey":"brew:new"},
                     {"provider":"cask","packageKey":"cask:app"},
                     {"provider":"brew","packageKey":"brew:tapped","tap":"example/tools"},
                     {"provider":"brew","packageKey":"brew:missing"}]}
        """.utf8)
    let names = try PackageDiscovery.names(in: feed)
    #expect(names == ["new", "node", "missing"])
    let picker = PackageSearchView(installedSources: ["new": "Homebrew core"])
    picker.show(suggestions: names)
    picker.show(packages: ["node", "new", "python"].map { .init(name: $0, desc: nil, homepage: nil) })
    #expect(picker.results == ["new", "node"])
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(picker.packageToInstall == nil)
    picker.search.stringValue = "py"
    picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    picker.show(suggestions: ["node"])
    #expect(picker.results == ["python"])
    #expect(picker.packageToInstall == "python")
    picker.search.stringValue = ""
    picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    #expect(picker.results == ["node"])
    #expect(picker.selectedPackage == nil)
}

@Test @MainActor func firebaseInstallAliasesShareOneResult() {
    startTestApplication()
    let picker = PackageSearchView(installedSources: ["firebase-cli": "IrnBru Isotope"])
    picker.show(packages: [.init(name: "firebase-cli", desc: nil, homepage: nil),
                           .init(name: "firebase-helper", desc: nil, homepage: nil)])
    for query in ["firebase", "firebase-cli", "firebase-tools"] {
        picker.search.stringValue = query
        picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        #expect(picker.results == (query == "firebase" ? ["firebase-cli", "firebase-helper"] : ["firebase-cli"]))
        picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        #expect(picker.selectedPackage == "firebase-cli")
        #expect(picker.packageToInstall == nil)
    }
    picker.search.stringValue = ""
    picker.show(suggestions: ["firebase-cli", "firebase"])
    #expect(picker.results == ["firebase-cli"])
}

@Test @MainActor func cloudflarePackageNameDoesNotShadowHomebrewsCf() {
    let picker = PackageSearchView(installedSources: ["cloudflare-cli": "IrnBru Isotope"])
    picker.show(packages: [.init(name: "cf", desc: "Timestamp formatter", homepage: nil, executables: ["cf"])])
    picker.search.stringValue = "cf"
    picker.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
    #expect(picker.results == ["cf", "cloudflare-cli"])
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(picker.packageToInstall == "cf")
}

@Test @MainActor func versionedPackagesFollowExactAliasInDescendingVersionOrder() {
    let packages: [PackageCatalog.Package] = [
        .init(name: "python@3.9", desc: nil, homepage: nil),
        .init(name: "pyenv", desc: nil, homepage: nil, executables: ["python"]),
        .init(name: "python@3.14", desc: nil, homepage: nil),
        .init(name: "python-build", desc: nil, homepage: nil),
        .init(name: "python@3.13", desc: nil, homepage: nil, aliases: ["python"]),
    ]
    #expect(PackageSearchView.matches(packages, query: " PYTHON ") ==
        ["python@3.13", "python@3.14", "python@3.9", "pyenv", "python-build"])
}

@Test @MainActor func pythonAliasRanksFirstAndInstallsCanonicalFormula() throws {
    startTestApplication()
    let cache = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let packages = try PackageCatalog.local(cacheURL: cache).packages
    let python = try #require(packages.first { $0.aliases?.contains("python") == true })
    let picker = PackageSearchView()
    picker.search.stringValue = " PYTHON "
    picker.show(packages: packages + [.init(name: "another-provider", desc: nil, homepage: nil, executables: ["python"])])
    #expect(picker.results.first == python.name)
    let cell = try #require(picker.tableView(picker.table, viewFor: picker.table.tableColumns[0], row: 0) as? NSTableCellView)
    #expect(cell.textField?.stringValue.contains("alias python ·") == true)
    picker.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    #expect(picker.packageToInstall == python.name)
}

@Test @MainActor func vendorSearchShowsPlannedOrInstalledDistribution() throws {
    startTestApplication()
    for name in ["mise", "uv"] {
        for installed in [nil, "Homebrew core", "Vendor"] {
            let picker = PackageSearchView(installedSources: installed.map { [name: $0] } ?? [:])
            picker.search.stringValue = name
            picker.show(packages: [.init(name: name, desc: nil, homepage: nil)])
            let cell = try #require(picker.tableView(picker.table, viewFor: nil, row: 0) as? NSTableCellView)
            let expected = installed.map { $0 + " · Installed" } ?? "Vendor"
            #expect(cell.textField?.stringValue == name + "  " + expected)
        }
    }
}

@Test @MainActor func rustSearchResultUsesInstallRouteOrExistingSource() throws {
    startTestApplication()
    for (installed, expected) in [
        (nil, "Homebrew core"),
        ("Homebrew core", "Homebrew core · Installed"), ("rustup", "rustup · Installed")
    ] {
        let picker = PackageSearchView(installedSources: installed.map { ["rust": $0] } ?? [:])
        picker.search.stringValue = "rust"
        picker.show(packages: ["rust", "rust-analyzer"].map { .init(name: $0, desc: nil, homepage: nil) })
        func title(_ row: Int) throws -> String? {
            let cell = try #require(picker.tableView(picker.table, viewFor: picker.table.tableColumns[0], row: row) as? NSTableCellView)
            return cell.textField?.stringValue
        }
        #expect(try title(0) == "rust  " + expected)
        #expect(try title(1) == "rust-analyzer  Homebrew core")
    }
}

@Test @MainActor func packageSearchDisplaysCatalogVersionsAndInstallsCanonicalName() throws {
    startTestApplication()
    let picker = PackageSearchView()
    picker.search.stringValue = "node"
    picker.show(packages: [.init(name: "node", desc: nil, homepage: nil, aliases: ["npm", "node@26"]),
                           .init(name: "node@24", desc: nil, homepage: nil)])
    for (row, displayName) in ["node@26", "node@24"].enumerated() {
        let cell = try #require(picker.tableView(picker.table, viewFor: nil, row: row) as? NSTableCellView)
        let title = try #require(cell.textField?.attributedStringValue)
        #expect(title.string == displayName + "  Homebrew core")
        #expect(title.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != .secondaryLabelColor)
        for index in 4..<7 {
            #expect(title.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor == .secondaryLabelColor)
        }
        picker.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        #expect(picker.packageToInstall == (row == 0 ? "node" : "node@24"))
    }
}
