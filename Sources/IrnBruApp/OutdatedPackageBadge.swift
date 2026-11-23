import AppKit

@MainActor enum OutdatedPackageBadge {
    static func image(count: Int, leftPadding: CGFloat = 0, outlined: Bool = false) -> NSImage? {
        guard count > 0 else { return nil }
        let number = NSAttributedString(string: count.formatted(), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.systemOrange.blended(withFraction: 0.60, of: .black) ?? .labelColor,
        ])
        let textSize = number.size()
        let height: CGFloat = 16
        let border: CGFloat = outlined ? 1 : 0
        let width = max(height, ceil(textSize.width) + 8)
        let size = NSSize(width: leftPadding + width + 2 * border, height: height + 2 * border)
        let image = NSImage(size: size, flipped: false) { bounds in
            let outer = bounds.divided(atDistance: leftPadding, from: .minXEdge).remainder
            if outlined {
                NSColor.white.withAlphaComponent(0.5).setFill()
                NSBezierPath(roundedRect: outer, xRadius: outer.height / 2, yRadius: outer.height / 2).fill()
            }
            let rect = outer.insetBy(dx: border, dy: border)
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            number.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            return true
        }
        image.accessibilityDescription = "\(count.formatted()) outdated"
        return image
    }
}
