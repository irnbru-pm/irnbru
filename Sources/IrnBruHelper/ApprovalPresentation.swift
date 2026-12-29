import AppKit

@MainActor class ApprovalPresentation {
    static var shared = ApprovalPresentation()

    var keyWindow: NSWindow? { NSApp.keyWindow }

    func show(_ window: NSWindow, takingFocus: Bool) {
        if takingFocus { window.makeKeyAndOrderFront(nil) }
        else { window.orderFrontRegardless() }
    }

    func prepareModal(_ window: NSWindow) {
        NSApp.activate()
    }
}
