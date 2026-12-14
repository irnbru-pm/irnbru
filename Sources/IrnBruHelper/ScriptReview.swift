import AppKit
import IrnBruAuthorization
import IrnBruUI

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
        super.init(contentRect: NSRect(x: 0, y: 0, width: ApprovalLayout.reviewWidth, height: 450), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.title = title
        ApprovalLayout.style(self)
        hidesOnDeactivate = false; level = .floating; delegate = self
        contentMinSize = NSSize(width: ApprovalLayout.reviewWidth, height: 320)
        center()
        installReview()
    }
    func present() {
        NSApp.activate(); makeKeyAndOrderFront(nil)
    }
    private func installReview() {
        let heading = ApprovalLayout.title(URL(fileURLWithPath: blessing.path).lastPathComponent, monospaced: true)
        let subtitle = NSTextField(wrappingLabelWithString: reviewText)
        subtitle.textColor = .secondaryLabelColor
        let header = ApprovalLayout.card(vertical([heading, subtitle], spacing: 4))
        var sections: [NSView] = [header]
        if let warning = blessing.declaration.interpreterWarning {
            let title = ApprovalLayout.section("Interpreter can run unreviewed code")
            title.textColor = .systemOrange
            sections.append(vertical([title, NSTextField(wrappingLabelWithString: warning)], spacing: 4))
        }
        sections.append(field("Requester", caller))
        if let previous, let rows = blessedScriptDiff(previous: previous, current: blessing.contents) {
            let title = ApprovalLayout.section("Changes since this script was blessed")
            sections.append(vertical([title, codeView(rows: rows, diff: true, height: 172)], spacing: 8))
        }
        let capabilities = blessing.declaration.inherit ? "Inherit execution context" : blessing.declaration.capabilities.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.title)" }.joined(separator: "\n")
        sections.append(vertical([
            metadata("Path", blessing.path), metadata("SHA-256", blessing.digest),
            metadata("Interpreter", blessing.declaration.interpreter),
            metadata("Capabilities", capabilities.isEmpty ? "Empty ceiling — later gated operations require Approval" : capabilities, monospaced: false)
        ], spacing: 6))
        let endorsements = blessing.endorsedLaunchers.sorted { $0.key < $1.key }.map { "\($0.key)\n\($0.value.title)" }.joined(separator: "\n\n")
        sections.append(field("Launcher Endorsements", endorsements.isEmpty ? "None" : endorsements))
        if blessing.declaration.capabilities.values.contains(.fullIncludingSecretDumps) {
            sections.append(field("Full Access", "This script requests operations that may reveal protected Secret values."))
        }
        sections.append(vertical([ApprovalLayout.section("Complete current script"), codeView(rows: String(decoding: blessing.contents, as: UTF8.self).components(separatedBy: "\n"), diff: false, height: 172)], spacing: 8))
        let body = vertical(sections, spacing: 12)
        let document = ScriptReviewDocument(); document.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        scroll.documentView = document; document.addSubview(body)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            body.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -2),
            body.topAnchor.constraint(equalTo: document.topAnchor),
            body.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        let cancel = NSButton(title: "Back", target: self, action: #selector(dismiss)); cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: offersWindowChoice ? "Allow once" : confirmTitle, target: self, action: #selector(approve))
        var approvalButtons = [confirm]
        if offersWindowChoice {
            approvalButtons.append(NSButton(title: "Allow for 2 minutes", target: self, action: #selector(approveTimed)))
        }
        let footer = ApprovalLayout.actions(leading: [cancel], trailing: approvalButtons)
        let views = [scroll, ApprovalLayout.divider(), footer]
        let stack = vertical(views, spacing: ApprovalLayout.spacing)
        ApprovalLayout.install(stack, in: contentView!, fillsHeight: true)
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
    }
    private func vertical(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = ApprovalLayout.stack(views, spacing: spacing)
        ApprovalLayout.fill(views, in: stack)
        return stack
    }
    private func field(_ title: String, _ value: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: value)
        label.isSelectable = true
        return vertical([ApprovalLayout.section(title), label], spacing: 3)
    }

    private func metadata(_ title: String, _ value: String, monospaced: Bool = true) -> NSView {
        let heading = ApprovalLayout.section(title)
        heading.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let detail = NSTextField(wrappingLabelWithString: value)
        detail.isSelectable = true
        if monospaced { detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
        let row = NSStackView(views: [heading, detail])
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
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
        scroll.drawsBackground = false
        text.drawsBackground = false
        let box = ApprovalLayout.card(scroll, padding: 1)
        box.heightAnchor.constraint(equalToConstant: height).isActive = true
        return box
    }
    @objc private func dismiss() { orderOut(nil) }
    @objc private func approve() { complete?(false) }
    @objc private func approveTimed() { complete?(true) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }
}

private final class ScriptReviewDocument: NSView { override var isFlipped: Bool { true } }
