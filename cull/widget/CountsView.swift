// What the widgets show. Apart from the widgets themselves so they can be drawn on their own.
import AppKit
import SwiftUI
import WidgetKit

/// What the app wrote (WidgetCounts.swift). Everything after `left` is missing in files from older versions.
struct Counts: Codable {
    /// One photo of a gallery. `kind` (recent photos only): keep, edit or remove.
    struct Next: Codable, Hashable {
        let id: String
        let file: String
        var kind: String? = nil
    }
    var sorted: Int
    var left: Int
    var toEdit: Int? = nil
    var toRemove: Int? = nil
    var updated: Double? = nil
    var next: [Next]? = nil
    /// Photos decided on, newest first, and how many there are.
    var recent: [Next]? = nil
    var decided: Int? = nil
    /// Files Fuji Import copied after `updated`, as it wrote them: not counted by the app yet.
    var imported: Int? = nil

    var total: Int { sorted + left }
    var fraction: Double { total > 0 ? Double(sorted) / Double(total) : 0 }
    var updatedDate: Date? { updated.map { Date(timeIntervalSince1970: $0) } }
    /// Not refreshed for a day: the app has not run, so the numbers may be behind.
    func isStale(at now: Date) -> Bool { updatedDate.map { now.timeIntervalSince($0) > 24 * 3600 } ?? false }
}

enum Links {
    static let open = URL(string: "fujicull://open")!
    static func photo(_ id: String) -> URL {
        URL(string: "fujicull://photo/" + (id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)) ?? open
    }
}

// MARK: - Geometry
//
// One set of measures for every widget. Text sits on the system's content margin; photos and the grouped card sit on a
// tighter one (Apple's guidance: about 11 pt for groups of shapes) so they read as one block. Their corners are
// concentric with the widget's: ConcentricRectangle takes the widget's own radius, so nothing here hard-codes it.

private struct AccentedKey: EnvironmentKey { static let defaultValue: Bool? = nil }

extension EnvironmentValues {
    /// Draws the monochrome (accented) look in the pictures, where WidgetKit's own `widgetRenderingMode` can't be set.
    var cullAccentedPreview: Bool? {
        get { self[AccentedKey.self] }
        set { self[AccentedKey.self] = newValue }
    }
}

private struct MarginKey: EnvironmentKey { static let defaultValue: CGFloat = 16 }

extension EnvironmentValues {
    /// The widget's standard content margin (WidgetKit's `widgetContentMargins`; 16 in the preview pictures).
    var cullMargin: CGFloat {
        get { self[MarginKey.self] }
        set { self[MarginKey.self] = newValue }
    }
}

enum Metrics {
    /// The margin around photos and the card, from the standard one: 16 → 12.
    static func tight(_ margin: CGFloat) -> CGFloat { (margin * 0.75).rounded() }
    /// Between two photos.
    static let gap: CGFloat = 6
    /// Corners away from the widget's own corners (where the concentric radius would be zero), and the radius before
    /// macOS 26: what a 22 pt widget corner less a 12 pt margin gives.
    static let innerRadius: CGFloat = 10
}

extension View {
    /// Clips to a rectangle whose corners follow the widget's corners at this distance.
    @ViewBuilder func concentricClip() -> some View {
        if #available(macOS 26.0, *) {
            clipShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(Metrics.innerRadius)), isUniform: true))
        } else {
            clipShape(RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous))
        }
    }

    /// A grouped background (like a list's inset group) whose corners follow the widget's corners.
    @ViewBuilder func concentricCard() -> some View {
        if #available(macOS 26.0, *) {
            background(ConcentricRectangle(corners: .concentric(minimum: .fixed(Metrics.innerRadius)), isUniform: true)
                .fill(.fill.quaternary))
        } else {
            background(RoundedRectangle(cornerRadius: Metrics.innerRadius, style: .continuous).fill(.fill.quaternary))
        }
    }
}

// MARK: - Pieces

/// A ring that fills as photos are sorted. `widgetAccentable` lets a tinted desktop colour it.
struct ProgressRing: View {
    let fraction: Double
    var line: CGFloat = 5
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: line)
            Circle().trim(from: 0, to: max(fraction, 0.001))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
        }
        .padding(line / 2)
        .accessibilityLabel(Text("\(Int((fraction * 100).rounded())) percent sorted"))
    }
}

