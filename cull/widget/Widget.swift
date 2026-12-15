// Fuji Keep's desktop widgets, from what the app last wrote (WidgetCounts.swift): Sorting (a ring and the counts)
// and Next Up (the next photos to look at).
import SwiftUI
import WidgetKit

struct CountsEntry: TimelineEntry { let date: Date; let counts: Counts? }

struct CountsProvider: TimelineProvider {
    private static let sample = Counts(sorted: 120, left: 34, toEdit: 12, toRemove: 57)

    /// The user's real home: inside the sandbox, NSHomeDirectory() is the widget's own container.
    static var folder: URL? {
        guard let user = getpwuid(getuid()) else { return nil }
        return URL(fileURLWithPath: String(cString: user.pointee.pw_dir))
            .appendingPathComponent("Library/Application Support/FujiCull/Widget")
    }

    /// Fake data for checking every state (preview.sh): while this folder exists the widgets show it and nothing else.
    /// An empty folder is the first-run state.
    static var preview: URL? {
        guard let preview = folder?.appendingPathComponent("preview"),
              FileManager.default.fileExists(atPath: preview.path) else { return nil }
        return preview
    }

    static func read() -> Counts? {
        func decode(_ file: URL) -> Counts? {
            (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Counts.self, from: $0) }
        }
        if let preview { return decode(preview.appendingPathComponent("counts.json")) }
        guard let folder, var counts = decode(folder.appendingPathComponent("counts.json")) else { return nil }
        // Fuji Import's note of what it copied since the app last counted.
        struct Hint: Decodable { let files: Int; let at: Double }
        if let hint = (try? Data(contentsOf: folder.appendingPathComponent("imported.json")))
            .flatMap({ try? JSONDecoder().decode(Hint.self, from: $0) }), hint.at > (counts.updated ?? 0) {
            counts.imported = hint.files
        }
        return counts
    }

    static func thumbnail(_ file: String) -> NSImage? {
        (preview ?? folder).flatMap { NSImage(contentsOf: $0.appendingPathComponent("thumbs/" + file)) }
    }

    func placeholder(in context: Context) -> CountsEntry { CountsEntry(date: .now, counts: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (CountsEntry) -> Void) {
        // In the widget gallery, before the app ever ran, show what the widget will look like.
        completion(CountsEntry(date: .now, counts: Self.read() ?? (context.isPreview ? Self.sample : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CountsEntry>) -> Void) {
        // The app asks for a redraw when the counts change. The timer picks up Fuji Import's note of new photos
        // while the app is closed, and turns the numbers "stale" once a day has passed.
        let counts = Self.read()
        var entries = [CountsEntry(date: .now, counts: counts)]
        if let updated = counts?.updatedDate {
            let stale = updated.addingTimeInterval(24 * 3600 + 1)
            if stale > .now { entries.append(CountsEntry(date: stale, counts: counts)) }
        }
        completion(Timeline(entries: entries, policy: .after(.now.addingTimeInterval(15 * 60))))
    }
}

struct SortingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "sorting", provider: CountsProvider()) { entry in
            SortingFamilyView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .contentMarginsDisabled()   // the views place text and photos on margins of their own (CountsView.swift)
        .configurationDisplayName("Sorting")
        .description("Photos left to sort, to edit and to remove.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct SortingFamilyView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins
    let entry: CountsEntry
    var body: some View { SortingView(counts: entry.counts, medium: family == .systemMedium, now: entry.date)
            .environment(\.cullMargin, margins.leading > 0 ? margins.leading : 16)
    }
}

struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "next-up", provider: CountsProvider()) { entry in
            NextUpFamilyView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .contentMarginsDisabled()   // the views place text and photos on margins of their own (CountsView.swift)
        .configurationDisplayName("Next Up")
        .description("The next photos to look at. Click one to open it.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct NextUpFamilyView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins
    let entry: CountsEntry
    var body: some View {
        NextUpView(counts: entry.counts, large: family == .systemLarge, thumbnails: CountsProvider.thumbnail,
                   now: entry.date)
            .environment(\.cullMargin, margins.leading > 0 ? margins.leading : 16)
    }
}

struct RecentWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "recent", provider: CountsProvider()) { entry in
            RecentFamilyView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .contentMarginsDisabled()   // the views place text and photos on margins of their own (CountsView.swift)
        .configurationDisplayName("Recently Sorted")
        .description("The photos you sorted last, kept or set aside. Click one to open it.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct RecentFamilyView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetContentMargins) private var margins
    let entry: CountsEntry
    var body: some View {
        RecentView(counts: entry.counts, large: family == .systemLarge, thumbnails: CountsProvider.thumbnail,
                   now: entry.date)
            .environment(\.cullMargin, margins.leading > 0 ? margins.leading : 16)
    }
}

@main
struct FujiCullWidgets: WidgetBundle {
    var body: some Widget { SortingWidget(); NextUpWidget(); RecentWidget() }
}
