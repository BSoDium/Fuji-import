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

/// A ring that fills as photos are sorted. `widgetAccentable` lets a tinted desktop colour it.
struct ProgressRing: View {
    let fraction: Double
    var line: CGFloat = 9
    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: line)
            Circle().trim(from: 0, to: max(fraction, 0.001))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
        }
        .padding(line / 2)
    }
}

/// "Open Fuji Cull to update · 3 days ago", or nothing while the numbers are recent.
private struct StaleNote: View {
    let counts: Counts
    let now: Date
    var body: some View {
        if counts.isStale(at: now), let date = counts.updatedDate {
            VStack(spacing: 1) {
                Text("Open Fuji Cull to update").font(.caption2.weight(.semibold))
                Text(date, format: .relative(presentation: .named)).font(.caption2).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        }
    }
}

private struct ImportedNote: View {
    let counts: Counts
    var body: some View {
        if let n = counts.imported, n > 0 {
            Text(n == 1 ? "+1 new file imported" : "+\(n) new files imported")
                .font(.caption2).foregroundStyle(Color.accentColor)
        }
    }
}

private struct Empty: View {
    let counts: Counts?
    var body: some View {
        VStack(spacing: 4) {
            if counts == nil {
                Image(systemName: "photo.on.rectangle.angled").font(.title).foregroundStyle(.secondary)
                Text("Open Fuji Cull to count your photos").font(.headline).multilineTextAlignment(.center)
            } else {
                Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
                Text("No photos to sort").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct AllSorted: View {
    let counts: Counts
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text("All sorted").font(.headline)
            Text("\(counts.total) photos").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Small: the ring. Medium: the ring beside what is waiting. Both open the app.
struct SortingView: View {
    let counts: Counts?
    var medium = false
    var now: Date = .now

    var body: some View {
        Group {
            if let counts, counts.total > 0 {
                if counts.left == 0 && !counts.isStale(at: now) { AllSorted(counts: counts) }
                else if medium { stats(counts) } else { ring(counts) }
            } else {
                Empty(counts: counts)
            }
        }
        .widgetURL(Links.open)
    }

    private func ring(_ c: Counts) -> some View {
        VStack(spacing: 6) {
            ZStack {
                ProgressRing(fraction: c.fraction, line: 9)
                VStack(spacing: 0) {
                    Text(c.left, format: .number).font(.system(.title, design: .rounded, weight: .semibold))
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text("left").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
            }
            if c.isStale(at: now) { StaleNote(counts: c, now: now) }
            else if (c.imported ?? 0) > 0 { ImportedNote(counts: c) }
            else { Text("\(c.sorted) of \(c.total) sorted").font(.caption2).foregroundStyle(.secondary) }
        }
    }

    private func stats(_ c: Counts) -> some View {
        HStack(spacing: 14) {
            ZStack {
                ProgressRing(fraction: c.fraction, line: 9)
                VStack(spacing: 0) {
                    Text(c.left, format: .number).font(.system(.title, design: .rounded, weight: .semibold))
                        .minimumScaleFactor(0.6).lineLimit(1)
                    Text("left").font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
            }
            .aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 7) {
                row("circle.dotted", "New", c.left, .accentColor)
                row("pencil", "To Edit", c.toEdit ?? 0, .orange)
                row("trash", "To Remove", c.toRemove ?? 0, .red)
                Spacer(minLength: 0)
                if c.isStale(at: now) { StaleNote(counts: c, now: now) }
                else if (c.imported ?? 0) > 0 { ImportedNote(counts: c) }
                else { Text("\(c.sorted) of \(c.total) sorted").font(.caption2).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ symbol: String, _ title: String, _ n: Int, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16).widgetAccentable()
            Text(title)
            Spacer(minLength: 4)
            Text(n, format: .number).fontWeight(.semibold).monospacedDigit()
        }
        .font(.callout)
    }
}

/// Next up: the next photos to look at, each opening in the app. Medium shows four, large six.
struct NextUpView: View {
    let counts: Counts?
    var large = false
    var thumbnails: (String) -> NSImage? = { _ in nil }
    /// Off only for the preview pictures: SwiftUI can't draw a Link outside a widget.
    var linked = true
    var now: Date = .now

    var body: some View {
        if let c = counts, c.total > 0, c.left > 0 {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ProgressRing(fraction: c.fraction, line: 5).frame(width: large ? 46 : 38, height: large ? 46 : 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(c.left) left to sort").font(large ? .headline : .subheadline.weight(.semibold))
                        if c.isStale(at: now), let d = c.updatedDate {
                            Text("Updated ").font(.caption).foregroundStyle(.secondary)
                                + Text(d, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                        } else if (c.imported ?? 0) > 0 {
                            ImportedNote(counts: c)
                        } else {
                            Text("\(c.sorted) of \(c.total) sorted").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .widgetURL(Links.open)
                gallery(c.next ?? [], count: large ? 6 : 4, columns: large ? 3 : 4)
                if large, !(c.next ?? []).isEmpty {
                    Spacer(minLength: 0)
                    Text("Click a photo to open it in Fuji Cull").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if let c = counts, c.total > 0 {
            // Everything is sorted: the same photos as Recently Sorted, under "All sorted".
            if let recent = c.recent, !recent.isEmpty {
                RecentView(counts: c, large: large, allSorted: true, thumbnails: thumbnails, linked: linked, now: now)
            } else {
                SortingView(counts: c, now: now)
            }
        } else {
            Empty(counts: counts).widgetURL(Links.open)
        }
    }

    @ViewBuilder private func gallery(_ next: [Counts.Next], count: Int, columns: Int) -> some View {
        if next.isEmpty {
            Text("Open Fuji Cull to see what's next").font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let items = Array(next.prefix(count))
            let rows = (items.count + columns - 1) / columns
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(0..<rows, id: \.self) { r in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in
                            let i = r * columns + c
                            if i < items.count { tile(items[i]) } else { Color.clear }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func tile(_ item: Counts.Next) -> some View {
        if linked { Link(destination: Links.photo(item.id)) { tileImage(item) } } else { tileImage(item) }
    }

    private func tileImage(_ item: Counts.Next) -> some View {
        Group {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image = thumbnails(item.file) {
                        photo(image)
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder private func photo(_ image: NSImage) -> some View {
        if #available(macOS 15.0, *) {
            Image(nsImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
        } else {
            Image(nsImage: image).resizable().scaledToFill()
        }
    }
}


/// Recently Sorted: the newest photos decided on, each marked as kept, set aside to edit or to remove. Large has one
/// big photo and three more, medium four. With `allSorted` it is Next Up's picture of a finished job.
struct RecentView: View {
    let counts: Counts?
    var large = false
    var allSorted = false
    var thumbnails: (String) -> NSImage? = { _ in nil }
    var linked = true
    var now: Date = .now

    var body: some View {
        if let c = counts, c.total > 0, let recent = c.recent, !recent.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                header(c)
                if large { largeGallery(Array(recent.prefix(4))) } else { row(Array(recent.prefix(4))) }
                if large {
                    Spacer(minLength: 0)
                    Text("Click a photo to open it in Fuji Cull").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(Links.open)
        } else if let c = counts, c.total > 0 {
            VStack(spacing: 4) {
                Image(systemName: "checkmark.circle").font(.title).foregroundStyle(.secondary)
                Text("Photos you sort appear here").font(.headline).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).widgetURL(Links.open)
        } else {
            Empty(counts: counts).widgetURL(Links.open)
        }
    }

    private func header(_ c: Counts) -> some View {
        HStack(spacing: 10) {
            if allSorted {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 26)).foregroundStyle(.green)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(allSorted ? "All sorted" : "Recently Sorted").font(.headline)
                if c.isStale(at: now), let d = c.updatedDate {
                    Text("Updated ").font(.caption).foregroundStyle(.secondary)
                        + Text(d, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(summary(c)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func summary(_ c: Counts) -> String {
        let n = c.decided ?? c.sorted
        let edit = c.toEdit ?? 0
        return edit > 0 ? "\(n) photos · \(edit) to edit" : "\(n) photos"
    }

    private func row(_ items: [Counts.Next]) -> some View {
        HStack(spacing: 8) { ForEach(items, id: \.self) { tile($0, hero: false) } }
    }

    private func largeGallery(_ items: [Counts.Next]) -> some View {
        VStack(spacing: 8) {
            if let first = items.first {
                tile(first, hero: true)
                HStack(spacing: 8) { ForEach(Array(items.dropFirst()), id: \.self) { tile($0, hero: false) } }
            }
        }
    }

    @ViewBuilder private func tile(_ item: Counts.Next, hero: Bool) -> some View {
        if linked { Link(destination: Links.photo(item.id)) { tileImage(item, hero: hero) } } else { tileImage(item, hero: hero) }
    }

    private func tileImage(_ item: Counts.Next, hero: Bool) -> some View {
        Color.clear
            .aspectRatio(hero ? 2 : 1, contentMode: .fit)
            .overlay {
                if let image = thumbnails(item.file) { photo(image) } else { Rectangle().fill(.quaternary) }
            }
            .overlay(alignment: .bottomTrailing) { badge(item.kind) }
            .clipShape(RoundedRectangle(cornerRadius: hero ? 12 : 8, style: .continuous))
    }

    @ViewBuilder private func badge(_ kind: String?) -> some View {
        let symbol = kind == "edit" ? "pencil" : kind == "remove" ? "trash" : "checkmark"
        Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
            .frame(width: 18, height: 18).background(.black.opacity(0.45), in: Circle()).padding(5)
    }

    @ViewBuilder private func photo(_ image: NSImage) -> some View {
        if #available(macOS 15.0, *) {
            Image(nsImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
        } else {
            Image(nsImage: image).resizable().scaledToFill()
        }
    }
}