/// What may need saying under the numbers: the app hasn't counted for a day, or Fuji Import copied new files since.
private enum Note {
    case stale(Date), imported(Int)

    init?(_ c: Counts, now: Date) {
        if c.isStale(at: now), let d = c.updatedDate { self = .stale(d) }
        else if let n = c.imported, n > 0 { self = .imported(n) }
        else { return nil }
    }

    /// "􀐫 3 days ago" or "􀩲 +8 new"
    var text: Text {
        switch self {
        case .stale(let d):
            return Text("\(Image(systemName: "clock")) ") + Text(d, format: .relative(presentation: .named))
        case .imported(let n):
            return Text("\(Image(systemName: "sdcard")) +\(n) new").foregroundStyle(Color.accentColor)
        }
    }
}

/// The title row of the photo widgets, as in Notes or Podcasts: the name in the app's colour, a short status after it.
private struct Header: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = .accentColor
    let detail: Text
    var progress: Double? = nil
    @Environment(\.cullMargin) private var margin

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint).widgetAccentable() }
            Text(title).foregroundStyle(tint).widgetAccentable().layoutPriority(1)
            Spacer(minLength: 8)
            if let progress { ProgressRing(fraction: progress, line: 2.5).frame(width: 14, height: 14) }
            detail.font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.headline)
        .lineLimit(1)
        // Text on the standard margin, over photos on the tight one.
        .padding(.horizontal, margin - Metrics.tight(margin))
        .padding(.top, margin - Metrics.tight(margin) - 2)
    }
}

/// One photo, filling its cell, corners concentric with the widget. With a mark, the mark's symbol on a soft shade.
private struct Tile: View {
    let item: Counts.Next
    let image: NSImage?
    var showsMark = false
    var linked = true
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.cullAccentedPreview) private var accentedPreview
    private var accented: Bool { accentedPreview ?? (renderingMode == .accented) }

    var body: some View {
        if linked { Link(destination: Links.photo(item.id)) { content } } else { content }
    }

    private var content: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if let image { photo(image) } else { Rectangle().fill(.fill.tertiary) }
            }
            .overlay(alignment: .bottomLeading) { if showsMark, let mark = Mark(item.kind) { shade(mark) } }
            .concentricClip()
            .contentShape(Rectangle())
    }

    @ViewBuilder private func photo(_ image: NSImage) -> some View {
        if #available(macOS 15.0, *) {
            // In the monochrome desktop style the photos go monochrome too, like the system's own widgets; in full
            // colour (and on a Mac that has not asked for the other) they are untouched.
            Image(nsImage: image).resizable().widgetAccentedRenderingMode(.desaturated).scaledToFill()
        } else {
            Image(nsImage: image).resizable().scaledToFill()
        }
    }

    @ViewBuilder private func shade(_ mark: Mark) -> some View {
        if accented { knockout(mark) } else { shadeFullColor(mark) }
    }

    /// Monochrome: black would be tinted white, so a shade or shadow would glow. A white disc with the symbol cut out of
    /// it reads on any photo.
    private func knockout(_ mark: Mark) -> some View {
        Circle().fill(.white.opacity(0.92))
            .frame(width: 22, height: 22)
            .mask {
                Rectangle().overlay {
                    Image(systemName: mark.symbol).font(.system(size: 11, weight: .bold)).blendMode(.destinationOut)
                }.compositingGroup()
            }
            .padding(.leading, 8).padding(.bottom, 7).padding(.top, 18).padding(.trailing, 18)
            .accessibilityLabel(Text(mark.name))
    }

    private func shadeFullColor(_ mark: Mark) -> some View {
        Image(systemName: mark.symbol)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
            .padding(.leading, 8).padding(.bottom, 7).padding(.top, 18).padding(.trailing, 18)
            .background(alignment: .bottomLeading) {
                // Only behind the symbol's corner, so the photo stays clean.
                RadialGradient(colors: [.black.opacity(0.4), .clear], center: .bottomLeading, startRadius: 0, endRadius: 44)
            }
            .accessibilityLabel(Text(mark.name))
    }
}

