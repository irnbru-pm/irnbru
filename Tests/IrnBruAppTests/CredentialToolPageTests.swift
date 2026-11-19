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

@Test @MainActor func credentialToolToolbarFollowsSidebarSelection() {
    _ = NSApplication.shared
    let key = "selectedNavigationPage"
    let saved = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(saved, forKey: key) }
    UserDefaults.standard.set("GitHub CLI", forKey: key)
    let github = CredentialToolPage(homepage: "https://example.invalid/github", source: "https://example.invalid/github/source",
        protections: [], credentials: [], execution: NSView(), installation: [])
    let aws = CredentialToolPage(homepage: "https://example.invalid/aws", source: "https://example.invalid/aws/source",
        protections: [], credentials: [], execution: NSView(), installation: [])
    let navigation = ToolNavigation(pages: [
        ("Packages", "shippingbox", [NSView()]),
        ("GitHub CLI", "terminal", [github]),
        ("AWS CLI", "cloud", [aws]),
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
    #expect(window.toolbar?.items.filter { $0.target === aws }.map(\.label) == ["Homepage", "Source on GitHub"])
    #expect(window.toolbar?.items.contains { $0.target === github } == false)
    navigation.selectGeneral()
    #expect(window.toolbar?.items.contains { $0.target === aws } == false)
}
