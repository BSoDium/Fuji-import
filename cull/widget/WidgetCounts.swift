// The app's side of the desktop widget: writes how many photos are sorted and left to sort, and asks macOS to redraw.
// Compiled into Fuji Cull; the widget itself is Widget.swift. See README.md.
import AppKit
import Combine
import WidgetKit

@MainActor
final class WidgetCounts {
    static let shared = WidgetCounts()
    private var watchers: Set<AnyCancellable> = []
    private var written: Data?

    /// Watches the model: the counts are written a second after it last changed, and on quit.
    func follow(_ model: CullModel) {
        watchers = []
        model.objectWillChange
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self, weak model] _ in MainActor.assumeIsolated { self?.write(model) } }
            .store(in: &watchers)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self, weak model] _ in MainActor.assumeIsolated { self?.write(model) } }
            .store(in: &watchers)
    }

    private func write(_ model: CullModel?) {
        // Not for the demo library or snapshot runs: the widget is about the real photos.
        guard let model, CullModel.keepsSettings, !model.isDemo, model.folder != nil else { return }
        let new = Review.progress(photos: model.photos.map(\.id),
                                  state: ReviewState(sorted: model.sortedIDs, toEdit: model.toEdit), marks: model.marks)
        let left = new.total - new.done
        let counts = ["sorted": model.photos.count - left, "left": left]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(counts), data != written else { return }
        // A folder of its own: the only one the sandboxed widget is allowed to read (widget.entitlements).
        let dir = AppSupport.dir.appendingPathComponent("Widget")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: dir.appendingPathComponent("counts.json"), options: .atomic)
        } catch { return }
        written = data
        WidgetCenter.shared.reloadAllTimelines()
    }
}
