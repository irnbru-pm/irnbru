// Build with testable IrnBruApp and run as a GUI agent in a disposable Tart guest.
import AppKit
@preconcurrency import ScreenCaptureKit
@testable import IrnBruApp

@main @MainActor enum CredentialMigrationProbe {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        Task {
            do { try await run(); print("PASS"); exit(0) }
            catch { print("FAIL", error); exit(1) }
        }
        app.run()
    }

    static func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    static func run() async throws {
        var model = [CChar](repeating: 0, count: 128)
        var size = model.count
        guard sysctlbyname("hw.model", &model, &size, nil, 0) == 0,
              model.withUnsafeBufferPointer({ String(cString: $0.baseAddress!) }).hasPrefix("VirtualMac") else { throw CocoaError(.userCancelled) }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let discovery = OnboardingDiscovery(tools: [], formulae: [], notes: [], credentialPackages: ["awscli", "gh", "gcloud-cli"])
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let progress = OnboardingProgress(defaults: defaults)
        progress.step = .homebrew
        var installs = 0
        let wizard = Onboarding(peer: { nil }, install: { names, reply in
            installs += 1
            reply(names, nil)
        }, enableHelper: {}, defaults: defaults, discovery: discovery, hasLogin: { _ in true }, canImport: { _ in true },
           uninstallHomebrew: { _, names, _ in .init(removed: names) }, finished: {})
        wizard.updateHelperControls(status: .enabled, setupComplete: true)
        let window = wizard.window
        window.appearance = NSAppearance(named: .aqua)
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 588, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
        parent.center()
        parent.makeKeyAndOrderFront(nil)
        parent.beginSheet(window, completionHandler: nil)
        NSApp.activate()
        try await Task.sleep(for: .milliseconds(500))
        func button(_ title: String) throws -> NSButton {
            guard let button = views(window.contentView!).compactMap({ $0 as? NSButton }).first(where: { $0.title == title && $0.isEnabled }) else {
                throw CocoaError(.userCancelled)
            }
            return button
        }
        func click(_ title: String) throws {
            let item = try button(title)
            item.setNextState()
            item.sendAction(item.action, to: item.target)
        }
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(500))
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            let content = try await SCShareableContent.currentProcess
            guard let own = content.windows.first(where: { $0.windowID == parent.windowNumber }) else { throw CocoaError(.fileReadUnknown) }
            let filter = SCContentFilter(desktopIndependentWindow: own)
            let config = SCStreamConfiguration()
            config.width = Int(own.frame.width * window.backingScaleFactor)
            config.height = Int(own.frame.height * window.backingScaleFactor)
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name + ".png"))
            print(name, view.bounds, "install calls", installs)
        }
        try await capture("migration")
        try click("Review Migration…")
        try await Task.sleep(for: .milliseconds(450))
        guard let sheet = window.attachedSheet else { throw CocoaError(.userCancelled) }
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(450))
        guard progress.step == .tools, installs == 1, try button("Migrate Credentials").keyEquivalent == "\r" else {
            throw CocoaError(.userCancelled)
        }
        for title in ["AWS CLI", "GitHub CLI", "Google Cloud CLI"] {
            guard try button(title).state == .on else { throw CocoaError(.userCancelled) }
        }
        try await capture("credentials")
        window.appearance = NSAppearance(named: .darkAqua)
        try await capture("credentials-dark")
        try click("Skip")
        guard wizard.showingResults, installs == 1 else { throw CocoaError(.userCancelled) }
        parent.endSheet(window)
    }
}
