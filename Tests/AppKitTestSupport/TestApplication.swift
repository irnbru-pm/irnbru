import AppKit

// AppKit can order a hidden parent onto the desktop when a sheet opens.
// Catch both windows during their first display, including system-created
// alerts and popovers. AppKit still lays them out and tracks isVisible.
@MainActor private let installWindowObserver: Void = {
    _ = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { note in
        guard let window = note.object as? NSWindow else { return }
        MainActor.assumeIsolated {
            guard window.alphaValue != 0 else { return }
            window.animationBehavior = .none
            window.ignoresMouseEvents = true
            window.alphaValue = 0
        }
    }
}()

@MainActor package func startTestApplication() {
    _ = installWindowObserver
    _ = NSApplication.shared
}
