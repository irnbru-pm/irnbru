import AppKit

public extension NSColor {
    static let irnBruAmber = NSColor(srgbRed: 1, green: 0.51, blue: 0.04, alpha: 1)

    // Package status stays orange even when macOS overrides the control accent.
    static let irnBruOrangeInk = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua { return irnBruAmber }
        return NSColor(named: "AccentColor") ?? NSColor(srgbRed: 0.75, green: 0.29, blue: 0.01, alpha: 1)
    }

    // Native controls use white labels. Brighten only the default orange for text on dark surfaces.
    static let irnBruAccentInk = NSColor(name: nil) { _ in
        guard let brand = NSColor(named: "AccentColor"),
              NSColor.controlAccentColor.usingColorSpace(.sRGB) == brand.usingColorSpace(.sRGB)
        else { return .controlAccentColor }
        return irnBruOrangeInk
    }

    static let reviewWarning = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemYellow
            : NSColor(srgbRed: 0.47, green: 0.36, blue: 0, alpha: 1)
    }
}
