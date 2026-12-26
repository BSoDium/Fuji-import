// Every state of the live activity, drawn as pictures without ActivityKit (made-up cards), for pull requests:
//   swiftc -parse-as-library app/StageViews.swift app/widget/ActivityViews.swift app/widget/Preview.swift -o preview
//   preview DIR
// The menu bar pill and the expanded panel around the views are stand-ins drawn here. The pill is laid out as macOS was
// measured to do it (PillGeometry); the panel's size and both materials are only close.
import AppKit
import SwiftUI

private let states: [(String, ActivityLook)] = [
    ("copying", ActivityLook(phase: "copying", headline: "Importing from your 64 GB card", done: 12, total: 48,
                             copied: 12, copyTotal: 48, uploaded: 0, uploadTotal: 48, drive: "Nextcloud")),
    ("uploading", ActivityLook(phase: "uploading", headline: "Don't format your 256 GB card yet", done: 4, total: 28,
                               copied: 28, copyTotal: 28, uploaded: 4, uploadTotal: 28, drive: "Nextcloud")),
    ("safe", ActivityLook(phase: "safe", headline: "Your 32 GB card is safe to format", done: 311, total: 311,
                          copied: 311, copyTotal: 311, uploaded: 311, uploadTotal: 311, drive: "Nextcloud",
                          note: "Ejected, you can take it out.")),
    ("uploaded", ActivityLook(phase: "uploaded", headline: "Your 32 GB card is fully uploaded", done: 311, total: 311,
                              copied: 311, copyTotal: 311, uploaded: 311, uploadTotal: 311, drive: "Nextcloud",
                              note: "Format it only if you haven't shot on it since. Not sure? Insert the card to check.")),
    ("problem", ActivityLook(phase: "problem", headline: "Check before formatting your 32 GB card", done: 0, total: 0,
                             drive: "Nextcloud", note: "2 files were moved, deleted or changed before the upload was confirmed. "
                                 + "Make sure your photos are on Nextcloud.")),
    ("two-cards", ActivityLook(phase: "copying", headline: "Copying and uploading", done: 437, total: 718, drive: "Nextcloud", cards: 2,
                               lanes: ActivityLanes(copy: .init(done: 27, total: 36, cards: 1, name: "64 GB card"),
                                                    upload: .init(done: 14, total: 30, cards: 1, name: "32 GB card")))),
    ("three-cards", ActivityLook(phase: "copying", headline: "Copying and uploading", done: 437, total: 1142, drive: "Nextcloud", cards: 3,
                                 lanes: ActivityLanes(copy: .init(done: 27, total: 36, cards: 1, name: "64 GB card"),
                                                      upload: .init(done: 14, total: 30, cards: 1, name: "32 GB card"),
                                                      queued: 1, queuedFiles: 20, queuedName: "128 GB card"))),
    ("copy-and-queue", ActivityLook(phase: "copying", headline: "Copying your 64 GB card", done: 27, total: 96, drive: "Nextcloud", cards: 2,
                                    lanes: ActivityLanes(copy: .init(done: 27, total: 36, cards: 1, name: "64 GB card"),
                                                         queued: 1, queuedFiles: 20, queuedName: "128 GB card"))),
    ("two-copying", ActivityLook(phase: "copying", headline: "Copying 2 cards", done: 40, total: 120, drive: "Nextcloud", cards: 2,
                                 lanes: ActivityLanes(copy: .init(done: 40, total: 120, cards: 2, name: "2 cards")))),
    ("cards-safe", ActivityLook(phase: "safe", headline: "Your 2 cards are safe to format", done: 0, total: 0, drive: "Nextcloud", note: "")),
    ("old-build", ActivityLook(phase: "uploading", headline: "Don't format your 32 GB card yet", done: 121, total: 311)),
]

/// The pill, laid out as macOS does it: 30 pt tall, 3.75 pt kept at each end and between the two parts, all drawn at
/// 80 %. Always dark, whatever the menu bar is.
private struct Pill: View {
    let look: ActivityLook
    var style: PillStyle = .current
    var body: some View {
        HStack(spacing: 3.75) {
            ActivityCompactLeading(look: look, style: style)
                .fixedSize()
                .padding(.leading, PillGeometry.leading + 0.29)
            ActivityCompactTrailing(look: look, style: style)
                .fixedSize()
                .padding(.trailing, 3.75)
        }
        .padding(.horizontal, 3.75)
        .frame(height: 30)
        .background(Capsule().fill(Color(white: 0.055)))
        .modifier(Drawn(scale: 0.8))
        .environment(\.colorScheme, .dark)
    }
}

/// Drawn smaller, taking that much less room.
private struct Drawn: ViewModifier {
    let scale: CGFloat
    func body(content: Content) -> some View { Scaled(scale: scale) { content.fixedSize().scaleEffect(scale, anchor: .topLeading) } }
    private struct Scaled: Layout {
        let scale: CGFloat
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let s = subviews[0].sizeThatFits(.unspecified)
            return CGSize(width: s.width * scale, height: s.height * scale)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: .unspecified)
        }
    }
}

/// The pill in a strip of menu bar.
private struct MenuBarPill: View {
    let look: ActivityLook
    var body: some View {
        Pill(look: look)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
    }
}

