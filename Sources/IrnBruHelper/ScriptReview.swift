import AppKit
import IrnBruAuthorization

@MainActor final class ScriptReview: NSPanel, NSWindowDelegate {
    private let reviewText: String
    private let confirmTitle: String
    private let blessing: ScriptBlessing
    private let previous: Data?
    private var complete: ((Bool) -> Void)?
    private var expanded = false
    init(title: String, summary: String, details: String, blessing: ScriptBlessing, previous: Data?, confirm: String, slot: Int) {
        reviewText = details; confirmTitle = confirm
        self.blessing = blessing; self.previous = previous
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
            ApprovalChime.play()
        }
        guard accepted else { throw AuthorizationFailure("Denied or script review cancelled.") }
        try validate()
    }
    @objc private func review() {
        guard !expanded else { return }; expanded = true
        styleMask.remove(.nonactivatingPanel); styleMask.insert(.resizable)
        setContentSize(NSSize(width: 720, height: previous == nil ? 620 : 680))
        minSize = NSSize(width: 560, height: 440); center()
        let heading = NSTextField(labelWithString: URL(fileURLWithPath: blessing.path).lastPathComponent)
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: previous == nil
            ? "Review before granting durable script authority."
            : "Review every change before replacing the invalidated Blessing.")
        subtitle.textColor = .secondaryLabelColor
        if confirmTitle == "Revoke Irn Script" { subtitle.stringValue = "Remove this script’s durable authority and Launcher Endorsements." }
        else if confirmTitle == "Approve and Run" { subtitle.stringValue = "Review this invocation before running with its declared capabilities." }
        let header = vertical([heading, subtitle], spacing: 6)
        var sections: [NSView] = [header]
        if let previous, let rows = blessedScriptDiff(previous: previous, current: blessing.contents) {
            let title = NSTextField(labelWithString: "Changes since this script was blessed")
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            sections.append(vertical([title, codeView(rows: rows, diff: true, height: 280)], spacing: 8))
        }
        let capabilities = blessing.declaration.inherit ? "Inherit execution context" : blessing.declaration.capabilities.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.title)" }.joined(separator: "\n")
        sections.append(vertical([
            field("Path", blessing.path), field("SHA-256", blessing.digest, monospaced: true),
            field("Interpreter", blessing.declaration.interpreter),
            field("Capabilities", capabilities.isEmpty ? "Empty ceiling — later gated operations require Approval" : capabilities)
        ], spacing: 10))
        sections.append(field("Launcher Endorsements and execution", reviewText))
        if blessing.declaration.capabilities.values.contains(.fullIncludingSecretDumps) {
            sections.append(field("Full Access", "This script requests operations that may reveal protected Secret values."))
        }
        sections.append(vertical([sectionTitle("Complete current script"), codeView(rows: String(decoding: blessing.contents, as: UTF8.self).components(separatedBy: "\n"), diff: false, height: 240)], spacing: 8))
        let body = vertical(sections, spacing: 20)
        let document = ScriptReviewDocument(); document.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.documentView = document; document.addSubview(body)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            body.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 6),
            body.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -6),
            body.topAnchor.constraint(equalTo: document.topAnchor, constant: 6),
            body.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -6)
        ])
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(deny)); cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: confirmTitle, target: self, action: #selector(approve)); confirm.keyEquivalent = "\r"
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [cancel, spacer, confirm]); footer.distribution = .fill
        let divider = NSBox(); divider.boxType = .separator
        install([scroll, divider, footer])
        for view in [scroll, divider, footer] { view.widthAnchor.constraint(equalTo: contentView!.widthAnchor, constant: -32).isActive = true }
        NSApp.activate(); makeKeyAndOrderFront(nil)
    }
    private func vertical(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in views { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }
    private func sectionTitle(_ title: String) -> NSTextField {
        let label = NSTextField(labelWithString: title); label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }
    private func field(_ title: String, _ value: String, monospaced: Bool = false) -> NSView {
        let label = NSTextField(wrappingLabelWithString: value); label.isSelectable = true
        label.font = monospaced ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
        return vertical([sectionTitle(title), label], spacing: 4)
    }
    private func codeView(rows: [String], diff: Bool, height: CGFloat) -> NSView {
        let scroll = NSTextView.scrollableTextView(); scroll.hasHorizontalScroller = true
        let text = scroll.documentView as! NSTextView
        text.isEditable = false; text.isSelectable = true; text.isRichText = false
        text.isHorizontallyResizable = true; text.isVerticallyResizable = true
        text.autoresizingMask = []; text.textContainerInset = NSSize(width: 12, height: 12)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = text.maxSize
        let contents = NSMutableAttributedString()
        for (index, row) in rows.enumerated() {
            let color: NSColor = diff && row.hasPrefix("+ ") ? .systemGreen : diff && row.hasPrefix("- ") ? .systemRed : .labelColor
            contents.append(NSAttributedString(string: row + (index == rows.count - 1 ? "" : "\n"), attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: color]))
        }
        text.textStorage?.setAttributedString(contents)
        text.setAccessibilityLabel(diff ? "Changes from the previously reviewed Irn Script to the current file" : "Complete current script")
        text.sizeToFit()
        let box = NSBox(); box.boxType = .custom; box.cornerRadius = 8; box.borderWidth = 1
        box.borderColor = .separatorColor; box.fillColor = .textBackgroundColor; box.contentViewMargins = .zero
        scroll.translatesAutoresizingMaskIntoConstraints = false; box.contentView!.addSubview(scroll)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: height),
            scroll.leadingAnchor.constraint(equalTo: box.contentView!.leadingAnchor, constant: 1), scroll.trailingAnchor.constraint(equalTo: box.contentView!.trailingAnchor, constant: -1),
            scroll.topAnchor.constraint(equalTo: box.contentView!.topAnchor, constant: 1), scroll.bottomAnchor.constraint(equalTo: box.contentView!.bottomAnchor, constant: -1)
        ])
        return box
    }
    func cancel() { finish(false) }
    private func finish(_ result: Bool) { let callback = complete; complete = nil; orderOut(nil); callback?(result) }
    @objc private func deny() { finish(false) }
    @objc private func approve() { if expanded { finish(true) } }
    func windowShouldClose(_ sender: NSWindow) -> Bool { finish(false); return false }
}

private final class ScriptReviewDocument: NSView { override var isFlipped: Bool { true } }
