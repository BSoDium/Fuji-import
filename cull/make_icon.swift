// Fuji Keep's icon, from the hand-drawn source in icon/fuji-cull-icon.svg (exported from icon/fuji-cull-icon.af
// with Affinity's "SVG (for export)"). Run from this folder:
//   swift make_icon.swift <out.iconset>               draw the flat fallback icon (build.sh does this)
//   swift make_icon.swift --layers AppIcon.icon/Assets    rewrite the Icon Composer layers after editing the drawing
//
// The real icon is the layered AppIcon.icon (Icon Composer format): build.sh compiles it with actool when Xcode 26
// or later is installed, and macOS then draws it with Liquid Glass and its dark and tinted looks (dark colours are
// set in AppIcon.icon/icon.json). The flat copy is for builds with only the Command Line Tools, which have no actool.
//
// The system cuts the tile's rounded shape out of the full-bleed sky; the drawing only has to fill the square. The
// mountain is the exception: as in Apple's own icons (Finder's face), it stops short of the tile's edge with rounded
// corners, so it is trimmed here rather than in the drawing (see `frame`). The mountain's outline, a 15 pt stroke in
// the drawing, is turned into the filled shape of that stroke because icon layers are recoloured by their fill.
import AppKit
import SwiftUI

let source = URL(fileURLWithPath: "icon/fuji-cull-icon.svg")
let document = try! XMLDocument(contentsOf: source, options: [])

func element(_ id: String) -> XMLElement {
    guard let e = try! document.nodes(forXPath: "//*[@id='\(id)']").first as? XMLElement else {
        fatalError("\(source.path): no element with id \(id)")
    }
    return e
}
func attribute(_ e: XMLElement, _ name: String) -> String {
    guard let v = e.attribute(forName: name)?.stringValue else { fatalError("\(source.path): missing \(name)") }
    return v
}
func style(_ e: XMLElement, _ key: String) -> String {
    for entry in attribute(e, "style").split(separator: ";") {
        let pair = entry.split(separator: ":", maxSplits: 1).map(String.init)
        if pair.count == 2 && pair[0] == key { return pair[1] }
    }
    fatalError("\(source.path): no \(key) in style")
}
func numbers(_ s: Substring) -> [CGFloat] {
    s.split(whereSeparator: { ", ()".contains($0) }).map { CGFloat(Double($0)!) }
}
func color(_ css: String) -> CGColor {
    if css == "white" { return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) }
    let c = numbers(css.dropFirst("rgb".count))
    return CGColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1)
}

// The path commands Affinity writes: absolute M, L, C and Z.
func path(_ d: String) -> CGPath {
    let p = CGMutablePath()
    let commands = try! NSRegularExpression(pattern: "([A-Za-z])([^A-Za-z]*)")
    for m in commands.matches(in: d, range: NSRange(d.startIndex..., in: d)) {
        let command = d[Range(m.range(at: 1), in: d)!]
        let n = numbers(d[Range(m.range(at: 2), in: d)!])
        func point(_ i: Int) -> CGPoint { CGPoint(x: n[i], y: n[i + 1]) }
        switch command {
        case "M": p.move(to: point(0))
        case "L": p.addLine(to: point(0))
        case "C": for i in stride(from: 0, to: n.count, by: 6) { p.addCurve(to: point(i + 4), control1: point(i), control2: point(i + 2)) }
        case "Z": p.closeSubpath()
        default: fatalError("\(source.path): path command \(command) is not handled; export with absolute commands")
        }
    }
    return p
}

let sky = element("Background"), sunGroup = element("Sun"), mountain = element("Mountain-fill")
let snow = element("Snow"), outline = element("Mountain-outline")
let sun = sunGroup.elements(forName: "path")[0]

let sunPath: CGPath = {
    let m = numbers(Substring(attribute(sunGroup, "transform").dropFirst("matrix".count)))
    var t = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
    return path(attribute(sun, "d")).copy(using: &t)!
}()

