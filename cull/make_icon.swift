// Draws Fuji Cull's icon into an .iconset folder:  swift make_icon.swift <out.iconset>
// Two photo prints, one over the other (the JPEG and RAW of one shot), on a graphite tile, the front one framed by
// an autofocus area: looking closely to pick the keeper.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func print(_ ctx: CGContext, center: CGPoint, size: CGSize, angle: CGFloat, colors: [NSColor], s: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let r = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.035, color: rgb(0, 0, 0, 0.45).cgColor)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: s * 0.018, cornerHeight: s * 0.018, transform: nil))
    ctx.setFillColor(rgb(0.97, 0.96, 0.94).cgColor)
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0)
    let border = s * 0.022
    let img = r.insetBy(dx: border, dy: border)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: img, cornerWidth: s * 0.008, cornerHeight: s * 0.008, transform: nil))
    ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.cgColor) as CFArray,
                       locations: nil)!
    ctx.drawLinearGradient(g, start: CGPoint(x: img.minX, y: img.maxY), end: CGPoint(x: img.maxX, y: img.minY), options: [])
    // A low horizon and a sun: reads as a photo at any size.
    ctx.setFillColor(rgb(1, 1, 1, 0.85).cgColor)
    let sun = img.width * 0.16
    ctx.fillEllipse(in: CGRect(x: img.minX + img.width * 0.62, y: img.minY + img.height * 0.52, width: sun, height: sun))
    ctx.setFillColor(rgb(0, 0, 0, 0.28).cgColor)
    ctx.move(to: CGPoint(x: img.minX, y: img.minY))
    ctx.addLine(to: CGPoint(x: img.minX, y: img.minY + img.height * 0.34))
    ctx.addLine(to: CGPoint(x: img.minX + img.width * 0.32, y: img.minY + img.height * 0.55))
    ctx.addLine(to: CGPoint(x: img.minX + img.width * 0.58, y: img.minY + img.height * 0.30))
    ctx.addLine(to: CGPoint(x: img.maxX, y: img.minY + img.height * 0.42))
    ctx.addLine(to: CGPoint(x: img.maxX, y: img.minY))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.restoreGState()
}

func brackets(_ ctx: CGContext, around r: CGRect, s: CGFloat) {
    let len = r.width * 0.22, w = max(1, s * 0.016)
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineWidth(w)
    ctx.setLineCap(.round)
    ctx.setShadow(offset: .zero, blur: s * 0.01, color: rgb(0, 0, 0, 0.5).cgColor)
    for (x, y, dx, dy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0),
                           (r.minX, r.maxY, 1.0, -1.0), (r.maxX, r.maxY, -1.0, -1.0)] {
        ctx.move(to: CGPoint(x: x + dx * len, y: y))
        ctx.addLine(to: CGPoint(x: x, y: y))
        ctx.addLine(to: CGPoint(x: x, y: y + dy * len))
    }
    ctx.strokePath()
}

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ns = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ns
    let ctx = ns.cgContext
    // The macOS icon grid: an 824/1024 tile with a ~185/1024 corner.
    let tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    let shape = NSBezierPath(roundedRect: tile, xRadius: s * 185 / 1024, yRadius: s * 185 / 1024)
    NSGradient(starting: rgb(0.27, 0.28, 0.31), ending: rgb(0.11, 0.115, 0.13))!.draw(in: shape, angle: -90)
    ctx.saveGState()
    shape.addClip()
    let c = CGPoint(x: s / 2, y: s / 2)
    print(ctx, center: CGPoint(x: c.x - s * 0.05, y: c.y + s * 0.06), size: CGSize(width: s * 0.50, height: s * 0.36),
          angle: 9, colors: [rgb(0.35, 0.62, 0.86), rgb(0.12, 0.27, 0.52)], s: s)
    print(ctx, center: CGPoint(x: c.x + s * 0.03, y: c.y - s * 0.05), size: CGSize(width: s * 0.54, height: s * 0.39),
          angle: -4, colors: [rgb(0.98, 0.72, 0.38), rgb(0.86, 0.35, 0.30)], s: s)
    let af = CGRect(x: c.x + s * 0.03 - s * 0.11, y: c.y - s * 0.05 - s * 0.075, width: s * 0.22, height: s * 0.15)
    brackets(ctx, around: af, s: s)
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
