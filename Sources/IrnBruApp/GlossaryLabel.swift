import AppKit

/// A wrapping label with immediate, inline definitions for IrnBru terminology.
@MainActor final class GlossaryLabel: NSTextField {
    private static let definitions = [
        ("Hardened Tools?", "A command-line tool IrnBru has adapted to protect credentials or check how the tool is used."),
        ("Verified Launchers?", "The app or executable that started a request. IrnBru verifies its identity using its code signature or an enrolled, write-protected installation path."),
        ("Blessed Scripts?", "A script with a reviewed set of permissions, such as running specific commands or reading named secrets."),
        ("Privileged Helper", "The background service that installs and manages packages with administrator privileges."),
        ("Installation Control", "IrnBru asks for approval before installing or upgrading packages in its protected prefix."),
        ("Granular Execution Control", "Rules that let you allow, deny, or require approval for particular operations a tool performs."),
        ("auto-approval", "IrnBru allows a matching request under an existing rule or approval window without asking again.")
    ]
    private var entries: [(range: NSRange, definition: String)] = []
    private var hoverArea: NSTrackingArea?
    private var activeRange: NSRange?
    private let popup = NSPopover()
    var isDefinitionVisible: Bool { popup.isShown }

    convenience init(_ text: String, font: NSFont = .systemFont(ofSize: NSFont.systemFontSize),
                     color: NSColor = .labelColor, indent: CGFloat = 0) {
        self.init(wrappingLabelWithString: text)
        self.font = font
        textColor = color
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = indent
        paragraph.headIndent = indent
        let value = NSMutableAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: paragraph
        ])
        for (pattern, definition) in Self.definitions {
            let regex = try! NSRegularExpression(pattern: "\\b" + pattern + "\\b", options: .caseInsensitive)
            for match in regex.matches(in: text, range: NSRange(location: 0, length: value.length)) {
                entries.append((match.range, definition))
                value.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.union(.patternDot).rawValue, range: match.range)
            }
        }
        attributedStringValue = value
        if !entries.isEmpty {
            setAccessibilityHelp(entries.map { value.attributedSubstring(from: $0.range).string + ". " + $0.definition }.joined(separator: " "))
        }
        popup.animates = false
        popup.behavior = .transient
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        guard !entries.isEmpty else { return }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInActiveApp, .mouseEnteredAndExited, .mouseMoved], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { updateHover(event) }
    override func mouseMoved(with event: NSEvent) { updateHover(event) }
    override func mouseExited(with event: NSEvent) { dismiss() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        dismiss()
        super.viewWillMove(toWindow: newWindow)
    }

    // AppKit supplies screen-space bounds from the same layout that draws the label.
    // Test each line separately so a wrapped term does not capture nearby prose.
    func entry(at screenPoint: NSPoint) -> (range: NSRange, definition: String, anchor: NSRect)? {
        for entry in entries {
            let first = accessibilityLine(for: entry.range.location)
            let last = accessibilityLine(for: NSMaxRange(entry.range) - 1)
            guard first != NSNotFound, last != NSNotFound, first <= last else { continue }
            for line in first...last {
                let fragment = NSIntersectionRange(entry.range, accessibilityRange(forLine: line))
                guard fragment.length > 0 else { continue }
                let rect = accessibilityFrame(for: fragment)
                if rect.contains(screenPoint) { return (entry.range, entry.definition, rect) }
            }
        }
        return nil
    }

    private func updateHover(_ event: NSEvent) {
        guard let window, let hit = entry(at: window.convertPoint(toScreen: event.locationInWindow)) else {
            dismiss()
            return
        }
        guard activeRange != hit.range || !popup.isShown else { return }
        dismiss()
        activeRange = hit.range
        let label = NSTextField(wrappingLabelWithString: hit.definition)
        let controller = NSViewController()
        let stack = NSStackView(views: [label])
        stack.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        label.widthAnchor.constraint(equalToConstant: 245).isActive = true
        // Resolve the wrapped text height before measuring the stack with its insets.
        stack.layoutSubtreeIfNeeded()
        controller.view = stack
        popup.contentViewController = controller
        popup.contentSize = stack.fittingSize
        popup.show(relativeTo: convert(window.convertFromScreen(hit.anchor), from: nil), of: self, preferredEdge: .maxY)
    }

    private func dismiss() {
        activeRange = nil
        if popup.isShown { popup.close() }
    }
}
