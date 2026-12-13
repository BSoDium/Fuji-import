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
    /// The photos shown in the widgets' galleries, at most.
    private static let galleryCount = 6
    private static let recentCount = 4

    private func write(_ model: CullModel?) {
        // Not for the demo library or snapshot runs: the widget is about the real photos.
        guard let model, CullModel.keepsSettings, !model.isDemo, model.folder != nil else { return }
        let new = Review.progress(photos: model.photos.map(\.id),
                                  state: ReviewState(sorted: model.sortedIDs, toEdit: model.toEdit), marks: model.marks)
        let left = new.total - new.done
        // Next Up: undecided photos (no mark, not set aside for editing). Local JPEGs only: a thumbnail never makes
        // Nextcloud download a photo.
        var next: [(String, URL, String)] = []
        for p in model.photos where next.count < Self.galleryCount {
            guard !model.sortedIDs.contains(p.id), !model.toEdit.contains(p.id), model.marks[p.id] == nil,
                  let url = p.jpeg, FullImages.isLocal(url) else { continue }
            next.append((p.id, url, ""))
        }
        // Recently Sorted: decided photos (a mark, or set aside for editing), newest first.
        var recent: [(String, URL, String)] = []
        var decided = 0
        for p in model.photos.sorted(by: { $0.date > $1.date }) {
            let mark = model.marks[p.id]
            guard mark != nil || model.toEdit.contains(p.id) else { continue }
            decided += 1
            guard recent.count < Self.recentCount, let url = p.jpeg, FullImages.isLocal(url) else { continue }
            recent.append((p.id, url, model.toEdit.contains(p.id) ? "edit" : (mark == .reject ? "remove" : "keep")))
        }
        let body = Body(sorted: model.photos.count - left, left: left, toEdit: model.toEdit.count,
                        toRemove: model.marks.values.filter(\.removes).count, decided: decided,
                        next: next.map(\.0), recent: recent.map { $0.0 + ":" + $0.2 })
        let ids = next.map(\.0) + recent.map(\.0)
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
            var keep: Set<String> = []
            func thumbs(_ items: [(String, URL, String)], prefix: String) -> [Out.Next] {
                var shown: [Out.Next] = []
                for (i, item) in items.enumerated() {
                    // A new name per photo (WidgetKit caches by path); the first recent one is the large widget's
                    // big picture, so it is bigger.
                    let name = "\(prefix)\(i)-\(abs(item.0.hashValue)).jpg"
                    let file = dir.appendingPathComponent("thumbs/\(name)")
                    if needThumbs || !fm.fileExists(atPath: file.path) {
                        guard Self.thumbnail(item.1, to: file, size: prefix == "r" && i == 0 ? 700 : 300) else { continue }
                    }
                    keep.insert(name)
                    shown.append(Out.Next(id: item.0, file: name, kind: item.2.isEmpty ? nil : item.2))
                }
                return shown
            }
            let out = Out(sorted: body.sorted, left: body.left, toEdit: body.toEdit, toRemove: body.toRemove,
                          decided: decided, updated: Date().timeIntervalSince1970,
                          next: thumbs(next, prefix: "n"), recent: thumbs(recent, prefix: "r"))
            guard let data = try? encoder.encode(out) else { return }
            do { try data.write(to: dir.appendingPathComponent("counts.json"), options: .atomic) } catch { return }
            // Old thumbnails go; the files the data names stay.
            for f in (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("thumbs").path)) ?? []
            where !keep.contains(f) { try? fm.removeItem(at: dir.appendingPathComponent("thumbs/\(f)")) }
            // Photos imported since are counted now: the importer's hint is stale.
            try? fm.removeItem(at: dir.appendingPathComponent("imported.json"))
            await MainActor.run { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    private struct Body: Encodable {
        let sorted, left, toEdit, toRemove, decided: Int
        let next, recent: [String]
    }
    private struct Out: Encodable {
        struct Next: Encodable { let id, file: String; let kind: String? }
        let sorted, left, toEdit, toRemove, decided: Int
        let updated: Double
        let next, recent: [Next]
    }

    /// A JPEG of at most `size` px of the photo for the widget (it can't read the photo folder itself).
    nonisolated private static func thumbnail(_ url: URL, to dest: URL, size: Int) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary),
              let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(out, img, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }
}
