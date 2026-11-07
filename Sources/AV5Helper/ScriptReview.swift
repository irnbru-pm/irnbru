import AppKit
import AV5Authorization

@MainActor final class ScriptReview: NSPanel, NSWindowDelegate {
    private let reviewText: String
    private let confirmTitle: String
    private var complete: ((Bool) -> Void)?
    private var expanded = false
    init(title: String, summary: String, details: String, confirm: String, slot: Int) {
        reviewText = details; confirmTitle = confirm
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 150), styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        self.title = title; isReleasedWhenClosed = false; hidesOnDeactivate = false; level = .floating; delegate = self
        let label = NSTextField(wrappingLabelWithString: summary)
        let buttons = NSStackView(views: [NSButton(title: "Deny", target: self, action: #selector(deny)), NSButton(title: "Review…", target: self, action: #selector(review))])
        install([label, buttons])
        if let screen = NSScreen.main { setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.maxX - 396, y: screen.visibleFrame.maxY - 16 - CGFloat(slot * 166))) }
    }
    private func install(_ views: [NSView]) {
        contentView?.subviews.forEach { $0.removeFromSuperview() }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
        contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -16), stack.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 16), stack.bottomAnchor.constraint(equalTo: contentView!.bottomAnchor, constant: -16)])
    }
    func answer(validate: @escaping () throws -> Void) async throws {
        let accepted = await withCheckedContinuation { continuation in
            complete = { continuation.resume(returning: $0) }; orderFrontRegardless()
        }
        guard accepted else { throw AuthorizationFailure("Denied or script review cancelled.") }
        try validate()
    }
    @objc private func review() {
        guard !expanded else { return }; expanded = true
        styleMask.remove(.nonactivatingPanel); styleMask.insert(.resizable)
        setContentSize(NSSize(width: 760, height: 600)); minSize = NSSize(width: 560, height: 400); center()
        let scroll = NSTextView.scrollableTextView()
        scroll.hasHorizontalScroller = false; scroll.borderType = .bezelBorder
        let text = scroll.documentView as! NSTextView
        text.isEditable = false; text.isSelectable = true; text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = reviewText; text.isHorizontallyResizable = false
        text.textContainer?.widthTracksTextView = true
        text.textContainer?.containerSize = NSSize(width: 720, height: CGFloat.greatestFiniteMagnitude)
        text.setAccessibilityLabel("Complete script review")
        let confirm = NSButton(title: confirmTitle, target: self, action: #selector(approve))
        install([scroll, NSStackView(views: [NSButton(title: "Cancel", target: self, action: #selector(deny)), confirm])])
        scroll.widthAnchor.constraint(equalTo: contentView!.widthAnchor, constant: -32).isActive = true
        NSApp.activate(); makeKeyAndOrderFront(nil)
    }
    func cancel() { finish(false) }
    private func finish(_ result: Bool) { let callback = complete; complete = nil; orderOut(nil); callback?(result) }
    @objc private func deny() { finish(false) }
    @objc private func approve() { if expanded { finish(true) } }
    func windowShouldClose(_ sender: NSWindow) -> Bool { finish(false); return false }
}