/// The app's marks, with the symbols its sidebar and chips use.
private enum Mark {
    case keep, edit, remove
    init?(_ kind: String?) {
        switch kind {
        case "keep": self = .keep
        case "edit": self = .edit
        case "remove": self = .remove
        default: return nil
        }
    }
    var symbol: String { self == .keep ? "star.fill" : self == .edit ? "pencil" : "trash.fill" }
    var name: String { self == .keep ? "Kept" : self == .edit ? "To edit" : "To remove" }
}

/// A row of photos that share the width; one photo takes all of it.
private struct PhotoRow: View {
    let items: [Counts.Next]
    let thumbnails: (String) -> NSImage?
    var marks = false
    var linked = true
    var body: some View {
        HStack(spacing: Metrics.gap) {
            ForEach(items, id: \.self) { Tile(item: $0, image: thumbnails($0.file), showsMark: marks, linked: linked) }
        }
    }
}

/// A centred message in the space photos would take.
private struct Message: View {
    let symbol: String
    let title: String
    var detail: String? = nil
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).padding(.bottom, 2)
            Text(title).font(.headline).multilineTextAlignment(.center)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Empty: View {
    let counts: Counts?
    var body: some View {
        if counts == nil {
            Message(symbol: "photo.on.rectangle.angled", title: "Open Fuji Keep", detail: "to count your photos")
        } else {
            Message(symbol: "photo", title: "No Photos to Sort")
        }
    }
}

// MARK: - Sorting

/// Small: how many photos are left, over the ring. Medium adds a grouped card with New, To Edit and To Remove. Both
/// open the app.
struct SortingView: View {
    let counts: Counts?
    var medium = false
    var now: Date = .now
    @Environment(\.cullMargin) private var margin

    var body: some View {
        Group {
            if let c = counts, c.total > 0 {
                if medium {
                    HStack(spacing: Metrics.tight(margin)) {
                        summary(c).padding([.leading, .vertical], margin - Metrics.tight(margin))
                        card(c).frame(width: 186)
                    }
                    .padding(Metrics.tight(margin))
                } else {
                    summary(c).padding(margin)
                }
            } else {
                Empty(counts: counts).padding(margin)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(Links.open)
    }

    private func done(_ c: Counts) -> Bool { c.left == 0 && !c.isStale(at: now) }

    /// The big number and what it counts, read top to bottom like Weather's: the ring (or a tick once everything is
    /// sorted), the number, its label, then one line of context.
    private func summary(_ c: Counts) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if done(c) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.green)
                    .widgetAccentable().frame(width: 34, height: 34, alignment: .leading)
            } else {
                ProgressRing(fraction: c.fraction, line: 5).frame(width: 34, height: 34)
            }
            Spacer(minLength: 6)
            Text(done(c) ? c.total : c.left, format: .number)
                .font(.system(size: 38, weight: .semibold, design: .rounded))
                .minimumScaleFactor(0.5).lineLimit(1)
                .contentTransition(.numericText())
            Text(done(c) ? "All Sorted" : "Left to Sort").font(.headline).lineLimit(1)
            footer(c).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).padding(.top, 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func footer(_ c: Counts) -> Text {
        if let note = Note(c, now: now) { return note.text }
        if done(c) { return Text((c.toEdit ?? 0) > 0 ? "\(c.toEdit ?? 0) to edit" : "Nothing left") }
        return Text("\(c.sorted) of \(c.total) sorted")
    }

    /// New, To Edit and To Remove as an inset group, as Settings lists them.
    private func card(_ c: Counts) -> some View {
        VStack(spacing: 0) {
            row("circle.dashed", "New", c.left, .accentColor)
            Divider().padding(.leading, 26)
            row("pencil", "To Edit", c.toEdit ?? 0, .orange)
            Divider().padding(.leading, 26)
            row("trash", "To Remove", c.toRemove ?? 0, .red)
        }
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity)
        .concentricCard()
    }

    private func row(_ symbol: String, _ title: String, _ n: Int, _ tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18).widgetAccentable()
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text(n, format: .number).fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(n == 0 ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
        }
        .font(.body)
        .frame(maxHeight: .infinity)
    }
}

// MARK: - Next Up

