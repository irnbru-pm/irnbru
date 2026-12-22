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

## Onboarding

[Tour](../Sources/IrnBruApp/Resources/Tour) contains 2× ScreenCaptureKit captures of the helper’s own windows in light mode. Use the package review and approval card test fixtures with ChatGPT as the sample launcher, its installed app icon, a generic computer name and TestSensor for the Touch ID prompt. TestSensor leaves the fingerprint blank. For captures only, center the 24 pt regular `touchid` SF Symbol in system red inside the LAAuthenticationView bounds. Capture the window without its shadow. The welcome view adds the shadow and background separately.

- Icon.png is a 400 px copy of Resources/AppIcon.png.
- Dial.png is the 640 px transparent dial extracted from the approved rotary selector concept with built-in imagegen.

> Use case: background-extraction. Image 1 is the edit target. Extract ONLY the physical circular knob from the center, preserving the precise reference brushed steel radially polished ring, orange glowing indicator at twelve o’clock, dark knurled outer edge and graphite black center with upright silver geometric IrnBru package symbol exactly. Perfectly centered front view, circular, extremely tight square crop, fills 98% of image width. Transparent background. Remove all text, UI, surrounding tick marks, cast shadow, backdrop and everything outside the metal knob. High resolution production asset.

- ClickPackages.png is the same review as Packages.png with Touch ID off.
- Packages.png shows PackageOperationWindow reviewing jq and oniguruma.
- Credentials.png shows ApprovalCard for GitHub token disclosure.
- Agents.png shows ApprovalCard for ChatGPT requesting AWS access for `aws s3 rm`.
- Backdrop.jpg uses built-in imagegen with this prompt

> Use case: stylized-concept. Landscape 3:2 wallpaper only for a macOS onboarding feature explorer. Full bleed luminous apricot and coral flowing folded translucent glass ribbons, broad diagonal overlapping arcs with a rich vermilion and raspberry lower left sweeping toward a soft peach upper right. Quiet center behind future screenshots. Minimal elegant Mac desktop wallpaper. No text, UI, objects, icons, borders or shadows.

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

## Migration artwork

The Tour assets YOLO.png, Sensible.png and Paranoid.png are 384 px transparent illustrations extracted from the three-package concept with built-in imagegen.

> Use case: background-extraction. Image 1 is the edit target. Extract ONLY the LEFT open case with glowing amber interior exactly as shown. One single 3D app illustration on transparent background, tight square crop with 5% padding. Preserve reference viewpoint, finish, materials, silver brand mark. No text, UI, tiles, shadows outside the object or other objects.

> Use case: background-extraction. Image 1 is the edit target. Extract ONLY the MIDDLE closed graphite case with silver latch exactly as shown. One single 3D app illustration on transparent background, tight square crop with 5% padding. Preserve reference viewpoint, finish, materials, silver brand mark. No text, UI, tiles, shadows outside the object or other objects.

> Use case: background-extraction. Image 1 is the edit target. Extract ONLY the RIGHT armored vault with wheel exactly as shown. One single 3D app illustration on transparent background, tight square crop with 5% padding. Preserve reference viewpoint, finish, materials, silver brand mark. No text, UI, tiles, shadows outside the object or other objects.
