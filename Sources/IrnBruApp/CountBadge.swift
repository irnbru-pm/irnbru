import AppKit
import IrnBruUI

@MainActor enum CountBadge {
    enum Kind { case outdated, openGrants }

    // Match the website’s purple in each appearance, independent of the system accent.
    private static let grantFill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 190/255, green: 164/255, blue: 1, alpha: 1)
            : NSColor(srgbRed: 104/255, green: 65/255, blue: 204/255, alpha: 1)
    }
    private static let grantInk = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 36/255, green: 20/255, blue: 73/255, alpha: 1)
            : .white
    }

    static func image(count: Int, kind: Kind, leftPadding: CGFloat = 0) -> NSImage? {
        guard count > 0 else { return nil }
        let fill: NSColor = kind == .openGrants ? grantFill : .irnBruAmber
        let ink: NSColor = kind == .openGrants ? grantInk : (fill.blended(withFraction: 0.76, of: .black) ?? .labelColor)
        let number = NSAttributedString(string: count.formatted(), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: ink,
        ])
        let textSize = number.size()
        let height: CGFloat = 16
        let size = NSSize(width: leftPadding + max(height, ceil(textSize.width) + 8), height: height)
        let image = NSImage(size: size, flipped: false) { bounds in
            let rect = bounds.divided(atDistance: leftPadding, from: .minXEdge).remainder
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: height / 2, yRadius: height / 2).fill()
            if kind == .openGrants {
                NSColor.white.withAlphaComponent(0.8).setStroke()
                let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: height / 2, yRadius: height / 2)
                border.lineWidth = 1
                border.stroke()
            }
            number.draw(at: NSPoint(x: rect.midX - textSize.width / 2, y: rect.midY - textSize.height / 2))
            return true
        }
        if kind == .openGrants { image.cacheMode = .never }
        image.accessibilityDescription = kind == .outdated ? "\(count.formatted()) outdated" : "\(count.formatted()) open grant\(count == 1 ? "" : "s")"
        return image
    }
}
