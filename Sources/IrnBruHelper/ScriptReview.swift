import AppKit
import IrnBruAuthorization

@MainActor final class ScriptReview: NSPanel, NSWindowDelegate {
    private let offersWindowChoice: Bool
    private let reviewText: String
    private let confirmTitle: String
    private let blessing: ScriptBlessing
    private let previous: Data?
    private let caller: String
    private var complete: ((Bool) -> Void)?
    init(title: String, details: String, caller: String, blessing: ScriptBlessing, previous: Data?, confirm: String, offersWindowChoice: Bool, complete: @escaping (Bool) -> Void) {
        self.offersWindowChoice = offersWindowChoice
        reviewText = details; confirmTitle = confirm
        self.blessing = blessing; self.previous = previous; self.caller = caller; self.complete = complete
        super.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 620), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false; hidesOnDeactivate = false; level = .floating; delegate = self
        minSize = NSSize(width: 560, height: 440)
        center()
        installReview()
    }
    private func install(_ views: [NSView]) {
        contentView?.subviews.forEach { $0.removeFromSuperview() }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
        contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -16), stack.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 16), stack.bottomAnchor.constraint(equalTo: contentView!.bottomAnchor, constant: -16)])
    }
    func present() {
        NSApp.activate(); makeKeyAndOrderFront(nil)
    }
    private func installReview() {
        let heading = NSTextField(labelWithString: URL(fileURLWithPath: blessing.path).lastPathComponent)
        heading.font = .systemFont(ofSize: 24, weight: .semibold)
        let subtitle = NSTextField(wrappingLabelWithString: reviewText)
        subtitle.textColor = .secondaryLabelColor
        let header = vertical([heading, subtitle], spacing: 6)
        var sections: [NSView] = [header, field("Requester", caller)]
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
        let endorsements = blessing.endorsedLaunchers.sorted { $0.key < $1.key }.map { "\($0.key)\n\($0.value.title)" }.joined(separator: "\n\n")
        sections.append(field("Launcher Endorsements", endorsements.isEmpty ? "None" : endorsements))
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
        let cancel = NSButton(title: "Back", target: self, action: #selector(dismiss)); cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: offersWindowChoice ? "Allow once" : confirmTitle, target: self, action: #selector(approve))
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [cancel, spacer, confirm]); footer.distribution = .fill
        if offersWindowChoice {
            footer.addArrangedSubview(NSButton(title: "Allow for 2 minutes", target: self, action: #selector(approveTimed)))
        }
        let divider = NSBox(); divider.boxType = .separator
        var views: [NSView] = [scroll, divider, footer]
        if let warning = blessing.declaration.interpreterWarning {
            let title = NSTextField(labelWithString: "⚠︎  Interpreter can run unreviewed code")
            title.font = .boldSystemFont(ofSize: 18)
            title.textColor = .systemOrange
            views.insert(vertical([title, NSTextField(wrappingLabelWithString: warning)], spacing: 4), at: 0)
        }
        install(views)
        for view in views { view.widthAnchor.constraint(equalTo: contentView!.widthAnchor, constant: -32).isActive = true }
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
        text.setAccessibilityLabel(diff ? "Changes from the previously reviewed Blessed Script to the current file" : "Complete current script")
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
    @objc private func dismiss() { orderOut(nil) }
    @objc private func approve() { complete?(false) }
    @objc private func approveTimed() { complete?(true) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }
}

private final class ScriptReviewDocument: NSView { override var isFlipped: Bool { true } }
