import AppKit
import Testing
@testable import IrnBruApp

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
