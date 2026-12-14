import AppKit

/// A compact decision panel for requests without a dedicated review view.
@MainActor package final class ApprovalConfirmation: NSPanel, NSWindowDelegate {
    package init(title heading: String, details: String, confirm: String, cancel: String = "Cancel",
         alternative: String? = nil, accessory: NSView? = nil,
         defaultToCancel: Bool = false, destructive: Bool = false, isSheet: Bool = false,
         confirmOnReturn: Bool = true) {
        let width = accessory == nil ? ApprovalLayout.compactWidth : ApprovalLayout.reviewWidth
        let innerWidth = width - 2 * ApprovalLayout.margin - 26
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                   styleMask: isSheet ? [.titled] : [.titled, .closable], backing: .buffered, defer: false)
        title = "IrnBru"
        ApprovalLayout.style(self)
        delegate = self
        let request = ApprovalLayout.title(heading)
        request.preferredMaxLayoutWidth = innerWidth - 28
        let header = ApprovalLayout.heading(request, symbol: destructive ? "exclamationmark.triangle" : "lock.shield")
        let text = NSAttributedString(string: details, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
        ])
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        let explanation = scroll.documentView as! NSTextView
        explanation.isEditable = false
        explanation.drawsBackground = false
        explanation.textContainerInset = .zero
        explanation.textContainer?.lineFragmentPadding = 0
        explanation.textStorage?.setAttributedString(text)
        explanation.setAccessibilityLabel("Approval details")
        let detailHeight = ApprovalLayout.textHeight(explanation, width: innerWidth)
        let textHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        textHeight.isActive = true
        scroll.verticalScrollElasticity = .none
        let summary = ApprovalLayout.stack([header, scroll], spacing: 6)
        ApprovalLayout.fill([header, scroll], in: summary)

        let cancelButton = NSButton(title: cancel, target: self, action: #selector(decline))
        let approve = NSButton(title: confirm, target: self, action: #selector(accept))
        approve.hasDestructiveAction = destructive
        cancelButton.keyEquivalent = "\u{1b}"
        if defaultToCancel || confirmOnReturn {
            defaultButtonCell = (defaultToCancel ? cancelButton : approve).cell as? NSButtonCell
        }
        let other = alternative.map { NSButton(title: $0, target: self, action: #selector(chooseAlternative)) }
        let actions = ApprovalLayout.actions(leading: [cancelButton] + (other.map { [$0] } ?? []), trailing: [approve])
        var views: [NSView] = [ApprovalLayout.card(summary)]
        if let accessory {
            accessory.heightAnchor.constraint(equalToConstant: accessory.frame.height).isActive = true
            views.append(accessory)
        }
        views += [ApprovalLayout.divider(), actions]
        let stack = ApprovalLayout.stack(views)
        ApprovalLayout.install(stack, in: contentView!)
        ApprovalLayout.fill(views, in: stack)
        contentView?.layoutSubtreeIfNeeded()
        let fixedHeight = ceil(stack.fittingSize.height) + ApprovalLayout.verticalInsets
        let availableHeight = (NSScreen.main?.visibleFrame.height ?? 700) - fixedHeight - 32
        textHeight.constant = min(detailHeight, max(32, availableHeight))
        scroll.hasVerticalScroller = detailHeight > textHeight.constant
        setContentSize(NSSize(width: width, height: fixedHeight + textHeight.constant))
        center()
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        if let sheetParent { sheetParent.endSheet(self, returnCode: response) }
        else if NSApp.modalWindow === self { NSApp.stopModal(withCode: response) }
    }

    @objc private func accept() { finish(.alertFirstButtonReturn) }
    @objc private func decline() { finish(.alertSecondButtonReturn) }
    @objc private func chooseAlternative() { finish(.alertThirdButtonReturn) }
    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        decline()
        return false
    }
}
