# Application artwork

- `AppIcon.png`: supplied IRNBRU artwork, preserved as received.
- `Build/Icons/AppIcon.icns`: macOS icon sizes generated from the square artwork, filling
  each icon slot edge to edge without added padding.
  Regenerate with `swift Scripts/prepare-app-icon.swift` from the checkout root.
- `MenuBarSource.png`: imagegen's transparent, monochrome adaptation of the
  app icon's layered cube emblem.
- `Build/Icons/NSMenuItem.png` and `Build/Icons/NSMenuItem@2x.png`: 18-point template images generated
  with `swift Scripts/prepare-menu-icon.swift`. The icon follows the menu bar
  foreground color, with a “Write Access” label while a grant is active.

The app build generates all three icons before signing. The main app and its menu-bar helper share a hardlinked copy of AppIcon.icns.
The helper uses the NSMenuItem template images for its menu-bar item.

## Menu bar generation

Generated with the built-in imagegen tool using AppIcon.png as reference and
transparent background enabled. Final prompt:

> Use case: style-transfer. Asset type: macOS menu bar template icon for IrnBru, legible at 18x18 points. Reference image: supplied metal latch box app icon. Derive a radically simplified flat monochrome symbol from the distinctive layered cube emblem on the lower half of the box: diamond top and two stacked chevrons forming left and right cube faces. Isolate just that emblem, discard the box enclosure and latch entirely. Solid pure black bold geometric shapes with generously wide transparent gaps, rounded tips very subtly. Balanced square silhouette occupying 90 percent of canvas. Actual transparent background and transparent negative space, no white fill. No metal, shading, gradients, texture, outlines, text, shadow, border or extra details. It must stay recognizable as a layered package/cube at tiny menu bar size.
