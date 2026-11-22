import AppKit
import Testing
@testable import IrnBruApp

@Test @MainActor func credentialToolSettingsAreVisibleInSeparateGroups() throws {
    _ = NSApplication.shared
    let credentials = NSView()
    let execution = NSView()
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid/source",
        protections: [], credentials: [credentials], execution: execution)

    #expect(page.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue } == ["Credentials", "Execution Control"])
    for controls in [credentials, execution] {
        let group = try #require(controls.superview as? NSStackView)
        #expect(page.arrangedSubviews.contains(group))
        #expect(group.arrangedSubviews == [controls])
        #expect(!controls.isHiddenOrHasHiddenAncestor)
        #expect(group.layer?.borderWidth == 0)
    }
}

@Test @MainActor func credentialToolToolbarFollowsSidebarSelection() throws {
    _ = NSApplication.shared
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("GitHub CLI", forKey: key)
    let github = CredentialToolPage(homepage: "https://example.invalid/github", source: "https://example.invalid/github/source",
        protections: [], credentials: [], execution: NSView())
    let awsCredentials = AWSCredentialView { nil }
    let aws = CredentialToolPage(homepage: "https://example.invalid/aws", source: "https://example.invalid/aws/source",
        protections: [], credentials: [awsCredentials.view], execution: NSView(), additionalToolbarItems: [awsCredentials.refreshItem])
    let ssh = SSHView { nil }
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("GitHub CLI", "terminal", [github]),
        ("AWS CLI", "cloud", [aws]),
        ("SSH Agent", "key", [ssh.view]),
        ("General", "gearshape", []),
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
        styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)

    #expect(window.title == "GitHub CLI")
    #expect(window.toolbar?.items.filter { $0.target === github }.map(\.label) == ["Homepage", "Source on GitHub"])
    navigation.selectTool("aws")
    #expect(window.title == "AWS CLI")
    #expect(window.toolbar?.items.contains(awsCredentials.refreshItem) == true)
    #expect(window.toolbar?.items.filter { $0.target === aws }.map(\.label) == ["Homepage", "Source on GitHub"])
    #expect(window.toolbar?.items.contains { $0.target === github } == false)
    navigation.selectTool("ssh")
    #expect(window.toolbar?.items.contains(awsCredentials.refreshItem) == false)
    let toolbar = try #require(window.toolbar)
    #expect(toolbar.items.map(\.itemIdentifier) == [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace])
    #expect(window.title == "SSH Agent" && window.titleVisibility == .visible)
    let card = try #require(ssh.view.arrangedSubviews.first as? NSStackView)
    let row = try #require(card.arrangedSubviews.first as? NSStackView)
    let toggle = try #require(row.arrangedSubviews.last as? NSSwitch)
    #expect(toggle.controlSize == .regular)
    #expect(toggle.window === window)
    navigation.selectGeneral()
    #expect(window.toolbar?.items.contains { $0.target === aws } == false)
}

@Test @MainActor func sidebarWidthSurvivesPageSelection() {
    _ = NSApplication.shared
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("Packages", forKey: key)
    let github = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid/source",
        protections: [], credentials: [], execution: NSView())
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("GitHub CLI", "terminal", [github]),
    ])
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1316, height: 800),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.contentViewController = navigation
    window.setContentSize(NSSize(width: 1316, height: 800))
    navigation.installToolbar(on: window)
    let split = navigation.splitView
    split.layoutSubtreeIfNeeded()
    split.setPosition(225, ofDividerAt: 0)
    split.layoutSubtreeIfNeeded()
    let sidebar = split.arrangedSubviews[0]
    #expect(abs(sidebar.frame.width - 225) <= 1)
    navigation.selectTool("gh")
    split.layoutSubtreeIfNeeded()
    #expect(abs(sidebar.frame.width - 225) <= 1)
    #expect(abs(github.frame.width - (github.enclosingScrollView!.contentSize.width - 56)) <= 1)
    split.setPosition(250, ofDividerAt: 0)
    split.layoutSubtreeIfNeeded()
    #expect(abs(sidebar.frame.width - 250) <= 1)
    navigation.selectPackages()
    split.layoutSubtreeIfNeeded()
    #expect(abs(sidebar.frame.width - 250) <= 1)
}

@Test @MainActor func secretsTableResizesWithWindow() throws {
    _ = NSApplication.shared
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("Credentials", forKey: key)
    let secrets = SecretsView { nil }
    let navigation = ToolNavigation(pages: [
        ("Secrets", "key.horizontal", [secrets.view]),
        ("General", "gearshape", []),
    ])
    navigation.secretsToolbarItems = [secrets.addItem, secrets.refreshItem]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 620),
        styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)
    window.setContentSize(NSSize(width: 1200, height: 620))
    navigation.view.layoutSubtreeIfNeeded()
    let scroll = try #require(secrets.view.subviews.compactMap { $0 as? NSScrollView }.first)
    #expect(scroll.borderType == .noBorder)
    #expect(scroll.frame.maxY == secrets.view.bounds.maxY)
    let initial = scroll.frame.size
    window.setContentSize(NSSize(width: 1500, height: 820))
    navigation.view.layoutSubtreeIfNeeded()
    #expect(scroll.frame.width > initial.width)
    #expect(scroll.frame.width == secrets.view.bounds.width)
    #expect(scroll.frame.height > initial.height)
    #expect((scroll.documentView as? NSTableView)?.tableColumns.first?.title == "Secret")
    #expect(window.toolbar?.items.contains(secrets.addItem) == true)
    #expect(window.toolbar?.items.contains(secrets.refreshItem) == true)
    navigation.selectGeneral()
    #expect(window.toolbar?.items.contains(secrets.refreshItem) == false)
}
