import AppKit
import IrnBruAuthorization

@MainActor package enum ApprovalLayout {
    package static let compactWidth: CGFloat = 424
    package static let reviewWidth: CGFloat = 472
    package static let margin: CGFloat = 16
    package static let spacing: CGFloat = 10
    private static let topInset: CGFloat = 9
    private static let brandHeight: CGFloat = 13
    package static let verticalInsets = topInset + brandHeight + spacing + margin

    private static let surface = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.darkAqua, .accessibilityHighContrastDarkAqua, .aqua, .accessibilityHighContrastAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.145, green: 0.15, blue: 0.21, alpha: 1)
        case .aqua: NSColor(srgbRed: 0.965, green: 0.969, blue: 0.99, alpha: 1)
        default: .windowBackgroundColor
        }
    }
    package static let inset = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.darkAqua, .accessibilityHighContrastDarkAqua, .aqua, .accessibilityHighContrastAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.105, green: 0.11, blue: 0.155, alpha: 1)
        case .aqua: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        default: .controlBackgroundColor
        }
    }
    package static let verifiedColor = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.darkAqua, .accessibilityHighContrastDarkAqua, .aqua, .accessibilityHighContrastAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.77, green: 0.66, blue: 1, alpha: 1)
        case .aqua: NSColor(srgbRed: 0.33, green: 0.20, blue: 0.58, alpha: 1)
        default: .labelColor
        }
    }

    package static func style(_ window: NSWindow) {
        window.backgroundColor = surface
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.autorecalculatesKeyViewLoop = true
        for button: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isReleasedWhenClosed = false
    }

    // Measure the actual wrapped paragraphs, including TextKit’s line and paragraph spacing.
    package static func textHeight(_ text: NSTextView, width: CGFloat) -> CGFloat {
        text.setFrameSize(NSSize(width: width, height: 1))
        guard let layout = text.textLayoutManager else {
            text.sizeToFit()
            return ceil(text.frame.height)
        }
        layout.ensureLayout(for: layout.documentRange)
        return ceil(layout.usageBoundsForTextContainer.maxY + 2 * text.textContainerInset.height)
    }

    package static func title(_ string: String, monospaced: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = monospaced ? .monospacedSystemFont(ofSize: 16, weight: .semibold) : .systemFont(ofSize: 16, weight: .semibold)
        return label
    }

    package static func section(_ string: String) -> NSTextField {
        let label = NSTextField(labelWithString: string)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    package static func symbol(_ name: String, size: CGFloat = 12) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image.symbolConfiguration = .init(pointSize: size, weight: .medium)
        image.contentTintColor = .secondaryLabelColor
        image.setAccessibilityElement(false)
        return image
    }

    package static func heading(_ title: NSTextField, symbol name: String) -> NSStackView {
        let icon = symbol(name, size: 15)
        icon.contentTintColor = verifiedColor
        let row = NSStackView(views: [icon, title])
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    package static func styleMore(_ button: NSPopUpButton) {
        button.addItem(withTitle: "")
        button.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        button.toolTip = "More approval actions"
        button.widthAnchor.constraint(equalToConstant: 42).isActive = true
        button.setAccessibilityLabel("Additional approval actions")
    }

    package static func tintOption(_ box: NSBox) {
        box.fillColor = .systemPurple.withAlphaComponent(0.065)
        box.borderColor = .systemPurple.withAlphaComponent(0.26)
    }

    package static func packageHeading(_ title: NSTextField, subtitle: NSView, disclosure: NSButton) -> NSBox {
        let icon = symbol("shippingbox", size: 30)
        icon.contentTintColor = verifiedColor
        icon.widthAnchor.constraint(equalToConstant: 38).isActive = true
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        disclosure.title = "Details"
        disclosure.setButtonType(.toggle)
        disclosure.alternateTitle = "Details"
        disclosure.isBordered = false
        disclosure.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        disclosure.alternateImage = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        disclosure.imagePosition = .imageLeading
        disclosure.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        disclosure.font = .systemFont(ofSize: 12, weight: .medium)
        disclosure.contentTintColor = .secondaryLabelColor
        disclosure.setAccessibilityLabel("Package details")
        title.preferredMaxLayoutWidth = reviewWidth - 2 * margin - 70
        let text = stack([title, subtitle, disclosure], spacing: 4)
        fill([title, subtitle], in: text)
        let row = NSStackView(views: [icon, text])
        row.spacing = 12
        row.alignment = .centerY
        return card(row, padding: 9)
    }

    package static func packageRequester(_ evidence: ExecutionEvidence?, width: CGFloat = reviewWidth) -> NSStackView? {
        let verified = evidence?.launchers.first
        guard let application = verified ?? evidence?.launcherBehindIntermediary else { return nil }
        return launcher(application.name,
            verification: verified != nil ? "Verified launcher" : "Verified application · Launcher unverified",
            iconPath: application.bundlePath ?? application.execution.path,
            width: width - 2 * margin - 20, compact: true)
    }

    package static func launcher(_ name: String, verification: String?, iconPath: String?,
                                 width: CGFloat, compact: Bool = false) -> NSStackView {
        let text = NSTextField(wrappingLabelWithString: name)
        if compact {
            text.maximumNumberOfLines = 2
            text.lineBreakMode = .byTruncatingTail
            text.toolTip = name
            text.widthAnchor.constraint(lessThanOrEqualToConstant: width - 46).isActive = true
        }
        text.font = .systemFont(ofSize: 14, weight: .semibold)
        text.preferredMaxLayoutWidth = width - 46
        let mark: NSView
        let labels: NSView
        if let verification {
            let label = section(verification)
            label.textColor = verifiedColor
            labels = stack([text, label], spacing: 1)
        } else {
            labels = text
        }
        if let iconPath, FileManager.default.fileExists(atPath: iconPath) {
            mark = NSImageView(image: NSWorkspace.shared.icon(forFile: iconPath))
        } else {
            let symbol = verification == nil ? "shield" : "checkmark.shield"
            let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
            image.contentTintColor = verification == nil ? .secondaryLabelColor : verifiedColor
            mark = image
        }
        mark.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            mark.widthAnchor.constraint(equalToConstant: 34),
            mark.heightAnchor.constraint(equalToConstant: 34)
        ])
        let row = NSStackView(views: [mark, labels])
        row.alignment = .centerY
        row.spacing = 9
        return row
    }

    package static func stack(_ views: [NSView], spacing: CGFloat = spacing) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    package static func fill(_ views: [NSView], in stack: NSStackView) {
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    // Keep the divider and actions fixed. An unusually tall heading, launcher or
    // accessory can consume the screen even before the explanation begins.
    package static func fit(_ stack: NSStackView, in window: NSWindow, maxHeight: CGFloat, showsBrand: Bool = true) {
        let verticalInsets = showsBrand ? Self.verticalInsets : 2 * margin
        window.contentView?.layoutSubtreeIfNeeded()
        let desired = ceil(stack.fittingSize.height) + verticalInsets
        let width = window.contentView!.bounds.width
        if desired > maxHeight {
            let sections = Array(stack.arrangedSubviews.dropLast(2))
            for section in sections {
                stack.removeArrangedSubview(section)
                section.removeFromSuperview()
            }
            let body = self.stack(sections, spacing: stack.spacing)
            fill(sections, in: body)
            let scroll = viewport(body)
            stack.insertArrangedSubview(scroll, at: 0)
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            let height = scroll.heightAnchor.constraint(equalToConstant: 0)
            height.isActive = true
            let fixed = ceil(stack.fittingSize.height) + verticalInsets
            height.constant = max(1, maxHeight - fixed)
        }
        window.setContentSize(NSSize(width: width, height: min(desired, maxHeight)))
    }

    // Package reviews can expand and collapse repeatedly. Keep the same scroll view
    // and resize only its viewport, leaving the decision buttons outside it.
    package static func fitReview(in window: NSWindow, stack: NSStackView, body: NSStackView,
                                  bodyHeight: NSLayoutConstraint, preferred: CGFloat? = nil) {
        window.contentView?.layoutSubtreeIfNeeded()
        let frame = window.frame
        let fixed = ceil(stack.fittingSize.height - bodyHeight.constant) + verticalInsets
        let chrome = frame.height - window.contentRect(forFrameRect: frame).height
        let maximum = ((window.screen ?? NSScreen.main)?.visibleFrame.height ?? 700) - chrome - 16
        let height = min(preferred ?? fixed + ceil(body.fittingSize.height), maximum)
        bodyHeight.constant = max(1, height - fixed)
        body.enclosingScrollView?.documentView?.scroll(.zero)
        window.setContentSize(NSSize(width: reviewWidth, height: height))
    }

    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    package static func viewport(_ body: NSStackView, trailingInset: CGFloat = 0) -> NSScrollView {
        let document = Document()
        document.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        body.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(body)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            body.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -trailingInset),
            body.topAnchor.constraint(equalTo: document.topAnchor),
            body.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        return scroll
    }

    package static func install(_ stack: NSStackView, in content: NSView, fillsHeight: Bool = false, showsBrand: Bool = true) {
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
        ])
        if showsBrand {
            let brand = NSTextField(labelWithString: "")
            brand.attributedStringValue = NSAttributedString(string: "IRNBRU", attributes: [
                .font: NSFont.systemFont(ofSize: 10, weight: .bold),
                .foregroundColor: NSColor.secondaryLabelColor,
                .kern: 2.2,
            ])
            brand.setAccessibilityLabel("IrnBru")
            brand.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(brand)
            NSLayoutConstraint.activate([
                brand.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                brand.topAnchor.constraint(equalTo: content.topAnchor, constant: topInset),
                brand.heightAnchor.constraint(equalToConstant: brandHeight),
                stack.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: spacing),
            ])
        } else {
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: margin).isActive = true
        }
        if fillsHeight {
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -margin).isActive = true
        }
    }

    package static func card(_ view: NSView, padding: CGFloat = 12) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 13
        box.borderWidth = 1
        box.borderColor = .separatorColor
        box.fillColor = inset
        box.contentViewMargins = .zero
        let content = box.contentView!
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: padding),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -padding),
            view.topAnchor.constraint(equalTo: content.topAnchor, constant: padding),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -padding),
        ])
        return box
    }

    package static func divider() -> NSBox {
        let divider = NSBox()
        divider.boxType = .separator
        return divider
    }

    static let actionFont = NSFont.systemFont(ofSize: 13, weight: .medium)

    package static func actions(leading: [NSView], trailing: [NSButton]) -> NSStackView {
        for button in leading.compactMap({ $0 as? NSButton }) + trailing {
            if button.imagePosition == .imageOnly || button is NSPopUpButton {
                button.isBordered = false
                button.contentTintColor = .secondaryLabelColor
            } else {
                button.bezelStyle = .push
                button.controlSize = .large
                button.font = actionFont
            }
        }
        if let primary = trailing.first, !primary.hasDestructiveAction, primary.imagePosition != .imageOnly {
            primary.widthAnchor.constraint(greaterThanOrEqualToConstant: 98).isActive = true
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: leading + [spacer] + trailing)
        row.alignment = .centerY
        row.spacing = 6
        return row
    }
}

/// Selectable text can scroll horizontally (source code), but the enclosing
/// approval owns vertical gestures, including those over the text itself.
@MainActor package final class ApprovalTextScrollView: NSScrollView {
    package let text = NSTextView(usingTextLayoutManager: true)

    package override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        verticalScrollElasticity = .none
        text.isEditable = false
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.textContainer?.widthTracksTextView = true
        documentView = text
    }

    required init?(coder: NSCoder) { fatalError() }

    package override func scrollWheel(with event: NSEvent) {
        if let outer = superview?.enclosingScrollView,
           !hasHorizontalScroller || abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            outer.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
