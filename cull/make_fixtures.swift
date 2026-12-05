// Fills a folder with made-up X-T4-style photos to try Fuji Cull on: JPEG+RAF pairs, a lone JPEG, a lone RAF and an
// Affinity file beside a pair. The RAFs are placeholders (a RAF header and filler), never real RAW data.
//   swift make_fixtures.swift FOLDER [COUNT]
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: swift make_fixtures.swift FOLDER [COUNT]"); exit(64) }
let dir = URL(fileURLWithPath: args[1])
let count = args.count > 2 ? Int(args[2]) ?? 24 : 24
let fm = FileManager.default
try fm.createDirectory(at: dir, withIntermediateDirectories: true)
if let existing = try? fm.contentsOfDirectory(atPath: dir.path), !existing.filter({ !$0.hasPrefix(".") }).isEmpty {
    print("\(dir.path) is not empty: choose an empty folder"); exit(1)
}

func jpeg(_ url: URL, frame: Int, portrait: Bool) {
    let (w, h) = portrait ? (1200, 1800) : (1800, 1200)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let hue = CGFloat(frame % 12) / 12
    let a = NSColor(hue: hue, saturation: 0.55, brightness: 0.85, alpha: 1).cgColor
    let b = NSColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.35, alpha: 1).cgColor
    let grad = CGGradient(colorsSpace: cs, colors: [a, b] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: .zero, end: CGPoint(x: w, y: h), options: [])
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
    ctx.fillEllipse(in: CGRect(x: w / 2 - 160, y: h / 2 - 160, width: 320, height: 320))   // a "subject"
    let label = NSAttributedString(string: String(format: "%04d", frame), attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 160, weight: .bold), .foregroundColor: NSColor.black])
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    label.draw(at: CGPoint(x: w / 2 - 190, y: h / 2 - 80))
    NSGraphicsContext.restoreGraphicsState()
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

func raf(_ url: URL) {
    var data = Data("FUJIFILMCCD-RAW 0201FF383501".utf8)
    data.append(Data(repeating: 0xA5, count: 64 * 1024))
    try! data.write(to: url)
}

let start = Date().addingTimeInterval(-3600)
for i in 0..<count {
    let n = 1001 + i
    let stem = String(format: "DSCF%04d", n)
    let t = start.addingTimeInterval(Double(i) * 7)
    var made: [URL] = []
    if i != 5 { let u = dir.appendingPathComponent("\(stem).JPG"); jpeg(u, frame: n, portrait: i % 7 == 3); made.append(u) }
    if i != 9 { let u = dir.appendingPathComponent("\(stem).RAF"); raf(u); made.append(u) }
    if i == 2 { let u = dir.appendingPathComponent("\(stem).afphoto"); try! Data("edit".utf8).write(to: u); made.append(u) }
    for u in made { try fm.setAttributes([.modificationDate: t], ofItemAtPath: u.path) }
}
print("Made \(count) photos in \(dir.path) (DSCF1006 is RAW only, DSCF1010 JPEG only, DSCF1003 has an .afphoto)")
