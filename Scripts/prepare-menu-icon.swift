#!/usr/bin/env swift
import AppKit

// Leave breathing room around the 16-point mark in the 18-point template slot.
let root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let output = root.appendingPathComponent("Build/Icons")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let source = NSBitmapImageRep(data: try Data(contentsOf: root.appendingPathComponent("Resources/MenuBarSource.png")))!
var left = source.pixelsWide, top = source.pixelsHigh, right = 0, bottom = 0
for y in 0..<source.pixelsHigh {
    for x in 0..<source.pixelsWide where source.colorAt(x: x, y: y)!.alphaComponent > 0.01 {
        left = min(left, x); right = max(right, x)
        top = min(top, y); bottom = max(bottom, y)
    }
}
let cropped = source.cgImage!.cropping(to: CGRect(x: left, y: top, width: right-left+1, height: bottom-top+1))!
let image = NSImage(cgImage: cropped, size: .zero)
for scale in [1, 2] {
    let pixels = 18 * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    let factor = CGFloat(16 * scale) / max(image.size.width, image.size.height)
    let size = NSSize(width: image.size.width * factor, height: image.size.height * factor)
    image.draw(in: NSRect(x: (CGFloat(pixels)-size.width)/2, y: (CGFloat(pixels)-size.height)/2,
                         width: size.width, height: size.height))
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try bitmap.representation(using: .png, properties: [:])!.write(to:
        output.appendingPathComponent("NSMenuItem\(suffix).png"), options: .atomic)
}
