import AppKit

@MainActor package enum ApprovalLayout {
    package static let compactWidth: CGFloat = 424
    package static let reviewWidth: CGFloat = 472
    package static let margin: CGFloat = 14
    package static let spacing: CGFloat = 8
    private static let topInset: CGFloat = 9
    private static let brandHeight: CGFloat = 13
    package static let verticalInsets = topInset + brandHeight + spacing + margin

    private static let surface = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.darkAqua, .accessibilityHighContrastDarkAqua, .aqua, .accessibilityHighContrastAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.14, green: 0.13, blue: 0.19, alpha: 1)
        case .aqua: NSColor(srgbRed: 0.97, green: 0.96, blue: 0.99, alpha: 1)
        default: .windowBackgroundColor
        }
    }
    private static let inset = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.darkAqua, .accessibilityHighContrastDarkAqua, .aqua, .accessibilityHighContrastAqua]) {
        case .darkAqua: NSColor(srgbRed: 0.105, green: 0.10, blue: 0.145, alpha: 1)
        case .aqua: NSColor(srgbRed: 0.94, green: 0.925, blue: 0.975, alpha: 1)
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

    package static func launcher(_ name: String, verification: String?, iconPath: String?,
                                 width: CGFloat) -> NSView {
        let text = NSTextField(wrappingLabelWithString: name)
        text.font = .systemFont(ofSize: 13, weight: .semibold)
        text.preferredMaxLayoutWidth = width - 32
        let mark: NSView
        let labels: NSView
        if let verification {
            let label = section(verification)
            label.textColor = verifiedColor
            labels = stack([text, label], spacing: 0)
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
            mark.widthAnchor.constraint(equalToConstant: 25),
            mark.heightAnchor.constraint(equalToConstant: 25)
        ])
        let row = NSStackView(views: [mark, labels])
        row.alignment = .centerY
        row.spacing = 7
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

    package static func install(_ stack: NSStackView, in content: NSView, fillsHeight: Bool = false) {
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        let brand = NSTextField(labelWithString: "")
        brand.attributedStringValue = NSAttributedString(string: "IRNBRU", attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .bold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 1.7,
        ])
        brand.setAccessibilityLabel("IrnBru")
        brand.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(brand)
        NSLayoutConstraint.activate([
            brand.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            brand.topAnchor.constraint(equalTo: content.topAnchor, constant: topInset),
            brand.heightAnchor.constraint(equalToConstant: brandHeight),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            stack.topAnchor.constraint(equalTo: brand.bottomAnchor, constant: spacing),
        ])
        if fillsHeight {
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -margin).isActive = true
        }
    }

    package static func card(_ view: NSView, padding: CGFloat = 10) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 9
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

    package static func actions(leading: [NSView], trailing: [NSButton]) -> NSStackView {
        for button in leading.compactMap({ $0 as? NSButton }) + trailing { button.bezelStyle = .rounded }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: leading + [spacer] + trailing)
        row.alignment = .centerY
        row.spacing = 6
        return row
    }
}
