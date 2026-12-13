// The app's side of the desktop widget: writes how many photos are sorted and left to sort, and asks macOS to redraw.
// Compiled into Fuji Cull; the widget itself is Widget.swift. See README.md.
import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers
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
        // Coming back to the app also refreshes the "updated" time the widget shows.
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self, weak model] _ in MainActor.assumeIsolated { self?.write(model) } }
            .store(in: &watchers)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self, weak model] _ in MainActor.assumeIsolated { self?.write(model) } }
            .store(in: &watchers)
    }

    private var lastIDs: [String] = []
    private var lastBody: Data?
    private var lastWrite = Date.distantPast
    /// The photos shown in the widget's gallery, at most.
    private static let galleryCount = 6

    private func write(_ model: CullModel?) {
        // Not for the demo library or snapshot runs: the widget is about the real photos.
        guard let model, CullModel.keepsSettings, !model.isDemo, model.folder != nil else { return }
        let new = Review.progress(photos: model.photos.map(\.id),
                                  state: ReviewState(sorted: model.sortedIDs, seen: model.seen), marks: model.marks)
        let left = new.total - new.done
        // The next photos to look at, in the order they are in: new, not looked at and not marked.
        let next = model.photos.lazy
            .filter { !model.sortedIDs.contains($0.id) && !model.seen.contains($0.id) && model.marks[$0.id] == nil }
            .compactMap { p in p.jpeg.flatMap { FullImages.isLocal($0) ? (p.id, $0) : nil } }
            .prefix(Self.galleryCount).map { $0 }
        let body = Body(sorted: model.photos.count - left, left: left, toEdit: model.toEdit.count,
                        toRemove: model.marks.values.filter(\.removes).count, next: next.map(\.0))
        let ids = next.map(\.0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let key = try? encoder.encode(body) else { return }
        // Unchanged counts are written again only to refresh the "updated" time, at most every five minutes.
        if key == lastBody, Date().timeIntervalSince(lastWrite) < 300 { return }
        lastBody = key; lastWrite = Date()
        let needThumbs = ids != lastIDs
        lastIDs = ids
        Task.detached(priority: .utility) {
            // A folder of its own: the only one the sandboxed widget is allowed to read (widget.entitlements).
            let dir = AppSupport.dir.appendingPathComponent("Widget")
            let fm = FileManager.default
            do { try fm.createDirectory(at: dir.appendingPathComponent("thumbs"), withIntermediateDirectories: true) }
            catch { return }
            var shown: [Out.Next] = []
            for (i, item) in next.enumerated() {
                let name = "\(i)-\(abs(item.0.hashValue)).jpg"      // a new name per photo: WidgetKit caches by path
                if needThumbs || !fm.fileExists(atPath: dir.appendingPathComponent("thumbs/\(name)").path) {
                    guard Self.thumbnail(item.1, to: dir.appendingPathComponent("thumbs/\(name)")) else { continue }
                }
                shown.append(Out.Next(id: item.0, file: name))
            }
            let out = Out(sorted: body.sorted, left: body.left, toEdit: body.toEdit, toRemove: body.toRemove,
                          updated: Date().timeIntervalSince1970,
                          next: shown)
            guard let data = try? encoder.encode(out) else { return }
            do { try data.write(to: dir.appendingPathComponent("counts.json"), options: .atomic) } catch { return }
            // Old thumbnails go; the files the data names stay.
            let keep = Set(shown.map(\.file))
            for f in (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("thumbs").path)) ?? []
            where !keep.contains(f) { try? fm.removeItem(at: dir.appendingPathComponent("thumbs/\(f)")) }
            // Photos imported since are counted now: the importer's hint is stale.
            try? fm.removeItem(at: dir.appendingPathComponent("imported.json"))
            await MainActor.run { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    private struct Body: Encodable { let sorted, left, toEdit, toRemove: Int; let next: [String] }
    private struct Out: Encodable {
        struct Next: Encodable { let id, file: String }
        let sorted, left, toEdit, toRemove: Int
        let updated: Double
        let next: [Next]
    }

    /// A 300 px JPEG of the photo for the widget (it can't read the photo folder itself).
    nonisolated private static func thumbnail(_ url: URL, to dest: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 300] as CFDictionary),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(out, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }
}
