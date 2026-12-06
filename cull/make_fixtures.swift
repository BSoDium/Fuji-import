// Fills a folder with made-up X-T4-style photos to try Fuji Cull on: JPEG+RAF pairs, a lone JPEG, a lone RAF and an
// Affinity file beside a pair, and two bursts (frames 1013-1018 with one 3 s pause, 1021-1023) whose frames are
// blurred by different amounts, so the sharpest one can be found, spread over three days. The RAFs are placeholders (a RAF header and filler), never real RAW data.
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

func jpeg(_ url: URL, frame: Int, portrait: Bool, hueFrame: Int? = nil, blur: Int = 1) {
    let (w, h) = portrait ? (1200, 1800) : (1800, 1200)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let hue = CGFloat((hueFrame ?? frame) % 12) / 12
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
    var image = ctx.makeImage()!
    if blur > 1 {   // out of focus: down to 1/blur and back up, smoothly
        let small = CGContext(data: nil, width: w / blur, height: h / blur, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        small.interpolationQuality = .high
        small.draw(image, in: CGRect(x: 0, y: 0, width: w / blur, height: h / blur))
        ctx.interpolationQuality = .high
        ctx.draw(small.makeImage()!, in: CGRect(x: 0, y: 0, width: w, height: h))
        image = ctx.makeImage()!
    }
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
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
    // Bursts: 1013-1018 a frame a second with a 3 s pause after 1015 (one burst at the default 4 s), and 1021-1023.
    let burstOffsets: [Int: Double] = [12: 0, 13: 1, 14: 2, 15: 5, 16: 6, 17: 7, 20: 0, 21: 1, 22: 2]
    let burstStart: [Int: Int] = [12: 12, 13: 12, 14: 12, 15: 12, 16: 12, 17: 12, 20: 20, 21: 20, 22: 20]
    let blurs: [Int: Int] = [12: 6, 13: 3, 14: 1, 15: 4, 16: 8, 17: 3, 20: 2, 21: 5, 22: 1]
    // Three days, as a few days' shooting on one card: 1001-1006 two days ago, 1007-1011 yesterday, the rest today.
    let daysAgo = i < 6 ? 2.0 : i < 11 ? 1.0 : 0.0
    let t = start.addingTimeInterval((burstStart[i].map { Double($0) * 7 + burstOffsets[i]! } ?? Double(i) * 7) - daysAgo * 86_400)
    var made: [URL] = []
    if i != 5 {
        let u = dir.appendingPathComponent("\(stem).JPG")
        jpeg(u, frame: n, portrait: i % 7 == 3 && burstStart[i] == nil, hueFrame: burstStart[i].map { 1001 + $0 },
             blur: blurs[i] ?? 1)
        made.append(u)
    }
    if i != 9 { let u = dir.appendingPathComponent("\(stem).RAF"); raf(u); made.append(u) }
    if i == 2 { let u = dir.appendingPathComponent("\(stem).afphoto"); try! Data("edit".utf8).write(to: u); made.append(u) }
    for u in made { try fm.setAttributes([.modificationDate: t], ofItemAtPath: u.path) }
}
print("Made \(count) photos in \(dir.path) (DSCF1006 is RAW only, DSCF1010 JPEG only, DSCF1003 has an .afphoto)")
