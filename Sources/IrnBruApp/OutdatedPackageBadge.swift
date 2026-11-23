import AppKit

@MainActor enum OutdatedPackageBadge {
    static func image(count: Int) -> NSImage? {
        guard count > 0 else { return nil }
        let number = NSAttributedString(string: count.formatted(), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor.black,
        ])
        let textSize = number.size()
        let height: CGFloat = 16
        let size = NSSize(width: max(height, ceil(textSize.width) + 8), height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.systemOrange.setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            number.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            return true
        }
        image.accessibilityDescription = "\(count.formatted()) outdated"
        return image
    }
}
