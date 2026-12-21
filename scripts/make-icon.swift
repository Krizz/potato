import AppKit

let symbol = NSImage(contentsOfFile: "Resources/PotatoTemplate.svg")!

func render(_ size: CGFloat) -> Data {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        let inset = rect.width * 0.1
        let tile = rect.insetBy(dx: inset, dy: inset)
        let radius = tile.width * 0.225
        NSColor.black.setFill()
        NSBezierPath(roundedRect: tile, xRadius: radius, yRadius: radius).fill()

        let glyph = tile.insetBy(dx: tile.width * 0.13, dy: tile.height * 0.13).integral
        let colored = NSImage(size: glyph.size, flipped: false) { bounds in
            let gradient = NSGradient(colors: [
                NSColor(srgbRed: 0.37, green: 0.92, blue: 0.83, alpha: 1),
                NSColor(srgbRed: 0.22, green: 0.74, blue: 0.97, alpha: 1),
                NSColor(srgbRed: 0.51, green: 0.55, blue: 0.97, alpha: 1),
            ])!
            // A single color per column avoids gradient dithering that inflates the icon's PNGs.
            for x in 0..<Int(bounds.width) {
                gradient.interpolatedColor(atLocation: CGFloat(x) / bounds.width).setFill()
                NSRect(x: CGFloat(x), y: 0, width: 1, height: bounds.height).fill()
            }
            symbol.draw(in: bounds, from: .zero, operation: .destinationIn, fraction: 1)
            return true
        }
        colored.draw(in: glyph)
        return true
    }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try! render(CGFloat(points)).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
    try! render(CGFloat(points * 2)).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! iconutil.run()
iconutil.waitUntilExit()
