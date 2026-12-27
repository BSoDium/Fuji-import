// Every state of the widgets, without real photos or data. Two uses (see preview.sh and README.md):
//   Preview render DIR   draws the states as pictures (light, dark) into DIR: what CI attaches to a pull request.
//   Preview write STATE  fills the widgets' preview folder with that state, so the real widgets on the desktop show
//                        it; `Preview off` removes it. The real data (counts.json, thumbs/) is never touched.
import AppKit
import SwiftUI

enum Scenario: String, CaseIterable {
    case normal, few, noThumbs = "no-thumbs", imported, stale, allSorted = "all-sorted",
         allSortedBare = "all-sorted-bare", nothingSorted = "nothing-sorted", noPhotos = "no-photos",
         firstRun = "first-run"

    var title: String {
        switch self {
        case .normal: return "34 left, photos"
        case .few: return "2 left"
        case .noThumbs: return "no thumbnails"
        case .imported: return "+8 files imported"
        case .stale: return "not updated for 3 days"
        case .allSorted: return "all sorted"
        case .allSortedBare: return "all sorted, no thumbnails"
        case .nothingSorted: return "nothing sorted yet"
        case .noPhotos: return "no photos"
        case .firstRun: return "first run"
        }
    }

    /// nil is the first run: the app has not written anything.
    var counts: Counts? {
        let now = Date().timeIntervalSince1970
        func ids(_ n: Int) -> [Counts.Next] { (0..<n).map { Counts.Next(id: "dsf\($0)", file: "p\($0).jpg") } }
        func done(_ n: Int) -> [Counts.Next] {
            (0..<n).map { Counts.Next(id: "dsf\($0 + 40)", file: "r\($0).jpg", kind: ["keep", "edit", "keep", "remove"][$0 % 4]) }
        }
        switch self {
        case .normal: return Counts(sorted: 120, left: 34, toEdit: 12, toRemove: 57, updated: now - 600, next: ids(6), recent: done(4), decided: 120)
        case .few: return Counts(sorted: 152, left: 2, toEdit: 5, toRemove: 9, updated: now - 600, next: ids(2), recent: done(4), decided: 152)
        case .noThumbs: return Counts(sorted: 120, left: 34, toEdit: 12, toRemove: 57, updated: now - 600, next: [], recent: done(4), decided: 120)
        case .imported: return Counts(sorted: 120, left: 34, toEdit: 12, toRemove: 57, updated: now - 7200, next: ids(6),
                                      recent: done(4), decided: 120, imported: 8)
        case .stale: return Counts(sorted: 120, left: 34, toEdit: 12, toRemove: 57, updated: now - 3 * 86400, next: ids(6), recent: done(4), decided: 120)
        case .allSorted: return Counts(sorted: 154, left: 0, toEdit: 3, toRemove: 20, updated: now - 600, next: [],
                                       recent: done(4), decided: 154)
        case .allSortedBare: return Counts(sorted: 154, left: 0, toEdit: 0, toRemove: 0, updated: now - 600, next: [])
        case .nothingSorted: return Counts(sorted: 0, left: 154, toEdit: 0, toRemove: 0, updated: now - 600,
                                           next: ids(6), recent: [], decided: 0)
        case .noPhotos: return Counts(sorted: 0, left: 0, toEdit: 0, toRemove: 0, updated: now - 600, next: [])
        case .firstRun: return nil
        }
    }
}

/// A made-up photo: a sky, a sun and two hills, in a colour of its own.
func fakePhoto(_ i: Int, size: Int = 300) -> NSImage {
    let hue = CGFloat((i * 47) % 100) / 100
    return NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
        let top = NSColor(hue: hue, saturation: 0.45, brightness: 0.85, alpha: 1)
        let bottom = NSColor(hue: hue, saturation: 0.6, brightness: 0.35, alpha: 1)
        NSGradient(starting: top, ending: bottom)?.draw(in: r, angle: -90)
        NSColor(calibratedRed: 1, green: 0.92, blue: 0.7, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: r.width * 0.58, y: r.height * 0.55, width: r.width * 0.22, height: r.width * 0.22)).fill()
        for (x, w, h, k) in [(-0.1, 0.8, 0.5, 0.5), (0.35, 0.8, 0.38, 0.4)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
            NSColor(hue: hue, saturation: 0.5, brightness: k * 0.6, alpha: 1).setFill()
            let p = NSBezierPath()
            p.move(to: NSPoint(x: r.width * x, y: 0)); p.line(to: NSPoint(x: r.width * (x + w / 2), y: r.height * h))
            p.line(to: NSPoint(x: r.width * (x + w), y: 0)); p.close(); p.fill()
        }
        return true
    }
}

// MARK: - Pictures

struct WidgetFrame<Content: View>: View {
    let width: CGFloat, height: CGFloat
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: Content
    var body: some View {
        // No padding: the views keep to the margins themselves, as in the real widget (contentMarginsDisabled). The
        // container shape is what ConcentricRectangle follows; 22 pt is close to the desktop widgets' corner.
        content.frame(width: width, height: height)
            .containerShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(white: scheme == .dark ? 0.17 : 0.96)))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }
}

struct Sheet: View {
    enum Kind { case compact, large, recentLarge }
    let kind: Kind
    let dark: Bool
    var tinted = false

