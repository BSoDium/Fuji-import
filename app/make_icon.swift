// Draws the app icon (an SD card on a blue tile) into an .iconset folder:  swift make_icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(calibratedRed: r, green: g, blue: b, alpha: 1) }
let blue = (rgb(0.20, 0.55, 0.98), rgb(0.05, 0.30, 0.80))

// A rounded tile with a vertical gradient and a white SF Symbol in the middle.
func draw(_ px: Int, symbol: String, colors: (NSColor, NSColor)) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let tile = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let shape = NSBezierPath(roundedRect: tile, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: colors.0, ending: colors.1)!.draw(in: shape, angle: -90)
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .regular)
    guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(config) else { fatalError("no SF Symbol named \(symbol)") }
    let box = glyph.size
    // Tint the monochrome glyph white, keeping any cut-outs.
    let image = NSImage(size: box, flipped: false) { rect in
        glyph.draw(in: rect)
        NSColor.white.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    image.draw(in: NSRect(x: (s - box.width) / 2, y: (s - box.height) / 2, width: box.width, height: box.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base, symbol: "sdcard.fill", colors: blue).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2, symbol: "sdcard.fill", colors: blue)
        .write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
