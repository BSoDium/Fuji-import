// Every state of the live activity, drawn as pictures without ActivityKit (made-up cards), for pull requests:
//   swiftc -parse-as-library app/StageViews.swift app/widget/ActivityViews.swift app/widget/Preview.swift -o preview
//   preview DIR
// The menu bar pill and the expanded panel around the views are stand-ins drawn here: their real size and material
// come from macOS. The pill follows the HIG's concentric rule: the ring sits inset by the same margin on top, bottom
// and leading edge, so its circle shares a centre with the pill's rounded end.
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
    ("old-build", ActivityLook(phase: "uploading", headline: "Don't format your 32 GB card yet", done: 121, total: 311)),
]

/// The pill. h: its height; m: the margin round the ring, the same on top, bottom and leading edge.
private struct Pill: View {
    let look: ActivityLook
    var h: CGFloat = 24
    var m: CGFloat = 3
    var centred = false
    var body: some View {
        HStack(spacing: 6) {
            // The slot macOS gives the leading view, measured on a real menu bar: as wide as the pill is tall.
            Group {
                if centred {
                    StageRing(look: look.ring, fraction: look.fraction)      // before: centred in the slot
                } else {
                    ActivityCompactLeading(look: look)
                }
            }
            .frame(width: h, height: h - 2 * m)
            ActivityCompactTrailing(look: look)
        }
        .padding(.leading, m)
        .padding(.trailing, h / 2 - 2)
        .frame(height: h)
        .background(Capsule().fill(Color.primary.opacity(0.08)))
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
                            ActivityMinimal(look: look).frame(width: 18, height: 18)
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

/// The pill alone at 6x, with the pill's end circle drawn over it: the ring must sit centred in it.
private struct PillZoom: View {
    let look: ActivityLook
    var centred = false
    var body: some View {
        ZStack(alignment: .leading) {
            Pill(look: look, centred: centred)
            Circle().stroke(Color.red.opacity(0.7), lineWidth: 0.25).frame(width: 24, height: 24)
        }
        .padding(4)
        .background(Color(nsColor: .windowBackgroundColor))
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
            save(PillZoom(look: states[1].1), "activity-pill-zoom-\(a).png", dark: dark, scale: 8, in: out)
            save(PillZoom(look: states[1].1, centred: true), "activity-pill-zoom-before-\(a).png", dark: dark, scale: 8, in: out)
            // Each state on its own, for comments on one picture.
            for (name, look) in states {
                save(MenuBarPill(look: look), "activity-\(name)-menubar-\(a).png", dark: dark, scale: 3, in: out)
                save(Expanded(look: look).padding(16).background(Color(nsColor: .underPageBackgroundColor)),
                     "activity-\(name)-expanded-\(a).png", dark: dark, scale: 2, in: out)
            }
        }
    }
}
