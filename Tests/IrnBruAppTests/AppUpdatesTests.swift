import AppKitTestSupport
import AppKit
import Testing
@testable import IrnBruApp

@Test @MainActor func installationSheetEndsBeforeRelaunchOrOnFailure() async throws {
    startTestApplication()
    let updates = AppUpdates()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.orderBack(nil)
    defer {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        window.orderOut(nil)
    }

    do {
        try await updates.withInstallationSheet(in: window) {
            #expect(updates.isInstalling)
            window.attachedSheet?.cancelOperation(nil)
            #expect(window.attachedSheet != nil)
            throw CancellationError()
        }
        Issue.record("Installation failure was swallowed")
    } catch is CancellationError {}
    #expect(!updates.isInstalling)
    #expect(window.attachedSheet == nil)

    try await updates.withInstallationSheet(in: window) {
        #expect(updates.isInstalling)
        #expect(window.attachedSheet != nil)
    }
    #expect(!updates.isInstalling)
    #expect(window.attachedSheet == nil)
}
