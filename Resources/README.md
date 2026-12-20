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

## Onboarding illustration

- Tool: `built-in image_gen (transparent_background: true)`
- Asset: [Onboarding.png](../Sources/IrnBruApp/Resources/Onboarding.png)

> Use case: illustration-story. Asset type: compact macOS developer-tool onboarding illustration. Draw an exquisite, friendly editorial line drawing of an open cardboard parcel with a little leafy sprig growing out of it, suggesting tools finding a new home. Thin confident flowing ink contours, gently irregular hand-drawn curves, elegant botanical leaves and believable folded box flaps. A few delicate short hatch marks for craft, no dense shading. Single muted medium blue ink, readable on both white and dark app backgrounds. Landscape composition, subject centered and closely framed, about 2:1 width to height. Transparent background, transparent interiors between strokes. No text, no lettering, no gradients, no filled backdrop, no border, no watermark, no extra objects. Sophisticated and warm, not a geometric wireframe or clip-art icon.

## Onboarding mural

- Tool: `built-in image_gen (transparent_background: true)`
- Reference: [AppIcon.png](../Resources/AppIcon.png)
- Asset: [OnboardingMural.png](../Sources/IrnBruApp/Resources/OnboardingMural.png)

> Use case: illustration-story. Asset: wide onboarding mural for the IrnBru macOS app, approximately 3:1 landscape. Reference image is the actual IrnBru logo/app icon; preserve its distinctive dark graphite-blue metal package, brushed silver latch, and silver geometric package emblem. Reimagine that same package as an OPEN three-dimensional container, lid lifted, with several smaller packages emerging and floating outward in a graceful arc across the entire banner from far left to far right. Keep the main branded open container at center, smaller parcels varied in size and rotation on both sides. Premium polished macOS icon illustration, soft studio lighting and restrained detail matching the supplied logo. Clearly recognizable logo emblem on the main container front. Compose as a full-width mural, use almost all canvas width, keep every object fully visible with a small even margin. Transparent background and space between objects, no backdrop, no frame, no floor, no text or lettering, no plants, no watermark. The asset will display at 484 by about 170 points, so prioritize a readable silhouette and bold clean forms.

## Disk image

`DMG.DS_Store` is a Finder layout template for the IrnBru volume. It references
`.background.jpg` at the volume root. The 768 × 544 window includes a 32 pt
title bar. The 128 pt icons sit at (200, 202) and (568, 202) in the content
area. The release build copies the template so it can run without Finder.

To regenerate the 2× background with its engraved arrow, run from the repo root
with ImageMagick 7 and set `SOURCE_PNG` to the original silver case artwork:

```sh
magick "$SOURCE_PNG" -fill none -strokewidth 12 \
  -stroke '#ffffffaa' -draw "path 'M 680,408 L 856,408 M 814,366 L 856,408 814,450'" \
  -stroke '#626569' -draw "path 'M 680,405 L 856,405 M 814,363 L 856,405 814,447'" \
  -strip -units PixelsPerInch -density 144 -quality 85 Resources/DMG.jpg
```
