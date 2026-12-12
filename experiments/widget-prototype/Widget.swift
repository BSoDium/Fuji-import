// Throwaway prototype: one static widget, to see whether macOS accepts it at all.
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry { let date: Date }

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        completion(Timeline(entries: [Entry(date: .now)], policy: .never))
    }
}

struct HelloWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "hello", provider: Provider()) { _ in
            VStack(spacing: 6) {
                Image(systemName: "camera.fill").font(.title)
                Text("Hello from Fuji Cull").font(.headline).multilineTextAlignment(.center)
            }
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Fuji Prototype")
        .description("A static test widget.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// The counter: reads the file counts.py writes.
struct Counts: Decodable { let sorted: Int; let left: Int }

struct CountEntry: TimelineEntry { let date: Date; let counts: Counts? }

struct CountProvider: TimelineProvider {
    /// The user's real home: inside the sandbox, NSHomeDirectory() is the widget's own container.
    static func read() -> Counts? {
        guard let pw = getpwuid(getuid()) else { return nil }
        let file = URL(fileURLWithPath: String(cString: pw.pointee.pw_dir))
            .appendingPathComponent("Library/Application Support/FujiWidgetPrototype/counts.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Counts.self, from: $0) }
    }
    func placeholder(in context: Context) -> CountEntry { CountEntry(date: .now, counts: Counts(sorted: 120, left: 34)) }
    func getSnapshot(in context: Context, completion: @escaping (CountEntry) -> Void) {
        completion(CountEntry(date: .now, counts: Self.read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<CountEntry>) -> Void) {
        completion(Timeline(entries: [CountEntry(date: .now, counts: Self.read())],
                            policy: .after(.now.addingTimeInterval(15 * 60))))
    }
}

struct CountWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "counts", provider: CountProvider()) { entry in
            VStack(alignment: .leading, spacing: 2) {
                if let c = entry.counts {
                    Text("\(c.left)").font(.system(size: 40, weight: .semibold, design: .rounded))
                    Text("left to sort").font(.headline)
                    Spacer(minLength: 4)
                    ProgressView(value: Double(c.sorted), total: Double(max(c.sorted + c.left, 1)))
                    Text("\(c.sorted) sorted").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No counts yet").font(.headline)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Fuji Sorting")
        .description("Photos sorted and left to sort.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct Widgets: WidgetBundle {
    var body: some Widget {
        HelloWidget()
        CountWidget()
    }
}
