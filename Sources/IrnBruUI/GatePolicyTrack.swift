import AppKit
import IrnBruAuthorization

/// AV4's split allow/deny track, rendered in AppKit rather than hosted SwiftUI.
@MainActor final class GatePolicyTrack: NSView {
    private let tool: GatePolicyTool
    private var regions: GatePolicyRegions
    private let changed: (Bool, Int) -> Void
    private let requiredBoundary: Int?
    private var dragStart: GatePolicyRegions?
    private var requestedFocus: Bool?
    private var handles: [BoundaryHandle] = []
    override var isFlipped: Bool { true }
    init(tool: GatePolicyTool, access: SecretGateProtection, denial: SecretGateProtection?, requiredAccess: SecretGateProtection? = nil, changed: @escaping (Bool, Int) -> Void) {
        self.tool = tool; regions = GatePolicyRegions(tool: tool, protection: access, denial: denial); self.changed = changed
        requiredBoundary = requiredAccess.flatMap { GatePolicyRegions.levels(for: tool).firstIndex(of: $0) }.map { $0 + 1 }
        super.init(frame: .zero)
        for isAllow in [true, false] {
            let handle = BoundaryHandle(isAllow: isAllow)
            handle.adjust = { [weak self] delta in self?.adjust(isAllow, delta: delta) }
            let drag = NSPanGestureRecognizer(target: self, action: #selector(drag(_:)))
            handle.addGestureRecognizer(drag); handles.append(handle); addSubview(handle)
        }
        heightAnchor.constraint(equalToConstant: 60).isActive = true
        if let requiredAccess, requiredBoundary != nil {
            let help = "For this operation, move both boundaries to or beyond " + GatePolicyRegions.title(requiredAccess, tool: tool) + ". Use the arrow keys to adjust this boundary. Changes stay pending until reviewed."
            for handle in handles { handle.setAccessibilityHelp(help) }
        }
        updateHandles()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    static func columnHeadings(tool: GatePolicyTool) -> NSStackView {
        let titles = GatePolicyRegions.levels(for: tool).map { GatePolicyRegions.title($0, tool: tool) } + (tool == .ssh ? [] : ["Unknown"])
        let columns = NSStackView(views: titles.map { title in
            let label = NSTextField(wrappingLabelWithString: title)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            return label
        })
        columns.distribution = .fillEqually
        columns.spacing = 0
        return columns
    }

    func update(access: SecretGateProtection, denial: SecretGateProtection?) {
        regions = GatePolicyRegions(tool: tool, protection: access, denial: denial)
        updateHandles()
        if handles[1].isHidden, window?.firstResponder === handles[1] {
            window?.makeFirstResponder(handles[0])
        }
    }

    func restoreFocus(toAllow allow: Bool) { requestedFocus = allow }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let requestedFocus, let window {
            let handle = handles[requestedFocus ? 0 : 1]
            window.makeFirstResponder(handle.isHidden ? handles[0] : handle)
            self.requestedFocus = nil
        }
    }
    private var track: NSRect { NSRect(x: 11, y: 10, width: max(1, bounds.width - 22), height: 40) }
    override func layout() { super.layout(); updateHandles() }
    private func updateHandles() {
        handles[1].isHidden = min(regions.allowEnd, regions.denyStart) == regions.columnCount
        for (index, boundary) in [regions.allowEnd, regions.denyStart].enumerated() {
            handles[index].frame = NSRect(x: track.minX + track.width * CGFloat(boundary) / CGFloat(regions.columnCount) - 11, y: index == 0 ? 9 : 29, width: 22, height: 22)
            handles[index].setAccessibilityValue(index == 0 ? GatePolicyRegions.title(regions.protection(at: boundary), tool: tool) : regions.denial(at: boundary).map { $0 == .noAccess ? "All operations" : GatePolicyRegions.title($0, tool: tool) } ?? "None")
        }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let effective = min(regions.allowEnd, regions.denyStart)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let approvalOpacity: CGFloat = dark ? 0.16 : 0.08
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: track, xRadius: 5, yRadius: 5).addClip()
        for (start, end, title, symbol, color) in [(0, effective, "Allow", "checkmark", NSColor.systemGreen), (effective, regions.denyStart, "Approval Required", "hand.raised", NSColor.secondaryLabelColor), (regions.denyStart, regions.columnCount, "Deny", "nosign", NSColor.systemRed)] where end > start {
            let rect = NSRect(x: track.minX + track.width * CGFloat(start) / CGFloat(regions.columnCount), y: 10, width: track.width * CGFloat(end - start) / CGFloat(regions.columnCount), height: 40)
            color.withAlphaComponent(color == .secondaryLabelColor ? approvalOpacity : dark ? 0.30 : 0.25).setFill(); rect.fill()
            let font = NSFont.systemFont(ofSize: 11)
            let textWidth = min((title as NSString).size(withAttributes: [.font: font]).width, max(0, rect.width - 26))
            let startX = rect.midX - (textWidth + 20) / 2
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [.labelColor]))
            image?.draw(in: NSRect(x: startX, y: 23, width: 13, height: 13), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let paragraph = NSMutableParagraphStyle(); paragraph.lineBreakMode = .byTruncatingTail
            (title as NSString).draw(in: NSRect(x: startX + 20, y: 23, width: textWidth, height: 16), withAttributes: [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph])
        }
        for boundary in 1..<regions.columnCount {
            NSColor.labelColor.withAlphaComponent(boundary == regions.levels.count ? 0.4 : 0.12).setFill()
            NSRect(x: track.minX + track.width * CGFloat(boundary) / CGFloat(regions.columnCount), y: 10, width: boundary == regions.levels.count ? 2 : 1, height: 8).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        if regions.allowEnd != regions.denyStart {
            for (boundary, color, y) in [(regions.allowEnd, NSColor.systemGreen, CGFloat(30)), (regions.denyStart, NSColor.systemRed, CGFloat(10))] where boundary > 0 && boundary < regions.columnCount {
                color.setFill(); NSRect(x: track.minX + track.width * CGFloat(boundary) / CGFloat(regions.columnCount), y: y, width: 0.5, height: 20).fill()
            }
        }
        if let requiredBoundary {
            let x = track.minX + track.width * CGFloat(requiredBoundary) / CGFloat(regions.columnCount)
            let color = NSColor.systemOrange
            color.setStroke()
            let marker = NSBezierPath()
            marker.move(to: NSPoint(x: x, y: track.minY - 2))
            marker.line(to: NSPoint(x: x, y: track.maxY + 2))
            marker.lineWidth = 1.5
            marker.setLineDash([3, 2], count: 2, phase: 0)
            marker.stroke()
            color.setFill()
            let pointer = NSBezierPath()
            pointer.move(to: NSPoint(x: x, y: track.maxY + 2))
            pointer.line(to: NSPoint(x: x - 5, y: track.maxY + 9))
            pointer.line(to: NSPoint(x: x + 5, y: track.maxY + 9))
            pointer.close()
            pointer.fill()
        }
    }
    @objc private func drag(_ gesture: NSPanGestureRecognizer) {
        guard let handle = gesture.view as? BoundaryHandle else { return }
        if gesture.state == .began { dragStart = regions }
        if gesture.state == .cancelled || gesture.state == .failed {
            if let dragStart { regions = dragStart; self.dragStart = nil; updateHandles() }
            return
        }
        window?.makeFirstResponder(handle)
        let boundary = regions.snappedBoundary(fraction: (gesture.location(in: self).x - track.minX) / track.width)
        let next = min(handle.isAllow ? regions.levels.count : regions.columnCount, boundary)
        if gesture.state == .changed || gesture.state == .began {
            let access = handle.isAllow ? regions.protection(at: next) : regions.protection(at: regions.allowEnd)
            let denial = handle.isAllow ? regions.denial(at: regions.denyStart) : regions.denial(at: next)
            regions = GatePolicyRegions(tool: tool, protection: access, denial: denial); updateHandles()
        } else if gesture.state == .ended { changed(handle.isAllow, next) }
    }
    private func adjust(_ allow: Bool, delta: Int) {
        let current = allow ? regions.allowEnd : regions.denyStart
        changed(allow, min(allow ? regions.levels.count : regions.columnCount, max(0, current + delta)))
    }
}

