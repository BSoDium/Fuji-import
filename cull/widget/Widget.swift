// Fuji Keep's desktop widget: photos sorted and left to sort, as the app last wrote them (WidgetCounts.swift).
import SwiftUI
import WidgetKit

struct CountsEntry: TimelineEntry { let date: Date; let counts: Counts? }

struct CountsProvider: TimelineProvider {
    private static let sample = Counts(sorted: 120, left: 34)

    /// The user's real home: inside the sandbox, NSHomeDirectory() is the widget's own container.
    static func read() -> Counts? {
        guard let user = getpwuid(getuid()) else { return nil }
        let file = URL(fileURLWithPath: String(cString: user.pointee.pw_dir))
            .appendingPathComponent("Library/Application Support/FujiCull/Widget/counts.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Counts.self, from: $0) }
    }

    func placeholder(in context: Context) -> CountsEntry { CountsEntry(date: .now, counts: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (CountsEntry) -> Void) {
        // In the widget gallery, before the app ever ran, show what the widget will look like.
        completion(CountsEntry(date: .now, counts: Self.read() ?? (context.isPreview ? Self.sample : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CountsEntry>) -> Void) {
        // The app asks for a redraw when the counts change; the timer is only a fallback.
        completion(Timeline(entries: [CountsEntry(date: .now, counts: Self.read())],
                            policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

@main
struct SortingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "sorting", provider: CountsProvider()) { entry in
            CountsView(counts: entry.counts).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Sorting")
        .description("Photos sorted and left to sort.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
