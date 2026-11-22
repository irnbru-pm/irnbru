import AppKit
import Testing
@testable import IrnBruApp

@Test @MainActor func credentialToolSettingsAreVisibleInSeparateGroups() throws {
    _ = NSApplication.shared
    let credentials = NSView()
    let execution = NSView()
    let page = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid/source",
        protections: [], credentials: [credentials], execution: execution, installation: [])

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
        protections: [], credentials: [], execution: NSView(), installation: [])
    let aws = CredentialToolPage(homepage: "https://example.invalid/aws", source: "https://example.invalid/aws/source",
        protections: [], credentials: [], execution: NSView(), installation: [])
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
    navigation.sshToolbarItems = [ssh.enableItem]
    navigation.installToolbar(on: window)

    #expect(window.title == "GitHub CLI")
    #expect(window.toolbar?.items.filter { $0.target === github }.map(\.label) == ["Homepage", "Source on GitHub"])
    navigation.selectTool("aws")
    #expect(window.title == "AWS CLI")
    #expect(window.toolbar?.items.filter { $0.target === aws }.map(\.label) == ["Homepage", "Source on GitHub"])
    #expect(window.toolbar?.items.contains { $0.target === github } == false)
    navigation.selectTool("ssh")
    let toolbar = try #require(window.toolbar)
    let sshOrder = toolbar.items.map(\.itemIdentifier)
    #expect(sshOrder.suffix(3) == [.sidebarTrackingSeparator, ssh.enableItem.itemIdentifier, .flexibleSpace])
    #expect(sshOrder == navigation.toolbarDefaultItemIdentifiers(toolbar))
    #expect(window.title == "SSH Agent" && window.titleVisibility == .hidden)
    window.displayIfNeeded()
    let container = try #require(ssh.enableItem.view as? NSStackView)
    container.layoutSubtreeIfNeeded()
    let title = try #require(container.arrangedSubviews.first as? NSTextField)
    let toggle = try #require(container.arrangedSubviews.last as? NSSwitch)
    window.contentView?.superview?.layoutSubtreeIfNeeded()
    let detail = navigation.splitView.arrangedSubviews[1]
    let switchOffset = toggle.convert(toggle.bounds, to: detail).minX
    #expect(title.stringValue == window.title)
    #expect((0...12).contains(toggle.frame.minX - title.frame.maxX))
    #expect((1...200).contains(switchOffset))
    #expect((1...40).contains(toggle.frame.width))
    #expect((1...20).contains(toggle.frame.height))
    navigation.selectGeneral()
    #expect(window.toolbar?.items.contains(ssh.enableItem) == false)
    #expect(window.toolbar?.items.contains { $0.target === aws } == false)
}

@Test @MainActor func sidebarWidthSurvivesPageSelection() {
    _ = NSApplication.shared
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("Packages", forKey: key)
    let github = CredentialToolPage(homepage: "https://example.invalid", source: "https://example.invalid/source",
        protections: [], credentials: [], execution: NSView(), installation: [])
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

@Test @MainActor func credentialsTableResizesWithWindow() throws {
    _ = NSApplication.shared
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("Credentials", forKey: key)
    let secrets = SecretsView { nil }
    let navigation = ToolNavigation(pages: [
        ("Credentials", "key.horizontal", [secrets.view]),
        ("General", "gearshape", []),
    ])
    navigation.secretsToolbarItems = [secrets.refreshItem]
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 620),
        styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.contentViewController = navigation
    navigation.installToolbar(on: window)
    window.setContentSize(NSSize(width: 1200, height: 620))
    navigation.view.layoutSubtreeIfNeeded()
    let scroll = try #require(secrets.view.subviews.compactMap { $0 as? NSScrollView }.first)
    let initial = scroll.frame.size
    window.setContentSize(NSSize(width: 1500, height: 820))
    navigation.view.layoutSubtreeIfNeeded()
    #expect(scroll.frame.width > initial.width)
    #expect(scroll.frame.width == secrets.view.bounds.width)
    #expect(scroll.frame.height > initial.height)
    #expect(window.toolbar?.items.contains(secrets.refreshItem) == true)
    navigation.selectGeneral()
    #expect(window.toolbar?.items.contains(secrets.refreshItem) == false)
}