@MainActor private final class BoundaryHandle: NSView {
    let isAllow: Bool
    var adjust: ((Int) -> Void)?
    override var acceptsFirstResponder: Bool { !isHidden }
    init(isAllow: Bool) {
        self.isAllow = isAllow; super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.slider)
        setAccessibilityLabel(isAllow ? "Allow through" : "Deny from")
        setAccessibilityHelp("Use the arrow keys to adjust this boundary. Changes stay pending until reviewed.")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func draw(_ dirtyRect: NSRect) {
        let focused = window?.firstResponder === self
        let tint: NSColor = focused ? .controlAccentColor : isAllow ? .systemGreen : .systemRed
        let path = NSBezierPath(roundedRect: NSRect(x: 4, y: 0.5, width: 14, height: 21), xRadius: 4, yRadius: 4)
        NSColor.controlBackgroundColor.setFill(); path.fill(); tint.withAlphaComponent(focused ? 0.9 : 0.45).setStroke(); path.lineWidth = focused ? 2 : 1; path.stroke()
        tint.setFill()
        for x: CGFloat in [8, 12.5] { NSBezierPath(roundedRect: NSRect(x: x, y: 6.5, width: 1.5, height: 9), xRadius: 0.75, yRadius: 0.75).fill() }
    }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
    override func keyDown(with event: NSEvent) {
        if [123, 125].contains(event.keyCode) { adjust?(-1) }
        else if [124, 126].contains(event.keyCode) { adjust?(1) }
        else { super.keyDown(with: event) }
    }
    override func accessibilityPerformIncrement() -> Bool { adjust?(1); return true }
    override func accessibilityPerformDecrement() -> Bool { adjust?(-1); return true }
}
