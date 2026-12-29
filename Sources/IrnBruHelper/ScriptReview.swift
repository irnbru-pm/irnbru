import AppKit
import IrnBruAuthorization
import IrnBruUI

@MainActor final class ScriptReview: NSPanel, NSWindowDelegate {
    private let approvalDuration: ApprovalDuration
    private let offersWindowChoice: Bool
    private let reviewText: String
    private let confirmTitle: String
    private let blessing: ScriptBlessing
    private let previous: Data?
    private let caller: String
    private let invocation: String?
    private let requesterName: String
    private let verifiedLauncher: VerifiedLauncher?
    private let requesterPopover = NSPopover()
    private(set) var touchID: ApprovalTouchID!
    private var confirmButton: NSButton!
    private var timedButton: NSButton?
    private var complete: ((Bool) -> Void)?
    init(title: String, details: String, caller: String, invocation: String?, requesterName: String,
         verifiedLauncher: VerifiedLauncher?, blessing: ScriptBlessing, previous: Data?,
         confirm: String, offersWindowChoice: Bool, approvalDuration: ApprovalDuration = .standard, requiresTouchID: Bool = false, complete: @escaping (Bool) -> Void) {
        self.approvalDuration = approvalDuration
        self.offersWindowChoice = offersWindowChoice
        reviewText = details; confirmTitle = confirm
        self.blessing = blessing; self.previous = previous; self.caller = caller; self.complete = complete
        self.invocation = invocation
        self.requesterName = requesterName
        self.verifiedLauncher = verifiedLauncher
        super.init(contentRect: NSRect(x: 0, y: 0, width: ApprovalLayout.reviewWidth, height: 450), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        self.title = title
        ApprovalLayout.style(self)
        hidesOnDeactivate = false; level = .floating; delegate = self
        contentMinSize = NSSize(width: ApprovalLayout.reviewWidth, height: 320)
        installReview(requiresTouchID: requiresTouchID)
        center()
    }
    func present(using authentication: ToolApprovals, action: String) {
        NSApp.activate(); makeKeyAndOrderFront(nil)
        touchID.listen(authentication.makeTouchIDContext, beside: confirmButton, action: action,
                       required: authentication.requiresTouchID, timedButton: timedButton)
    }
    override func close() {
        super.close()
        touchID.end()
    }
    private func installReview(requiresTouchID: Bool) {
        let heading = ApprovalLayout.title(URL(fileURLWithPath: blessing.path).lastPathComponent, monospaced: true)
        let subtitle = NSTextField(wrappingLabelWithString: reviewText)
        subtitle.textColor = .secondaryLabelColor
        let header = ApprovalLayout.card(vertical([ApprovalLayout.heading(heading, symbol: "terminal"), subtitle], spacing: 6))
        var sections: [NSView] = [header]
        if let warning = blessing.declaration.interpreterWarning {
            let title = ApprovalLayout.section("Interpreter can run unreviewed code")
            title.textColor = .reviewWarning
            sections.append(vertical([title, NSTextField(wrappingLabelWithString: warning)], spacing: 4))
        }
        let requester = ApprovalLayout.launcher(requesterName, verification: verifiedLauncher.map { _ in "Verified launcher" },
            iconPath: verifiedLauncher.map { $0.bundlePath ?? $0.execution.path }, width: ApprovalLayout.reviewWidth - 80)
        let information = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Requester details") ?? NSImage(),
                                   target: self, action: #selector(showRequesterDetails(_:)))
        information.setAccessibilityLabel("Requester details")
        information.toolTip = "Show requester details and process chain"
        sections.append(ApprovalLayout.actions(leading: [requester], trailing: [information]))
        if let invocation { sections.append(field("Invocation", invocation)) }
        if let previous, let rows = blessedScriptDiff(previous: previous, current: blessing.contents) {
            let title = ApprovalLayout.section("Changes since this script was blessed")
            sections.append(vertical([title, codeView(rows: rows, diff: true)], spacing: 8))
        }
        let capabilities = blessing.declaration.inherit ? "Inherit execution context" : blessing.declaration.capabilities.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.title)" }.joined(separator: "\n")
        sections.append(vertical([
            metadata("Path", blessing.path), metadata("SHA-256", blessing.digest),
            metadata("Interpreter", blessing.declaration.interpreter),
            metadata("Capabilities", capabilities.isEmpty ? "Empty ceiling — later gated operations require Approval" : capabilities, monospaced: false)
        ], spacing: 6))
        let endorsements = blessing.endorsedLaunchers.sorted { $0.key < $1.key }.map { "\($0.key)\n\($0.value.title)" }.joined(separator: "\n\n")
        sections.append(metadata("Endorsements", endorsements.isEmpty ? "None" : endorsements, monospaced: false))
        if blessing.declaration.capabilities.values.contains(.fullIncludingSecretDumps) {
            sections.append(field("Full Access", "This script requests operations that may reveal protected Secret values."))
        }
        sections.append(vertical([ApprovalLayout.section("Complete current script"), codeView(rows: String(decoding: blessing.contents, as: UTF8.self).components(separatedBy: "\n"), diff: false)], spacing: 8))
        let body = vertical(sections, spacing: 9)
        let scroll = ApprovalLayout.viewport(body, trailingInset: 2)
        let cancel = NSButton(title: "Back", target: self, action: #selector(dismiss)); cancel.keyEquivalent = "\u{1b}"
        let confirm = NSButton(title: offersWindowChoice ? "Allow Once" : confirmTitle, target: self, action: #selector(approve))
        confirmButton = confirm
        var approvalButtons = [confirm]
        if offersWindowChoice {
            approvalButtons.append(NSButton(title: approvalDuration.allowTitle, target: self, action: #selector(approveTimed)))
        }
        let footer = ApprovalLayout.actions(leading: [cancel], trailing: approvalButtons)
        touchID = ApprovalTouchID(actions: footer, approvalDuration: approvalDuration)
        var views: [NSView] = [scroll]
        if offersWindowChoice && requiresTouchID {
            timedButton = approvalButtons.last
            views.append(touchID.duration)
        }
        views += [ApprovalLayout.divider(), footer]
        let stack = vertical(views, spacing: ApprovalLayout.spacing)
        ApprovalLayout.install(stack, in: contentView!, fillsHeight: true)
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentView?.layoutSubtreeIfNeeded()
        let desiredHeight = ceil(body.fittingSize.height + footer.fittingSize.height +
                                 (timedButton == nil ? 0 : touchID.duration.fittingSize.height + ApprovalLayout.spacing)) +
            ApprovalLayout.verticalInsets + 2 * ApprovalLayout.spacing + 1
        let maxHeight = (NSScreen.main?.visibleFrame.height ?? 700) - 32
        setContentSize(NSSize(width: ApprovalLayout.reviewWidth,
                              height: max(contentMinSize.height, min(desiredHeight, maxHeight))))
    }

    @objc private func showRequesterDetails(_ sender: NSButton) {
        if requesterPopover.isShown {
            requesterPopover.close()
            return
        }
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.string = caller
        text.setAccessibilityLabel("Requester details and process chain")
        let controller = NSViewController()
        controller.view = scroll
        requesterPopover.contentViewController = controller
        requesterPopover.contentSize = NSSize(width: 400, height: 205)
        requesterPopover.behavior = .transient
        requesterPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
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
        heading.widthAnchor.constraint(equalToConstant: 90).isActive = true
        let detail = NSTextField(wrappingLabelWithString: value)
        detail.isSelectable = true
        if monospaced { detail.font = .monospacedSystemFont(ofSize: 12, weight: .regular) }
        let row = NSStackView(views: [heading, detail])
        row.alignment = .firstBaseline
        row.spacing = 8
        return row
    }
    private func codeView(rows: [String], diff: Bool) -> NSView {
        let scroll = ApprovalTextScrollView(frame: .zero)
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let text = scroll.text
        text.isEditable = false; text.isSelectable = true; text.isRichText = false
        text.isHorizontallyResizable = true; text.isVerticallyResizable = true
        text.autoresizingMask = []; text.textContainerInset = NSSize(width: 10, height: 7)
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
        let height = ApprovalLayout.textHeight(text, width: ApprovalLayout.reviewWidth - 2 * ApprovalLayout.margin - 6)
        let box = ApprovalLayout.card(scroll, padding: 1)
        // Let the review scroll as a single document, including the diff and source.
        let horizontalBar = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        box.heightAnchor.constraint(equalToConstant: height + horizontalBar + 4).isActive = true
        return box
    }
    @objc private func dismiss() {
        touchID.cancelAuthentication()
        if !touchID.isActive { orderOut(nil) }
    }
    @objc private func approve() { complete?(false) }
    @objc private func approveTimed() { complete?(true) }
    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }
}
