// Regenerate the iPad app icon with: xcrun swift -module-cache-path .build/ModuleCache tools/generate-ipad-icon.swift
import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                             isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
NSColor(red: 0.15, green: 0.23, blue: 0.19, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: size, height: size).fill()
// A subtle board gives the icon the same sage-and-cream palette as the app.
for row in 0..<4 {
    for column in 0..<4 {
        let light = (row + column).isMultiple(of: 2)
        NSColor(calibratedWhite: light ? 1 : 0, alpha: light ? 0.06 : 0.08).setFill()
        NSRect(x: column * 256, y: row * 256, width: 256, height: 256).fill()
    }
}
let font = NSFont(name: "Apple Symbols", size: 850) ?? NSFont.systemFont(ofSize: 850)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowOffset = NSSize(width: 0, height: -14)
shadow.shadowBlurRadius = 18
let knight = NSAttributedString(string: "♞", attributes: [
    .font: font,
    .foregroundColor: NSColor(red: 0.98, green: 0.96, blue: 0.86, alpha: 1),
    .shadow: shadow
])
let glyphSize = knight.size()
knight.draw(at: NSPoint(x: (CGFloat(size) - glyphSize.width) / 2,
                       y: (CGFloat(size) - glyphSize.height) / 2 + 20))
NSGraphicsContext.restoreGraphicsState()
// Export RGB without an alpha channel, as required for App Store app icons.
let rgb = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                          bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: size * 3, bitsPerPixel: 24)!
for y in 0..<size {
    for x in 0..<size {
        let source = bitmap.bitmapData! + y * bitmap.bytesPerRow + x * 4
        let destination = rgb.bitmapData! + y * rgb.bytesPerRow + x * 3
        destination[0] = source[0]
        destination[1] = source[1]
        destination[2] = source[2]
    }
}
let data = rgb.representation(using: .png, properties: [:])!
try data.write(to: URL(fileURLWithPath: "iOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png"))