private struct Expanded: View {
    let look: ActivityLook
    var body: some View {
        ActivityDetail(look: look)
            .padding(14)
            .frame(width: 371)
            .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct Sheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(states, id: \.0) { name, look in
                HStack(alignment: .top, spacing: 24) {
                    Text(name).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary).frame(width: 70, alignment: .leading)
                    VStack(alignment: .leading, spacing: 10) {
                        MenuBarPill(look: look)
                        HStack(spacing: 10) {
                            ActivityMinimal(look: look).modifier(Drawn(scale: 0.8)).frame(width: 24, height: 24)
                                .background(Circle().fill(Color(white: 0.135))).environment(\.colorScheme, .dark)
                            Text("minimal").font(.system(size: 10)).foregroundColor(.secondary)
                        }
                    }
                    .frame(width: 200, alignment: .leading)
                    Expanded(look: look)
                }
            }
        }
        .padding(24)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

/// The pill alone, enlarged, with the circle of its rounded end drawn over it: the ring must share its centre.
private struct PillZoom: View {
    let look: ActivityLook
    var style: PillStyle = .current
    var guide = true
    var body: some View {
        Pill(look: look, style: style)
            .overlay(alignment: .leading) {
                if guide {
                    ZStack {
                        Circle().strokeBorder(Color.red.opacity(0.9), lineWidth: 0.25)
                        Path { p in p.move(to: CGPoint(x: 12, y: 0)); p.addLine(to: CGPoint(x: 12, y: 24)); p.move(to: CGPoint(x: 0, y: 12)); p.addLine(to: CGPoint(x: 24, y: 12)) }
                            .stroke(Color.red.opacity(0.6), lineWidth: 0.15)
                    }
                    .frame(width: 24, height: 24)
                }
            }
            .padding(4)
            .background(Color(white: 0.45))
    }
}

@MainActor private func save<V: View>(_ v: V, _ name: String, dark: Bool, scale: CGFloat, in out: URL) {
    let r = ImageRenderer(content: v.environment(\.colorScheme, dark ? .dark : .light))
    r.scale = scale
    guard let cg = r.cgImage else { print("could not draw \(name)"); return }
    let rep = NSBitmapImageRep(cgImage: cg)
    try? rep.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent(name))
    print(name)
}

@main
struct Preview {
    @MainActor static func main() {
        let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let app = NSApplication.shared
        for dark in [false, true] {
            // System colors (window background) follow the app's appearance; SwiftUI's follow the color scheme.
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            NSAppearance.current = app.appearance
            let a = dark ? "dark" : "light"
            save(Sheet(), "activity-\(a).png", dark: dark, scale: 2, in: out)
            for (name, look) in states where !dark && name != "old-build" {      // the pill looks the same in both
                save(PillZoom(look: look), "activity-pill-zoom-\(name).png", dark: dark, scale: 8, in: out)
                save(PillZoom(look: look, guide: false), "activity-pill-\(name).png", dark: dark, scale: 8, in: out)
            }
            // The three ways the pill can say that two stages are going on, for each several-card state.
            for style in PillStyle.allCases where !dark {
                for (name, look) in states where look.lanes != nil {
                    save(PillZoom(look: look, style: style, guide: false), "activity-style-\(style.rawValue)-\(name).png", dark: dark, scale: 8, in: out)
                }
            }
            // Which symbol says "copying" best: each candidate in the pill and in the expanded view.
            if !dark {
                let candidates: [(String, String, String)] = [
                    ("down", "arrow.down", "arrow.up"), ("down-to-line", "arrow.down.to.line", "arrow.up.to.line"),
                    ("square-on-square", "square.on.square", "arrow.up"), ("doc-on-doc", "doc.on.doc", "arrow.up"),
                    ("laptop", "laptopcomputer", "arrow.up")]
                for (name, copy, upload) in candidates {
                    Glyphs.copy = copy
                    Glyphs.upload = upload
                    for state in ["two-cards", "three-cards"] {
                        guard let look = states.first(where: { $0.0 == state })?.1 else { continue }
                        save(PillZoom(look: look, style: .arrows, guide: false), "activity-glyph-\(name)-pill-arrows-\(state).png", dark: dark, scale: 8, in: out)
                        save(PillZoom(look: look, style: .rings, guide: false), "activity-glyph-\(name)-pill-rings-\(state).png", dark: dark, scale: 8, in: out)
                    }
                    if let look = states.first(where: { $0.0 == "three-cards" })?.1 {
                        save(Expanded(look: look).padding(16).background(Color(nsColor: .underPageBackgroundColor)),
                             "activity-glyph-\(name)-expanded.png", dark: dark, scale: 2, in: out)
                    }
                }
                Glyphs.copy = "arrow.down"
                Glyphs.upload = "arrow.up"
            }
            // Each state on its own, for comments on one picture.
            for (name, look) in states {
                save(MenuBarPill(look: look), "activity-\(name)-menubar-\(a).png", dark: dark, scale: 3, in: out)
                // The two parts alone, with nothing behind them, for composing a picture (docs/images/make.py).
                save(Pill(look: look), "activity-\(name)-pill-bare.png", dark: dark, scale: 4, in: out)
                save(Expanded(look: look), "activity-\(name)-panel-bare-\(a).png", dark: dark, scale: 3, in: out)
                save(Expanded(look: look).padding(16).background(Color(nsColor: .underPageBackgroundColor)),
                     "activity-\(name)-expanded-\(a).png", dark: dark, scale: 2, in: out)
            }
        }
    }
}