/// The next photos to look at, each opening in the app. Medium: three across. Large: the very next one big, then
/// three. Once everything is sorted it becomes Recently Sorted under "All Sorted".
struct NextUpView: View {
    let counts: Counts?
    var large = false
    var thumbnails: (String) -> NSImage? = { _ in nil }
    /// Off only for the preview pictures: SwiftUI can't draw a Link outside a widget.
    var linked = true
    var now: Date = .now
    @Environment(\.cullMargin) private var margin

    var body: some View {
        if let c = counts, c.total > 0, c.left > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Header(title: "Next Up", detail: detail(c), progress: c.fraction).widgetURL(Links.open)
                gallery(c.next ?? [])
            }
            .padding(Metrics.tight(margin))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(Links.open)
        } else if let c = counts, c.total > 0 {
            RecentView(counts: c, large: large, allSorted: true, thumbnails: thumbnails, linked: linked, now: now)
        } else {
            Empty(counts: counts).padding(margin).widgetURL(Links.open)
        }
    }

    private func detail(_ c: Counts) -> Text {
        let left = Text("\(c.left) left")
        guard let note = Note(c, now: now) else { return left }
        return left + Text(" · ") + note.text
    }

    @ViewBuilder private func gallery(_ next: [Counts.Next]) -> some View {
        if next.isEmpty {
            Message(symbol: "photo.on.rectangle", title: "Nothing to Show Yet", detail: "Open Fuji Keep to see what's next")
        } else if large {
            VStack(spacing: Metrics.gap) {
                PhotoRow(items: [next[0]], thumbnails: thumbnails, linked: linked)
                if next.count > 1 {
                    PhotoRow(items: Array(next.dropFirst().prefix(3)), thumbnails: thumbnails, linked: linked)
                        .frame(height: 104)
                }
            }
        } else {
            PhotoRow(items: Array(next.prefix(3)), thumbnails: thumbnails, linked: linked)
        }
    }
}

// MARK: - Recently Sorted

/// The newest photos decided on, each with its mark: kept, to edit or to remove. Medium: three across. Large: a two by
/// two contact sheet. With `allSorted` it is Next Up's picture of a finished job.
struct RecentView: View {
    let counts: Counts?
    var large = false
    var allSorted = false
    var thumbnails: (String) -> NSImage? = { _ in nil }
    var linked = true
    var now: Date = .now
    @Environment(\.cullMargin) private var margin

    var body: some View {
        if let c = counts, c.total > 0 {
            VStack(alignment: .leading, spacing: 8) {
                header(c)
                gallery(c.recent ?? [], decided: c.decided ?? c.sorted)
            }
            .padding(Metrics.tight(margin))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(Links.open)
        } else {
            Empty(counts: counts).padding(margin).widgetURL(Links.open)
        }
    }

    private func header(_ c: Counts) -> some View {
        let n = c.decided ?? c.sorted
        var detail = Text("\(n) sorted")
        if let edit = c.toEdit, edit > 0 { detail = detail + Text(" · \(edit) to edit") }
        if let note = Note(c, now: now) { detail = Text("\(n) sorted · ") + note.text }
        return allSorted
            ? Header(title: "All Sorted", symbol: "checkmark.circle.fill", tint: .green, detail: detail)
            : Header(title: "Recently Sorted", detail: detail)
    }

    @ViewBuilder private func gallery(_ recent: [Counts.Next], decided: Int) -> some View {
        if recent.isEmpty && allSorted {
            Message(symbol: "checkmark.circle", title: "Nothing Left to Sort", detail: "New photos appear here after an import")
        } else if recent.isEmpty && decided > 0 {
            // Thumbnails come from JPEGs on this Mac only: never one that would have to be downloaded first.
            Message(symbol: "icloud", title: "No Photos to Show", detail: "Only photos on this Mac appear here")
        } else if recent.isEmpty {
            Message(symbol: "star", title: "Nothing Sorted Yet", detail: "Photos you sort appear here")
        } else if large {
            let items = Array(recent.prefix(4))
            VStack(spacing: Metrics.gap) {
                PhotoRow(items: Array(items.prefix(2)), thumbnails: thumbnails, marks: true, linked: linked)
                if items.count > 2 {
                    PhotoRow(items: Array(items.dropFirst(2)), thumbnails: thumbnails, marks: true, linked: linked)
                }
            }
        } else {
            PhotoRow(items: Array(recent.prefix(3)), thumbnails: thumbnails, marks: true, linked: linked)
        }
    }
}