// Where the mountain may go: `margin` in from the canvas (which is the tile), with corners that run with the tile's
// own, and `fillet` rounding where the slopes meet the sides.
let margin: CGFloat = 76, corner: CGFloat = 170, fillet: CGFloat = 36
// The drawing's stroke: round caps and joins (set on the <svg> element).
let stroke = path(attribute(outline, "d"))
    .copy(strokingWithWidth: CGFloat(Double(style(outline, "stroke-width").dropLast(2))!),
          lineCap: .round, lineJoin: .round, miterLimit: 1.5)
    .normalized(using: .winding)
let frame: CGPath = {
    let inset = CGRect(x: 0, y: 0, width: 1024, height: 1024).insetBy(dx: margin, dy: margin)
    let cut = path(attribute(mountain, "d")).union(stroke)
        .intersection(Path(roundedRect: inset, cornerRadius: corner, style: .continuous).cgPath)
    func ring(_ p: CGPath) -> CGPath {
        p.copy(strokingWithWidth: fillet * 2, lineCap: .round, lineJoin: .round, miterLimit: 1.5).normalized(using: .winding)
    }
    let shrunk = cut.subtracting(ring(cut))
    // Round the lower corners only: the summit stays as drawn.
    let summit = cut.intersection(CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 620), transform: nil))
    return shrunk.union(ring(shrunk)).union(summit)
}()
let mountainPath = path(attribute(mountain, "d")).intersection(frame)
let outlinePath = stroke.intersection(frame)
let snowPath = path(attribute(snow, "d"))

func data(_ p: CGPath) -> String {
    var d = ""
    func f(_ pt: CGPoint) -> String { String(format: "%.3f,%.3f", pt.x, pt.y) }
    p.applyWithBlock { e in
        let q = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: d += "M" + f(q[0])
        case .addLineToPoint: d += "L" + f(q[0])
        case .addQuadCurveToPoint: d += "Q" + f(q[0]) + " " + f(q[1])
        case .addCurveToPoint: d += "C" + f(q[0]) + " " + f(q[1]) + " " + f(q[2])
        case .closeSubpath: d += "Z"
        @unknown default: fatalError("unknown path element")
        }
    }
    return d
}

func writeLayers(to folder: URL) {
    func write(_ name: String, _ body: String) {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1024\" height=\"1024\" viewBox=\"0 0 1024 1024\">\n  \(body)\n</svg>\n"
        try! svg.write(to: folder.appendingPathComponent(name + ".svg"), atomically: true, encoding: .utf8)
    }
    func shape(_ id: String, _ e: XMLElement) -> String {
        "<path id=\"\(id)\" fill=\"\(style(e, "fill"))\" fill-rule=\"evenodd\" d=\"\(attribute(e, "d"))\"/>"
    }
    write("sun", "<g id=\"Sun\" transform=\"\(attribute(sunGroup, "transform"))\">\(shape("Disc", sun))</g>")
    write("mountain", "<path id=\"Mountain\" fill=\"\(style(mountain, "fill"))\" d=\"\(data(mountainPath))\"/>")
    write("snow", shape("Snow", snow))
    write("outline", "<path id=\"Outline\" fill=\"\(style(outline, "stroke"))\" d=\"\(data(outlinePath))\"/>")
}

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let tile = CGRect(x: s * 100 / 1024, y: s * 100 / 1024, width: s * 824 / 1024, height: s * 824 / 1024)
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: s * 185 / 1024, cornerHeight: s * 185 / 1024, transform: nil))
    ctx.clip()
    ctx.setFillColor(color(style(sky, "fill")))
    ctx.fill(tile)
    // Artwork coordinates (1024, y down) into the tile (y up).
    ctx.translateBy(x: tile.minX, y: tile.maxY)
    ctx.scaleBy(x: tile.width / 1024, y: -tile.height / 1024)
    for (shape, fill) in [(sunPath, style(sun, "fill")), (mountainPath, style(mountain, "fill")),
                          (snowPath, style(snow, "fill")), (outlinePath, style(outline, "stroke"))] {
        ctx.addPath(shape)
        ctx.setFillColor(color(fill))
        ctx.fillPath()
    }
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "--layers" {
    writeLayers(to: URL(fileURLWithPath: arguments[1]))
} else {
    let out = URL(fileURLWithPath: arguments[0])
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
        try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
}
