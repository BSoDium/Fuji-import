// Draws Fuji Cull's icon into an .iconset folder:  swift make_icon.swift <out.iconset>
//
// One idea, few shapes (Apple's app icon guidance): a star, the pick, inside autofocus brackets, the check for
// sharpness. Large, solid shapes on a warm gradient, so it still reads at 16 px and takes the system's highlights
// well. The tile is a rounded rectangle on the 824/1024 grid (radius 185): macOS 27 shows that as is, while a
// superellipse got shrunk onto a grey plate ("icon jail"). A layered Icon Composer icon would be the next step.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func star(center c: CGPoint, outer R: CGFloat, inner r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    for i in 0..<10 {
        let rad = i % 2 == 0 ? R : r
        let t = CGFloat.pi / 2 + CGFloat(i) * .pi / 5
        let pt = CGPoint(x: c.x + rad * cos(t), y: c.y + rad * sin(t))
        i == 0 ? p.move(to: pt) : p.addLine(to: pt)
    }
    p.closeSubpath()
    return p
}

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = CGPath(roundedRect: tile, cornerWidth: s * 185 / 1024, cornerHeight: s * 185 / 1024, transform: nil)

    // Background: a warm gradient, lighter at the top, as if lit from above.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let bg = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                        colors: [rgb(1.00, 0.74, 0.33), rgb(0.96, 0.45, 0.24), rgb(0.86, 0.26, 0.22)] as CFArray,
                        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])

    let c = CGPoint(x: s / 2, y: s / 2)
    // A soft "print" behind the brackets: a translucent layer for depth, not a detail to read.
    let card = CGRect(x: c.x - s * 0.23, y: c.y - s * 0.17, width: s * 0.46, height: s * 0.34)
    ctx.addPath(CGPath(roundedRect: card, cornerWidth: s * 0.045, cornerHeight: s * 0.045, transform: nil))
    ctx.setFillColor(rgb(1, 1, 1, 0.16))
    ctx.fillPath()

    // Autofocus brackets: thick strokes with round ends, nothing thin.
    let af = card.insetBy(dx: -s * 0.035, dy: -s * 0.035)
    let len = af.height * 0.30
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: rgb(0.45, 0.08, 0.02, 0.35))
    ctx.setStrokeColor(rgb(1, 1, 1))
    ctx.setLineWidth(s * 0.04)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for (x, y, dx, dy) in [(af.minX, af.minY, 1.0, 1.0), (af.maxX, af.minY, -1.0, 1.0),
                           (af.minX, af.maxY, 1.0, -1.0), (af.maxX, af.maxY, -1.0, -1.0)] {
        ctx.move(to: CGPoint(x: x + dx * len, y: y))
        ctx.addLine(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x, y: y + dy * len))
    }
    ctx.strokePath()

    // The pick.
    let pick = star(center: CGPoint(x: c.x, y: c.y - s * 0.005), outer: s * 0.12, inner: s * 0.053)
    ctx.addPath(pick)
    ctx.setFillColor(rgb(1, 1, 1))
    ctx.setStrokeColor(rgb(1, 1, 1))
    ctx.setLineWidth(s * 0.03)            // softens the points, as SF Symbols' star.fill
    ctx.drawPath(using: .fillStroke)
    ctx.restoreGState()

    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
