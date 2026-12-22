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

## Onboarding

[Tour](../Sources/IrnBruApp/Resources/Tour) contains 2× ScreenCaptureKit captures of the helper’s own windows in light mode. Use the package review and approval card test fixtures with each sample launcher’s installed app icon, a generic computer name and TestSensor for the Touch ID prompt. TestSensor leaves the fingerprint blank. For captures only, center the 24 pt regular `touchid` SF Symbol in system red inside the LAAuthenticationView bounds. Capture the window without its shadow. The welcome view adds the shadow and background separately.

- Icon.png is a 400 px copy of Resources/AppIcon.png.
- Dial.png is the 640 px transparent dial extracted from the approved rotary selector concept with built-in imagegen.

> Use case: background-extraction. Image 1 is the edit target. Extract ONLY the physical circular knob from the center, preserving the precise reference brushed steel radially polished ring, orange glowing indicator at twelve o’clock, dark knurled outer edge and graphite black center with upright silver geometric IrnBru package symbol exactly. Perfectly centered front view, circular, extremely tight square crop, fills 98% of image width. Transparent background. Remove all text, UI, surrounding tick marks, cast shadow, backdrop and everything outside the metal knob. High resolution production asset.

- Issue.png shows Claude requesting `gh issue create`. Bucket.png shows Grok Bot requesting `aws s3 rb s3://project-archive`. ClickIssue.png and ClickBucket.png show the same requests with Touch ID off. Hide the window controls before capturing.
- ClickPackages.png is the same review as Packages.png with Touch ID off.
- Packages.png shows PackageOperationWindow reviewing ChatGPT’s request to install jq and oniguruma.
- Credentials.png shows ApprovalCard for GitHub token disclosure.
- Agents.png shows ApprovalCard for ChatGPT requesting AWS access for `aws s3 rm`.
- The welcome screen uses the Docker, Git, Go, Kubernetes, Node.js, npm, Python, Ruby and Rust SVGs from [Simple Icons v14](https://github.com/simple-icons/simple-icons/tree/14.15.0/icons), alongside the existing sidebar marks and SF Symbols.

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
