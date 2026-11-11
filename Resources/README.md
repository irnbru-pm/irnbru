# Application artwork

- `AppIcon.png`: supplied IRNBRU artwork, preserved as received.
- `AppIcon.icns`: macOS icon sizes generated from the square artwork, filling
  each icon slot edge to edge without added padding.
  Regenerate with `swift scripts/prepare-app-icon.swift` from the checkout root.
- `NSMenuItem.png`: the existing Automic Vault menu-bar shield from AV4. It is
  rendered as a template image at 15 × 18 points; active temporary Write Access
  retains its orange tint and text.

The main application and menu-bar helper deliberately use different artwork.
