// Build with testable IrnBruApp and run as a GUI agent in a disposable Tart guest.
import AppKit
@preconcurrency import ScreenCaptureKit
@testable import IrnBruApp

@main @MainActor enum SignOutProbe {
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
        let bin = root.appendingPathComponent("Original CLI's")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let log = root.appendingPathComponent("calls")
        let profiles = root.appendingPathComponent("profiles")
        try "work\npersonal".write(to: profiles, atomically: true, encoding: .utf8)
        try Data().write(to: log)
        for name in ["aws", "gh", "gcloud"] {
            let text = """
            #!/bin/sh
            test -t 0 || exit 1
            echo "\(name) $*" >> \(SignOutTool.quote(log.path))
            if [ "\(name)" = aws ] && [ "$*" = "sso logout" ]; then
                : > \(SignOutTool.quote(profiles.path))
            fi
            echo "Fixture · \(name) $*"
            exit \(name == "gh" ? 1 : 0)
            """
            try text.write(to: bin.appendingPathComponent(name), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent(name).path)
        }
        var discovery = OnboardingDiscovery.scan(prefixes: [], paths: [bin.path])
        discovery.credentialPackages = ["awscli", "gh", "gcloud-cli"]
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let progress = OnboardingProgress(defaults: defaults)
        progress.step = .homebrew
        var installs = 0
        let wizard = Onboarding(peer: { nil }, install: { _, _ in installs += 1 }, enableHelper: {}, defaults: defaults, discovery: discovery, finished: {})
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
        guard progress.step == .tools && installs == 0 else { throw CocoaError(.userCancelled) }
        for title in ["AWS CLI", "GitHub CLI", "Google Cloud CLI"] { try click(title) }
        try await capture("review")
        try click("Copy Commands")
        let copied = NSPasteboard.general.string(forType: .string)
        guard copied == ["aws", "gh", "gcloud"].map({ SignOutTool.quote(bin.appendingPathComponent($0).resolvingSymlinksInPath().path) + " " + ["aws":"sso logout","gh":"auth logout","gcloud":"auth revoke"][$0]! }).joined(separator: "\n") else { print(copied ?? "empty"); throw CocoaError(.userCancelled) }
        try click("Run in Terminal")
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(200))
            if (try? button("Continue")) != nil { break }
        }
        window.appearance = NSAppearance(named: .darkAqua)
        parent.appearance = window.appearance
        NSApp.activate()
        try await capture("results")
        let calls = try String(contentsOf: log, encoding: .utf8)
        print(calls)
        guard calls == "aws sso logout\ngh auth logout\ngcloud auth revoke\n", installs == 0,
              try button("GitHub CLI").state == .on, try button("AWS CLI").state == .off else { throw CocoaError(.userCancelled) }
        guard try Data(contentsOf: profiles).isEmpty else { throw CocoaError(.userCancelled) }
        try click("Continue")
        guard installs == 1 else { throw CocoaError(.userCancelled) }
        parent.endSheet(window)
        try await Task.sleep(for: .milliseconds(500))

        // Cancel in the first fixture. No later command may run.
        let aws = bin.appendingPathComponent("aws")
        try "#!/bin/sh\nexit 130\n".write(to: aws, atomically: false, encoding: .utf8)
        let job = try SignOutRun([.aws, .gh].map { SignOutTool(package: $0, executable: discovery.originals[$0]) })
        defer { job.clean() }
        let process = Process()
        process.executableURL = job.script
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 130, job.exists("done"), !job.exists("gh") else { throw CocoaError(.userCancelled) }
        print("Cancellation stopped the second command")

        progress.step = .homebrew
        discovery.credentialPackages = ["awscli", "doctl", "railway"]
        let skip = Onboarding(peer: { nil }, install: { _, _ in installs += 1 }, enableHelper: {}, defaults: defaults, discovery: discovery, finished: {})
        let other = skip.window
        parent.beginSheet(other, completionHandler: nil)
        try await Task.sleep(for: .milliseconds(500))
        func controls() -> [NSButton] { views(other.contentView!).compactMap { $0 as? NSButton } }
        controls().first { $0.title == "Review Migration…" }?.performClick(nil)
        try await Task.sleep(for: .milliseconds(450))
        guard let picker = other.attachedSheet else { throw CocoaError(.userCancelled) }
        other.endSheet(picker, returnCode: .alertFirstButtonReturn)
        try await Task.sleep(for: .milliseconds(450))
        guard progress.step == .tools, installs == 1, controls().contains(where: { $0.title == "Railway CLI" && !$0.isEnabled }),
              controls().contains(where: { $0.title == "Run in Terminal" && !$0.isEnabled }) else { throw CocoaError(.userCancelled) }
        controls().first { $0.title == "Skip" && !$0.isHidden }?.performClick(nil)
        guard installs == 2, try String(contentsOf: log, encoding: .utf8) == calls else { throw CocoaError(.userCancelled) }
        print("Missing CLI disabled, skip resumed migration without running commands")
    }
}
