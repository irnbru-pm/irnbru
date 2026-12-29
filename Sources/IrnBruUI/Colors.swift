import AppKit

public extension NSColor {
    static let irnBruAmber = NSColor(srgbRed: 1, green: 0.51, blue: 0.04, alpha: 1)

    // Native controls use white labels. Brighten only the default orange for text on dark surfaces.
    static let irnBruAccentInk = NSColor(name: nil) { appearance in
        guard let brand = NSColor(named: "AccentColor"),
              NSColor.controlAccentColor.usingColorSpace(.sRGB) == brand.usingColorSpace(.sRGB)
        else { return .controlAccentColor }
        return appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? irnBruAmber : brand
    }

    static let reviewWarning = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemYellow
            : NSColor(srgbRed: 0.47, green: 0.36, blue: 0, alpha: 1)
    }
}
