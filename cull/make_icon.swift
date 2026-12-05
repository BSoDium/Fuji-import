// Draws Fuji Cull's flat fallback icon into an .iconset folder:  swift make_icon.swift <out.iconset>
//
// The real icon is the layered AppIcon.icon (Icon Composer format): build.sh compiles it with actool when Xcode 26
// or later is installed, and macOS then draws it with Liquid Glass and its dark and tinted looks. This flat copy is
// for builds with only the Command Line Tools, which have no actool. Same artwork: a faceted volcano and a low sun, its
// snowcap ending in a check mark ("Fuji" and "keep" in one shape). The points are the ones in AppIcon.icon/Assets/*.svg (1024 canvas, y
// down), drawn into the macOS tile (824 grid, radius 185).
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

// Generated from AppIcon.icon/Assets/*.svg (1024 canvas, y down): name, colour, outlines.
let artwork: [(String, CGColor, [[CGPoint]])] = [
    ("sun", rgb(1.000, 0.902, 0.722), [
        [CGPoint(x: 840.0, y: 326.9), CGPoint(x: 839.8, y: 323.7), CGPoint(x: 839.7, y: 320.6), CGPoint(x: 839.4, y: 317.5), CGPoint(x: 839.0, y: 314.3), CGPoint(x: 838.6, y: 311.2), CGPoint(x: 838.1, y: 308.1), CGPoint(x: 837.5, y: 305.0), CGPoint(x: 836.9, y: 302.0), CGPoint(x: 836.2, y: 298.9), CGPoint(x: 835.4, y: 295.9), CGPoint(x: 834.5, y: 292.8), CGPoint(x: 833.5, y: 289.8), CGPoint(x: 832.5, y: 286.9), CGPoint(x: 831.4, y: 283.9), CGPoint(x: 830.3, y: 281.0), CGPoint(x: 829.0, y: 278.1), CGPoint(x: 827.7, y: 275.3), CGPoint(x: 826.3, y: 272.4), CGPoint(x: 824.9, y: 269.7), CGPoint(x: 823.4, y: 266.9), CGPoint(x: 821.8, y: 264.2), CGPoint(x: 820.1, y: 261.5), CGPoint(x: 818.4, y: 258.9), CGPoint(x: 816.7, y: 256.3), CGPoint(x: 814.8, y: 253.8), CGPoint(x: 812.9, y: 251.3), CGPoint(x: 810.9, y: 248.8), CGPoint(x: 808.9, y: 246.4), CGPoint(x: 806.8, y: 244.0), CGPoint(x: 804.7, y: 241.7), CGPoint(x: 802.5, y: 239.5), CGPoint(x: 800.3, y: 237.3), CGPoint(x: 798.0, y: 235.2), CGPoint(x: 795.6, y: 233.1), CGPoint(x: 793.2, y: 231.1), CGPoint(x: 790.7, y: 229.1), CGPoint(x: 788.2, y: 227.2), CGPoint(x: 785.7, y: 225.3), CGPoint(x: 783.1, y: 223.6), CGPoint(x: 780.5, y: 221.9), CGPoint(x: 777.8, y: 220.2), CGPoint(x: 775.1, y: 218.6), CGPoint(x: 772.3, y: 217.1), CGPoint(x: 769.6, y: 215.7), CGPoint(x: 766.7, y: 214.3), CGPoint(x: 763.9, y: 213.0), CGPoint(x: 761.0, y: 211.7), CGPoint(x: 758.1, y: 210.6), CGPoint(x: 755.1, y: 209.5), CGPoint(x: 752.2, y: 208.5), CGPoint(x: 749.2, y: 207.5), CGPoint(x: 746.1, y: 206.6), CGPoint(x: 743.1, y: 205.8), CGPoint(x: 740.0, y: 205.1), CGPoint(x: 737.0, y: 204.5), CGPoint(x: 733.9, y: 203.9), CGPoint(x: 730.8, y: 203.4), CGPoint(x: 727.7, y: 203.0), CGPoint(x: 724.5, y: 202.6), CGPoint(x: 721.4, y: 202.3), CGPoint(x: 718.3, y: 202.2), CGPoint(x: 715.1, y: 202.0), CGPoint(x: 712.0, y: 202.0), CGPoint(x: 708.9, y: 202.0), CGPoint(x: 705.7, y: 202.2), CGPoint(x: 702.6, y: 202.3), CGPoint(x: 699.5, y: 202.6), CGPoint(x: 696.3, y: 203.0), CGPoint(x: 693.2, y: 203.4), CGPoint(x: 690.1, y: 203.9), CGPoint(x: 687.0, y: 204.5), CGPoint(x: 684.0, y: 205.1), CGPoint(x: 680.9, y: 205.8), CGPoint(x: 677.9, y: 206.6), CGPoint(x: 674.8, y: 207.5), CGPoint(x: 671.8, y: 208.5), CGPoint(x: 668.9, y: 209.5), CGPoint(x: 665.9, y: 210.6), CGPoint(x: 663.0, y: 211.7), CGPoint(x: 660.1, y: 213.0), CGPoint(x: 657.3, y: 214.3), CGPoint(x: 654.4, y: 215.7), CGPoint(x: 651.7, y: 217.1), CGPoint(x: 648.9, y: 218.6), CGPoint(x: 646.2, y: 220.2), CGPoint(x: 643.5, y: 221.9), CGPoint(x: 640.9, y: 223.6), CGPoint(x: 638.3, y: 225.3), CGPoint(x: 635.8, y: 227.2), CGPoint(x: 633.3, y: 229.1), CGPoint(x: 630.8, y: 231.1), CGPoint(x: 628.4, y: 233.1), CGPoint(x: 626.0, y: 235.2), CGPoint(x: 623.7, y: 237.3), CGPoint(x: 621.5, y: 239.5), CGPoint(x: 619.3, y: 241.7), CGPoint(x: 617.2, y: 244.0), CGPoint(x: 615.1, y: 246.4), CGPoint(x: 613.1, y: 248.8), CGPoint(x: 611.1, y: 251.3), CGPoint(x: 609.2, y: 253.8), CGPoint(x: 607.3, y: 256.3), CGPoint(x: 605.6, y: 258.9), CGPoint(x: 603.9, y: 261.5), CGPoint(x: 602.2, y: 264.2), CGPoint(x: 600.6, y: 266.9), CGPoint(x: 599.1, y: 269.7), CGPoint(x: 597.7, y: 272.4), CGPoint(x: 596.3, y: 275.3), CGPoint(x: 595.0, y: 278.1), CGPoint(x: 593.7, y: 281.0), CGPoint(x: 592.6, y: 283.9), CGPoint(x: 591.5, y: 286.9), CGPoint(x: 590.5, y: 289.8), CGPoint(x: 589.5, y: 292.8), CGPoint(x: 589.2, y: 294.0), CGPoint(x: 596.0, y: 291.0), CGPoint(x: 624.0, y: 300.0), CGPoint(x: 635.0, y: 341.8), CGPoint(x: 646.0, y: 372.8), CGPoint(x: 657.0, y: 400.7), CGPoint(x: 668.0, y: 426.8), CGPoint(x: 679.0, y: 451.6), CGPoint(x: 680.1, y: 454.0), CGPoint(x: 680.9, y: 454.2), CGPoint(x: 684.0, y: 454.9), CGPoint(x: 687.0, y: 455.5), CGPoint(x: 690.1, y: 456.1), CGPoint(x: 693.2, y: 456.6), CGPoint(x: 696.3, y: 457.0), CGPoint(x: 699.5, y: 457.4), CGPoint(x: 702.6, y: 457.7), CGPoint(x: 705.7, y: 457.8), CGPoint(x: 708.9, y: 458.0), CGPoint(x: 712.0, y: 458.0), CGPoint(x: 715.1, y: 458.0), CGPoint(x: 718.3, y: 457.8), CGPoint(x: 721.4, y: 457.7), CGPoint(x: 724.5, y: 457.4), CGPoint(x: 727.7, y: 457.0), CGPoint(x: 730.8, y: 456.6), CGPoint(x: 733.9, y: 456.1), CGPoint(x: 737.0, y: 455.5), CGPoint(x: 740.0, y: 454.9), CGPoint(x: 743.1, y: 454.2), CGPoint(x: 746.1, y: 453.4), CGPoint(x: 749.2, y: 452.5), CGPoint(x: 752.2, y: 451.5), CGPoint(x: 755.1, y: 450.5), CGPoint(x: 758.1, y: 449.4), CGPoint(x: 761.0, y: 448.3), CGPoint(x: 763.9, y: 447.0), CGPoint(x: 766.7, y: 445.7), CGPoint(x: 769.6, y: 444.3), CGPoint(x: 772.3, y: 442.9), CGPoint(x: 775.1, y: 441.4), CGPoint(x: 777.8, y: 439.8), CGPoint(x: 780.5, y: 438.1), CGPoint(x: 783.1, y: 436.4), CGPoint(x: 785.7, y: 434.7), CGPoint(x: 788.2, y: 432.8), CGPoint(x: 790.7, y: 430.9), CGPoint(x: 793.2, y: 428.9), CGPoint(x: 795.6, y: 426.9), CGPoint(x: 798.0, y: 424.8), CGPoint(x: 800.3, y: 422.7), CGPoint(x: 802.5, y: 420.5), CGPoint(x: 804.7, y: 418.3), CGPoint(x: 806.8, y: 416.0), CGPoint(x: 808.9, y: 413.6), CGPoint(x: 810.9, y: 411.2), CGPoint(x: 812.9, y: 408.7), CGPoint(x: 814.8, y: 406.2), CGPoint(x: 816.7, y: 403.7), CGPoint(x: 818.4, y: 401.1), CGPoint(x: 820.1, y: 398.5), CGPoint(x: 821.8, y: 395.8), CGPoint(x: 823.4, y: 393.1), CGPoint(x: 824.9, y: 390.3), CGPoint(x: 826.3, y: 387.6), CGPoint(x: 827.7, y: 384.7), CGPoint(x: 829.0, y: 381.9), CGPoint(x: 830.3, y: 379.0), CGPoint(x: 831.4, y: 376.1), CGPoint(x: 832.5, y: 373.1), CGPoint(x: 833.5, y: 370.2), CGPoint(x: 834.5, y: 367.2), CGPoint(x: 835.4, y: 364.1), CGPoint(x: 836.2, y: 361.1), CGPoint(x: 836.9, y: 358.0), CGPoint(x: 837.5, y: 355.0), CGPoint(x: 838.1, y: 351.9), CGPoint(x: 838.6, y: 348.8), CGPoint(x: 839.0, y: 345.7), CGPoint(x: 839.4, y: 342.5), CGPoint(x: 839.7, y: 339.4), CGPoint(x: 839.8, y: 336.3), CGPoint(x: 840.0, y: 333.1), CGPoint(x: 840.0, y: 330.0)],
    ]),
    ("mountain-lit", rgb(0.235, 0.271, 0.565), [
        [CGPoint(x: 323.0, y: 498.4), CGPoint(x: 312.0, y: 520.8), CGPoint(x: 301.0, y: 542.6), CGPoint(x: 290.0, y: 563.9), CGPoint(x: 279.0, y: 584.8), CGPoint(x: 268.0, y: 605.3), CGPoint(x: 257.0, y: 625.5), CGPoint(x: 246.0, y: 645.4), CGPoint(x: 235.0, y: 665.0), CGPoint(x: 224.0, y: 684.4), CGPoint(x: 213.0, y: 703.5), CGPoint(x: 202.0, y: 722.3), CGPoint(x: 191.0, y: 741.0), CGPoint(x: 180.0, y: 759.5), CGPoint(x: 169.0, y: 777.8), CGPoint(x: 158.0, y: 795.9), CGPoint(x: 147.0, y: 813.8), CGPoint(x: 136.0, y: 831.6), CGPoint(x: 125.0, y: 849.3), CGPoint(x: 114.0, y: 866.8), CGPoint(x: 103.0, y: 884.2), CGPoint(x: 92.0, y: 901.4), CGPoint(x: 81.0, y: 918.5), CGPoint(x: 70.0, y: 935.5), CGPoint(x: 59.0, y: 952.4), CGPoint(x: 48.0, y: 969.2), CGPoint(x: 37.0, y: 985.9), CGPoint(x: 26.0, y: 1002.5), CGPoint(x: 15.0, y: 1018.9), CGPoint(x: 4.0, y: 1035.3), CGPoint(x: -7.0, y: 1051.6), CGPoint(x: -18.0, y: 1067.8), CGPoint(x: -29.0, y: 1084.0), CGPoint(x: -40.0, y: 1100.0), CGPoint(x: 579.2, y: 1100.0), CGPoint(x: 474.6, y: 597.9), CGPoint(x: 470.0, y: 600.0), CGPoint(x: 437.5, y: 578.5), CGPoint(x: 405.1, y: 531.0), CGPoint(x: 372.6, y: 509.5), CGPoint(x: 340.2, y: 462.0), CGPoint(x: 334.0, y: 475.4)],
    ]),
    ("mountain-shade", rgb(0.153, 0.173, 0.345), [
        [CGPoint(x: 1064.0, y: 1100.0), CGPoint(x: 1053.0, y: 1084.0), CGPoint(x: 1042.0, y: 1067.8), CGPoint(x: 1031.0, y: 1051.6), CGPoint(x: 1020.0, y: 1035.3), CGPoint(x: 1009.0, y: 1018.9), CGPoint(x: 998.0, y: 1002.5), CGPoint(x: 987.0, y: 985.9), CGPoint(x: 976.0, y: 969.2), CGPoint(x: 965.0, y: 952.4), CGPoint(x: 954.0, y: 935.5), CGPoint(x: 943.0, y: 918.5), CGPoint(x: 932.0, y: 901.4), CGPoint(x: 921.0, y: 884.2), CGPoint(x: 910.0, y: 866.8), CGPoint(x: 899.0, y: 849.3), CGPoint(x: 888.0, y: 831.6), CGPoint(x: 877.0, y: 813.8), CGPoint(x: 866.0, y: 795.9), CGPoint(x: 855.0, y: 777.8), CGPoint(x: 844.0, y: 759.5), CGPoint(x: 833.0, y: 741.0), CGPoint(x: 822.0, y: 722.3), CGPoint(x: 811.0, y: 703.5), CGPoint(x: 800.0, y: 684.4), CGPoint(x: 789.0, y: 665.0), CGPoint(x: 778.0, y: 645.4), CGPoint(x: 767.0, y: 625.5), CGPoint(x: 756.0, y: 605.3), CGPoint(x: 745.0, y: 584.8), CGPoint(x: 734.0, y: 563.9), CGPoint(x: 723.0, y: 542.6), CGPoint(x: 712.0, y: 520.8), CGPoint(x: 701.0, y: 498.4), CGPoint(x: 690.0, y: 475.4), CGPoint(x: 679.0, y: 451.6), CGPoint(x: 668.0, y: 426.8), CGPoint(x: 660.9, y: 410.0), CGPoint(x: 637.0, y: 446.8), CGPoint(x: 613.2, y: 457.5), CGPoint(x: 589.3, y: 494.2), CGPoint(x: 565.5, y: 505.0), CGPoint(x: 541.6, y: 541.8), CGPoint(x: 517.7, y: 552.5), CGPoint(x: 493.9, y: 589.2), CGPoint(x: 474.6, y: 597.9), CGPoint(x: 579.2, y: 1100.0)],
    ]),
    ("snow", rgb(1.000, 1.000, 1.000), [
        [CGPoint(x: 596.0, y: 291.0), CGPoint(x: 566.0, y: 304.0), CGPoint(x: 538.0, y: 293.0), CGPoint(x: 510.0, y: 305.0), CGPoint(x: 482.0, y: 292.0), CGPoint(x: 452.0, y: 303.0), CGPoint(x: 424.0, y: 294.0), CGPoint(x: 400.0, y: 300.0), CGPoint(x: 389.0, y: 341.8), CGPoint(x: 378.0, y: 372.8), CGPoint(x: 367.0, y: 400.7), CGPoint(x: 356.0, y: 426.8), CGPoint(x: 345.0, y: 451.6), CGPoint(x: 340.2, y: 462.0), CGPoint(x: 372.6, y: 509.5), CGPoint(x: 405.1, y: 531.0), CGPoint(x: 437.5, y: 578.5), CGPoint(x: 470.0, y: 600.0), CGPoint(x: 493.9, y: 589.2), CGPoint(x: 517.7, y: 552.5), CGPoint(x: 541.6, y: 541.8), CGPoint(x: 565.5, y: 505.0), CGPoint(x: 589.3, y: 494.2), CGPoint(x: 613.2, y: 457.5), CGPoint(x: 637.0, y: 446.8), CGPoint(x: 660.9, y: 410.0), CGPoint(x: 657.0, y: 400.7), CGPoint(x: 646.0, y: 372.8), CGPoint(x: 635.0, y: 341.8), CGPoint(x: 624.0, y: 300.0)],
    ]),
]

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
    for (_, color, outlines) in artwork {
        for shape in outlines {
            ctx.addLines(between: shape.map(toTile))
            ctx.closePath()
        }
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
