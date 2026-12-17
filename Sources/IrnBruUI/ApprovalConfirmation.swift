import AppKit
import IrnBruAuthorization

/// A compact decision panel for requests without a dedicated review view.
@MainActor package final class ApprovalConfirmation: NSPanel, NSWindowDelegate {
    package private(set) var touchID: ApprovalTouchID!
    package private(set) var approveButton: NSButton!
    package var actionTitle: String { approveButton.title }

    package init(title heading: String, details: String, confirm: String, cancel: String = "Cancel",
         alternative: String? = nil,
         defaultToCancel: Bool = false, destructive: Bool = false, isSheet: Bool = false,
         confirmOnReturn: Bool = true) {
        let width = ApprovalLayout.compactWidth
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
        let scroll = ApprovalTextScrollView(frame: .zero)
        let explanation = scroll.text
        explanation.textContainerInset = .zero
        explanation.textContainer?.lineFragmentPadding = 0
        explanation.textStorage?.setAttributedString(text)
        explanation.setAccessibilityLabel("Approval details")
        let detailHeight = ApprovalLayout.textHeight(explanation, width: innerWidth)
        scroll.heightAnchor.constraint(equalToConstant: detailHeight).isActive = true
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
        touchID = ApprovalTouchID(actions: actions)
        approveButton = approve
        let views = [ApprovalLayout.card(summary), ApprovalLayout.divider(), actions]
        let stack = ApprovalLayout.stack(views)
        ApprovalLayout.install(stack, in: contentView!)
        ApprovalLayout.fill(views, in: stack)
        ApprovalLayout.fit(stack, in: self, maxHeight: (NSScreen.main?.visibleFrame.height ?? 700) - 32)
        center()
    }

    private var packageDetails: (card: NSView, stack: NSStackView)?

    package init(package name: String, version: String, previous: String? = nil, size: Int,
                 verification: String, digest: String, information: PackageInformationView, upgrade: Bool,
                 requester: ExecutionEvidence? = nil, isSheet: Bool = false) {
        let width = ApprovalLayout.reviewWidth
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 200),
                   styleMask: isSheet ? [.titled] : [.titled, .closable], backing: .buffered, defer: false)
        let action = upgrade ? "Upgrade" : "Install"
        title = action + " " + name
        ApprovalLayout.style(self)
        delegate = self
        let change = previous.map { $0 + " → " + version } ?? version
        let amount = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .binary)
        let subtitle = NSTextField(wrappingLabelWithString: change + "   ·   " + amount + " download")
        subtitle.textColor = .secondaryLabelColor
        let disclosure = NSButton(title: "", target: self, action: #selector(togglePackageDetails))
        let header = ApprovalLayout.packageHeading(ApprovalLayout.title(title), subtitle: subtitle, disclosure: disclosure)
        let evidence = NSTextField(wrappingLabelWithString: verification)
        evidence.isSelectable = true
        evidence.font = .systemFont(ofSize: 12)
        evidence.preferredMaxLayoutWidth = width - 2 * ApprovalLayout.margin - 26
        information.heightAnchor.constraint(equalToConstant: information.frame.height).isActive = true
        let hash = NSTextField(wrappingLabelWithString: digest)
        hash.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        hash.isSelectable = true
        hash.textColor = .secondaryLabelColor
        let fields = [information, evidence, ApprovalLayout.divider(), ApprovalLayout.section("SHA-256"), hash]
        let details = ApprovalLayout.stack(fields, spacing: 6)
        ApprovalLayout.fill(fields, in: details)
        let card = ApprovalLayout.card(details)
        card.isHidden = true
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(decline))
        cancel.keyEquivalent = "\u{1b}"
        let approve = NSButton(title: action, target: self, action: #selector(accept))
        defaultButtonCell = approve.cell as? NSButtonCell
        let buttons = ApprovalLayout.actions(leading: [cancel], trailing: [approve])
        touchID = ApprovalTouchID(actions: buttons)
        approveButton = approve
        let identity: NSView = ApprovalLayout.packageRequester(requester)
            ?? ApprovalLayout.section(isSheet ? "Requested in IrnBru" : "Unverified requester")
        let views = [header, identity, card, buttons]
        let stack = ApprovalLayout.stack(views)
        ApprovalLayout.install(stack, in: contentView!)
        ApprovalLayout.fill(views, in: stack)
        packageDetails = (card, stack)
        fitPackage(stack)
        center()
    }

    @objc private func togglePackageDetails(_ sender: NSButton) {
        guard let packageDetails else { return }
        packageDetails.card.isHidden = sender.state == .off
        let top = NSPoint(x: frame.minX, y: frame.maxY)
        fitPackage(packageDetails.stack)
        if sheetParent == nil {
            let minimumTop = (screen?.visibleFrame.minY ?? frame.minY) + frame.height
            setFrameTopLeftPoint(NSPoint(x: top.x, y: max(top.y, minimumTop)))
        }
    }

    private func fitPackage(_ stack: NSStackView) {
        contentView?.layoutSubtreeIfNeeded()
        setContentSize(NSSize(width: ApprovalLayout.reviewWidth,
                              height: ceil(stack.fittingSize.height) + ApprovalLayout.verticalInsets))
    }

    private func finish(_ response: NSApplication.ModalResponse) {
        if let sheetParent { sheetParent.endSheet(self, returnCode: response) }
        else if NSApp.modalWindow === self { NSApp.stopModal(withCode: response) }
    }

    @objc private func accept() { finish(.alertFirstButtonReturn) }
    @objc private func decline() { finish(.alertSecondButtonReturn) }
    @objc private func chooseAlternative() { finish(.alertThirdButtonReturn) }
    package func windowShouldClose(_ sender: NSWindow) -> Bool {
        if touchID.isActive { touchID.cancelAuthentication() } else { decline() }
        return false
    }
}