    var body: some View {
        let thumbs: (String) -> NSImage? = { fakePhoto(Int($0.dropFirst().prefix(while: \.isNumber)) ?? 0, size: 600) }
        Group {
            switch kind {
            case .compact:
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 22) {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        ForEach(["Sorting, small", "Sorting, medium", "Next Up, medium", "Recently Sorted, medium"], id: \.self) { Text($0).font(.caption.bold()) }
                    }
                    ForEach(Scenario.allCases, id: \.self) { s in
                        GridRow {
                            Text(s.title).font(.caption).frame(width: 110, alignment: .leading)
                            WidgetFrame(width: 170, height: 170) { SortingView(counts: s.counts) }
                            WidgetFrame(width: 364, height: 170) { SortingView(counts: s.counts, medium: true) }
                            WidgetFrame(width: 364, height: 170) { NextUpView(counts: s.counts, thumbnails: thumbs, linked: false) }
                            WidgetFrame(width: 364, height: 170) { RecentView(counts: s.counts, thumbnails: thumbs, linked: false) }
                        }
                    }
                }
            case .large, .recentLarge:
                Grid(alignment: .topLeading, horizontalSpacing: 24, verticalSpacing: 22) {
                    ForEach(0..<3, id: \.self) { row in
                        GridRow {
                            ForEach(0..<4, id: \.self) { col in
                                if row * 4 + col < Scenario.allCases.count {
                                let s = Scenario.allCases[row * 4 + col]
                                VStack(alignment: .leading, spacing: 6) {
                                    Text((kind == .large ? "Next Up, large: " : "Recently Sorted, large: ") + s.title).font(.caption.bold())
                                    WidgetFrame(width: 364, height: 382) {
                                        if kind == .large { NextUpView(counts: s.counts, large: true, thumbnails: thumbs, linked: false) }
                                        else { RecentView(counts: s.counts, large: true, thumbnails: thumbs, linked: false) }
                                    }
                                }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(28)
        .background(LinearGradient(colors: dark ? [Color(red: 0.12, green: 0.14, blue: 0.26), Color(red: 0.27, green: 0.16, blue: 0.33)]
                                                : [Color(red: 0.6, green: 0.75, blue: 0.92), Color(red: 0.94, green: 0.8, blue: 0.76)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, dark ? .dark : .light)
        .foregroundStyle(.primary)
        // The monochrome desktop style: photos grey, the way .desaturated draws them, and the mark discs knocked out.
        .saturation(tinted ? 0 : 1)
        .environment(\.cullAccentedPreview, tinted ? true : nil)
    }
}

@MainActor func render(_ view: some View, to url: URL) {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { print("not drawn: \(url.lastPathComponent)"); return }
    try? png.write(to: url)
}

// MARK: - Preview data

func writePreview(_ scenario: Scenario) throws {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let dir = home.appendingPathComponent("Library/Application Support/FujiCull/Widget/preview")
    try? FileManager.default.removeItem(at: dir)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("thumbs"), withIntermediateDirectories: true)
    guard let counts = scenario.counts else { return }      // first run: the folder is empty
    try JSONEncoder().encode(counts).write(to: dir.appendingPathComponent("counts.json"))
    for n in (counts.next ?? []) + (counts.recent ?? []) {
        let i = Int(n.file.dropFirst().prefix(while: \.isNumber)) ?? 0
        guard let tiff = fakePhoto(i).tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { continue }
        try jpg.write(to: dir.appendingPathComponent("thumbs/" + n.file))
    }
}

@main
struct Preview {
    @MainActor static func main() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        switch args.first {
        case "render" where args.count == 2:
            let out = URL(fileURLWithPath: args[1])
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            for dark in [false, true] {
                let mode = dark ? "dark" : "light"
                render(Sheet(kind: .compact, dark: dark), to: out.appendingPathComponent("widgets-\(mode).png"))
                render(Sheet(kind: .large, dark: dark), to: out.appendingPathComponent("widgets-large-\(mode).png"))
                render(Sheet(kind: .recentLarge, dark: dark), to: out.appendingPathComponent("widgets-recent-large-\(mode).png"))
            }
            // Desktop widgets turn monochrome (accented) when a window is in front or the style is Monochrome. Not WidgetKit's own pass: the same rules, the photos grey and the rest as it is.
            render(Sheet(kind: .compact, dark: false, tinted: true), to: out.appendingPathComponent("widgets-tinted-approx.png"))
            render(Sheet(kind: .compact, dark: true, tinted: true), to: out.appendingPathComponent("widgets-tinted-approx-dark.png"))
            render(Sheet(kind: .large, dark: true, tinted: true), to: out.appendingPathComponent("widgets-large-tinted-approx-dark.png"))
        case "write" where args.count == 2:
            guard let s = Scenario(rawValue: args[1]) else { print("unknown state \(args[1])"); exit(2) }
            try writePreview(s)
        case "off":
            let home = FileManager.default.homeDirectoryForCurrentUser
            try? FileManager.default.removeItem(at: home.appendingPathComponent("Library/Application Support/FujiCull/Widget/preview"))
        default:
            print("usage: Preview render DIR | write \(Scenario.allCases.map(\.rawValue).joined(separator: "|")) | off")
            exit(2)
        }
    }
}
