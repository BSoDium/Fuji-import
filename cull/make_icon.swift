// Draws Fuji Cull's flat fallback icon into an .iconset folder:  swift make_icon.swift <out.iconset>
//
// The real icon is the layered AppIcon.icon (Icon Composer format): build.sh compiles it with actool when Xcode 26
// or later is installed, and macOS then draws it with Liquid Glass and its dark and tinted looks. This flat copy is
// for builds with only the Command Line Tools, which have no actool. Same artwork: a volcano whose snowcap ends in a
// check mark, "Fuji" and "keep" in one shape. The points are the ones in AppIcon.icon/Assets/*.svg (1024 canvas, y
// down), drawn into the macOS tile (824 grid, radius 185).
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let mountain: [CGPoint] = [
    CGPoint(x: 345.0, y: 451.6), CGPoint(x: 468.0, y: 566.0), CGPoint(x: 665.2, y: 420.4),
    CGPoint(x: 679.0, y: 451.6), CGPoint(x: 692.8, y: 481.2), CGPoint(x: 706.5, y: 509.6),
    CGPoint(x: 720.2, y: 537.2), CGPoint(x: 734.0, y: 563.9), CGPoint(x: 747.8, y: 590.0),
    CGPoint(x: 761.5, y: 615.5), CGPoint(x: 775.2, y: 640.5), CGPoint(x: 789.0, y: 665.0),
    CGPoint(x: 802.8, y: 689.2), CGPoint(x: 816.5, y: 712.9), CGPoint(x: 830.2, y: 736.4),
    CGPoint(x: 844.0, y: 759.5), CGPoint(x: 857.8, y: 782.3), CGPoint(x: 871.5, y: 804.9),
    CGPoint(x: 885.2, y: 827.2), CGPoint(x: 899.0, y: 849.3), CGPoint(x: 912.8, y: 871.1),
    CGPoint(x: 926.5, y: 892.8), CGPoint(x: 940.2, y: 914.3), CGPoint(x: 954.0, y: 935.5),
    CGPoint(x: 967.8, y: 956.6), CGPoint(x: 981.5, y: 977.6), CGPoint(x: 995.2, y: 998.3),
    CGPoint(x: 1009.0, y: 1018.9), CGPoint(x: 1022.8, y: 1039.4), CGPoint(x: 1036.5, y: 1059.7),
    CGPoint(x: 1050.2, y: 1079.9), CGPoint(x: 1064.0, y: 1100.0), CGPoint(x: -40.0, y: 1100.0),
    CGPoint(x: -26.2, y: 1079.9), CGPoint(x: -12.5, y: 1059.7), CGPoint(x: 1.2, y: 1039.4),
    CGPoint(x: 15.0, y: 1018.9), CGPoint(x: 28.8, y: 998.3), CGPoint(x: 42.5, y: 977.6),
    CGPoint(x: 56.2, y: 956.6), CGPoint(x: 70.0, y: 935.5), CGPoint(x: 83.8, y: 914.3),
    CGPoint(x: 97.5, y: 892.8), CGPoint(x: 111.2, y: 871.1), CGPoint(x: 125.0, y: 849.3),
    CGPoint(x: 138.8, y: 827.2), CGPoint(x: 152.5, y: 804.9), CGPoint(x: 166.2, y: 782.3),
    CGPoint(x: 180.0, y: 759.5), CGPoint(x: 193.8, y: 736.4), CGPoint(x: 207.5, y: 712.9),
    CGPoint(x: 221.2, y: 689.2), CGPoint(x: 235.0, y: 665.0), CGPoint(x: 248.8, y: 640.5),
    CGPoint(x: 262.5, y: 615.5), CGPoint(x: 276.2, y: 590.0), CGPoint(x: 290.0, y: 563.9),
    CGPoint(x: 303.8, y: 537.2), CGPoint(x: 317.5, y: 509.6), CGPoint(x: 331.2, y: 481.2),
]
let snowcap: [CGPoint] = [
    CGPoint(x: 624.0, y: 300.0), CGPoint(x: 637.8, y: 350.0), CGPoint(x: 651.5, y: 387.1),
    CGPoint(x: 665.2, y: 420.4), CGPoint(x: 468.0, y: 566.0), CGPoint(x: 345.0, y: 451.6),
    CGPoint(x: 358.8, y: 420.4), CGPoint(x: 372.5, y: 387.1), CGPoint(x: 386.2, y: 350.0),
    CGPoint(x: 400.0, y: 300.0),
]
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: s * 185 / 1024, cornerHeight: s * 185 / 1024, transform: nil))
    ctx.clip()
    // Evening sky, lighter at the top.
    let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                         colors: [rgb(1.00, 0.80, 0.52), rgb(0.98, 0.52, 0.33), rgb(0.86, 0.30, 0.27)] as CFArray,
                         locations: [0, 0.62, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
    // Artwork coordinates (1024, y down) into the tile (y up).
    func toTile(_ p: CGPoint) -> CGPoint {
        CGPoint(x: tile.minX + p.x / 1024 * tile.width, y: tile.maxY - p.y / 1024 * tile.height)
    }
    for (shape, color) in [(mountain, rgb(0.18, 0.20, 0.38)), (snowcap, rgb(1, 1, 1))] {
        ctx.addLines(between: shape.map(toTile))
        ctx.closePath()
        ctx.setFillColor(color)
        ctx.fillPath()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
