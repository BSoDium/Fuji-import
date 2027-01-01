// Fuji Keep: look through the photo folder, mark, and move what you don't keep to the Trash.
// The logic and its safety rules are in Core.swift; this file is the window, the keys and the previews.
import AppKit
import CoreImage
import ImageIO
import QuartzCore
import SwiftUI
import Vision

// MARK: - Previews (the JPEG, or a RAW's embedded preview when the RAW is on this Mac)

final class Previews: @unchecked Sendable {
    static let shared = Previews()
    private let cache = NSCache<NSString, CGImage>()
    // Thumbnails and the fitted loupe image: capped by count and by memory (bytes of decoded pixels), so a folder of
    // thousands at a large thumbnail size can't grow without bound.
    init() { cache.countLimit = 600; cache.totalCostLimit = 512 << 20 }

    /// Decodes run a few at a time (one per performance core is plenty for JPEG): a fast scroll asks for hundreds
    /// of tiles, and running them all at once only makes every one of them late.
    private let gate = DecodeGate(width: max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2)))

    /// Keyed by how often the file's tags were rewritten, so a photo that was turned is decoded again.
    private static func key(_ url: URL, _ maxPixels: Int) -> NSString { "\(url.path)#\(maxPixels)@\(EditGenerations.shared.generation(url))" as NSString }

    /// The image if it is already decoded: a tile that scrolls back into view shows it in its first frame, with no
    /// spinner and no task.
    func cached(_ url: URL, maxPixels: Int) -> CGImage? { cache.object(forKey: Self.key(url, maxPixels)) }

    // MARK: Chip backdrops

    /// What a grid chip shows through it: the tile's photo, small and blurred. Tiny (about 11 KB each), so many more
    /// are kept than thumbnails and one is still there when its thumbnail comes back from the cache.
    private let backdrops: NSCache<NSString, CGImage> = { let c = NSCache<NSString, CGImage>(); c.countLimit = 3000; return c }()
    private let blurContext = CIContext(options: [.cacheIntermediates: false])

    private static func backdropKey(_ url: URL) -> NSString { "\(url.path)@\(EditGenerations.shared.generation(url))" as NSString }
    func cachedBackdrop(_ url: URL) -> CGImage? { backdrops.object(forKey: Self.backdropKey(url)) }

    /// The blurred photo for the chips of `url`'s tile, made from its thumbnail off the main thread (once per photo).
    func backdrop(_ url: URL, from thumbnail: CGImage) async -> CGImage? {
        let key = Self.backdropKey(url)
        if let hit = backdrops.object(forKey: key) { return hit }
        let ctx = blurContext
        let made: CGImage? = await Task.detached(priority: .utility) { Self.blurred(thumbnail, ctx) }.value
        if let made { backdrops.setObject(made, forKey: key) }
        return made
    }

    /// The photo, blurred about as much as Liquid Glass blurs what is under it at the grid's size, a little more
    /// saturated, as glass makes colour under it. Made at the tile's own 3:2 shape (96 x 64) with the photo fitted in
    /// the middle and its blurred edge colours carried on past it, so a chip that reaches beyond a portrait or a
    /// panorama still has frosting under all of it and no sharp edge of the photo shows through.
    static func blurred(_ image: CGImage, _ ctx: CIContext) -> CGImage? {
        let canvas = CGRect(x: 0, y: 0, width: 96, height: 64)
        let source = CIImage(cgImage: image)
        guard source.extent.width > 0, source.extent.height > 0 else { return nil }
        let scale = min(canvas.width / source.extent.width, canvas.height / source.extent.height)
        let small = source.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        let placed = small.transformed(by: CGAffineTransform(
            translationX: (canvas.width - small.extent.width) / 2 - small.extent.minX,
            y: (canvas.height - small.extent.height) / 2 - small.extent.minY))
        let blurred = placed.clampedToExtent()
            .applyingGaussianBlur(sigma: 6)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.25])
            .cropped(to: canvas)
        return ctx.createCGImage(blurred, from: canvas)
    }

    /// A downsampled image of the JPEG. Reading it downloads it if Nextcloud keeps it online only. With `rawOnly`
    /// (the photo has no JPEG) the file is a RAW: its small embedded preview is used, and only when the RAW is
    /// already on this Mac, so drawing a tile never downloads one. A request whose tile has scrolled away before its
    /// turn (the calling task is cancelled) is dropped without reading the file.
    func image(_ url: URL, maxPixels: Int, rawOnly: Bool = false) async -> CGImage? {
        let key = Self.key(url, maxPixels)
        if let hit = cache.object(forKey: key) { return hit }
        guard await gate.enter() else { return nil }
        defer { Task { await gate.leave() } }
        if let hit = cache.object(forKey: key) { return hit }   // decoded by another tile while this one waited
        if Task.isCancelled { return nil }
        let img: CGImage? = await Task.detached(priority: .userInitiated) {
            if rawOnly && !FullImages.isLocal(url) { return nil }
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let opts: [CFString: Any] = [
                // A RAW: the embedded preview if there is one (a full demosaic would be slow); a JPEG: always scaled.
                (rawOnly ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways): true,
                kCGImageSourceCreateThumbnailWithTransform: true,   // camera orientation
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value
        if let img { cache.setObject(img, forKey: key, cost: img.bytesPerRow * img.height) }
        return img
    }
}

/// At most `width` decodes at once. Waiting is cancellable: a waiter whose task is cancelled gives up its place
/// (enter returns false), so tiles that flew past during a fast scroll never decode at all.
actor DecodeGate {
    private let width: Int
    private var running = 0
    private var waiting: [(id: UUID, resume: CheckedContinuation<Bool, Never>)] = []

    init(width: Int) { self.width = width }

    func enter() async -> Bool {
        if Task.isCancelled { return false }
        if running < width { running += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                if Task.isCancelled { c.resume(returning: false) } else { waiting.append((id, c)) }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    func leave() {
        // The most recent waiter first: during a scroll that is the tile now on screen, not one long gone.
        if let next = waiting.popLast() { next.resume.resume(returning: true) } else { running -= 1 }
    }

    private func cancel(_ id: UUID) {
        if let i = waiting.firstIndex(where: { $0.id == id }) { waiting.remove(at: i).resume.resume(returning: false) }
    }
}

struct PreviewImage: View {
    /// The file to draw: the JPEG, or for a RAW-only photo its RAW (`rawOnly`).
    let url: URL?
    let maxPixels: Int
    var rawOnly = false
    /// Given the blurred photo for the tile's chips once there is one (see ChipBackdrop), nil while there is none.
    var onBackdrop: ((CGImage?) -> Void)? = nil
    @State private var image: CGImage?
    @State private var failed = false
    /// Redraws the tile when a photo's tags were rewritten (a turn), whose decode is keyed by that.
    @ObservedObject private var editSignal = EditSignal.shared
    /// Slow enough that a spinner is worth showing: a tile that fills in within 200 ms never shows one.
    @State private var waited = false

    var body: some View {
        // Already decoded (scrolling back): drawn at once rather than a frame later from the task.
        let shown = image ?? url.flatMap { Previews.shared.cached($0, maxPixels: maxPixels) }
        ZStack {
            if let image = shown {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if url == nil || (rawOnly && failed) {
                VStack(spacing: 6) {
                    Image(systemName: "camera.aperture").font(.system(size: 26, weight: .light))
                    Text("RAW only").font(.caption)
                    Text("no preview, and it isn't downloaded for one").font(.caption2).foregroundStyle(.tertiary)
                }.foregroundStyle(.secondary)
            } else if failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else if waited {
                ProgressView().controlSize(.small).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: waited)
        .task(id: "\(url?.path ?? "")#\(maxPixels)@\(url.map { EditGenerations.shared.generation($0) } ?? 0)") {
            waited = false
            let grace = Task { try? await Task.sleep(nanoseconds: 200_000_000); if !Task.isCancelled { waited = true } }
            defer { grace.cancel() }
            image = nil; failed = false
            onBackdrop?(nil)        // until this photo's: the tile falls back on one already made for it
            guard let url else { return }
            var img = Previews.shared.cached(url, maxPixels: maxPixels)
            if img == nil {
                img = await Previews.shared.image(url, maxPixels: maxPixels, rawOnly: rawOnly)
                if Task.isCancelled { return }      // scrolled away: not a failure, it loads when it comes back
                failed = img == nil
            }
            image = img
            guard let onBackdrop else { return }
            if let img, let b = await Previews.shared.backdrop(url, from: img) { onBackdrop(b) } else { onBackdrop(nil) }
        }
    }
}

/// Bumped when Fuji Keep rewrote some photos' tags, for the views that draw them.
final class EditSignal: ObservableObject {
    static let shared = EditSignal()
    @Published var revision = 0
}

// MARK: - Model

enum Filter: String, CaseIterable, Identifiable {
    case all = "All Photos", unmarked = "Unmarked", picks = "Kept", removing = "To Remove", toEdit = "To Edit"
    var id: String { rawValue }
    /// The name on the toolbar's segmented control: short, so the four segments stay narrow and equal.
    var short: String { self == .all ? "All" : rawValue }
    /// How a count of this filter reads in a sentence ("1 kept", "4 unmarked").
    func phrase(_ n: Int) -> String {
        switch self {
        case .all: return "\(n) photo\(n == 1 ? "" : "s")"
        case .unmarked: return "\(n) unmarked"
        case .picks: return "\(n) kept"
        case .removing: return "\(n) to remove"
        case .toEdit: return "\(n) to edit"
        }
    }
    var symbol: String {
        switch self {
        case .all: return "photo.on.rectangle"
        case .unmarked: return "circle.dashed"
        case .picks: return "star"
        case .removing: return "xmark.bin"
        case .toEdit: return "slider.horizontal.3"
        }
    }
}

struct SystemTrash: Trasher {
    func trash(_ url: URL) throws -> URL? {
        var out: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &out)
        return out as URL?
    }
    func restore(_ trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)    // fails if original exists: never overwrites
    }
}

/// The Trash dialog's steps, one sheet throughout so it changes in place instead of closing and opening again.
enum TrashStep: Equatable {
    /// Listing the folder and asking Nextcloud which marked files it has.
    case checking(photos: Int)
    /// What would move, waiting for the Move button.
    case confirm(Plan)
    /// Moving, `done` of `total` files; `stopping` once Stop was pressed.
    case moving(done: Int, total: Int, stopping: Bool)
    /// macOS refused a move for lack of permission: what to do about it.
    case denied(TrashDenial)
}

/// Hands the session to the thread that checks or moves. Only one side uses it at a time: the model touches nothing
/// of the session while `trashBusy` is set.
final class SessionBox: @unchecked Sendable {
    let session: Session
    init(_ session: Session) { self.session = session }
}

/// The Stop button's flag, read by the moving thread between files.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
    func reset() { lock.withLock { value = false } }
}

/// Writes the marks file off the main thread. Each folder's latest marks win (a burst of key presses writes once or
/// twice, not once per press); `flush` waits until everything asked for is on disk (before moving files, and when
/// quitting).
final class MarkSaver: @unchecked Sendable {
    static let shared = MarkSaver()
    private let queue = DispatchQueue(label: "local.fuji-cull.marks", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: [String: (store: MarkStore, marks: [String: StoredMark], folder: URL)] = [:]

    func save(_ marks: [String: StoredMark], for folder: URL, in store: MarkStore,
              failed: @escaping @MainActor (Error) -> Void) {
        let key = store.url.path + "\n" + folder.standardizedFileURL.path
        lock.withLock { pending[key] = (store, marks, folder) }
        queue.async { [self] in
            guard let job = lock.withLock({ pending.removeValue(forKey: key) }) else { return }   // a later call wrote it
            do { try job.store.save(job.marks, for: job.folder) } catch {
                let e = error
                Task { @MainActor in failed(e) }
            }
        }
    }

    func flush() { queue.sync {} }
}

/// Writes which photos are sorted and seen (sorted.json) off the main thread, the latest state of a folder winning.
final class ReviewSaver: @unchecked Sendable {
    static let shared = ReviewSaver()
    private let queue = DispatchQueue(label: "local.fuji-cull.sorted", qos: .utility)
    private let lock = NSLock()
    private var pending: [String: (store: ReviewStore, state: ReviewState, folder: URL)] = [:]

    func save(_ state: ReviewState, for folder: URL, in store: ReviewStore) {
        let key = store.url.path + "\n" + folder.standardizedFileURL.path
        lock.withLock { pending[key] = (store, state, folder) }
        queue.async { [self] in
            guard let job = lock.withLock({ pending.removeValue(forKey: key) }) else { return }
            try? job.store.save(job.state, for: job.folder)
        }
    }

    func flush() { queue.sync {} }
}

/// How photos that came in since the last pass stand apart from the ones already sorted. "sections" (the default)
/// puts the new ones first under a New heading, the sorted ones after them, folded; "divider" keeps time order and
/// draws a New line where the new ones start, as Messages and Slack mark where unread messages begin.
enum NewStyle: String, CaseIterable, Identifiable {
    case sections, divider, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sections: return "New Photos First"
        case .divider: return "New Photos Line"
        case .off: return "Don't Separate New Photos"
        }
    }
}

/// Which way the grid runs in time: the newest photos on top (the default, as Photos and Mail), or the oldest.
enum SortOrder: String, CaseIterable, Identifiable {
    case newestFirst, oldestFirst
    var id: String { rawValue }
    var title: String { self == .newestFirst ? "Newest First" : "Oldest First" }
}

/// One part of the grid: the new photos, the sorted ones, or everything when the grid isn't split.
struct GridPart {
    let part: GridLayout.Part?
    let entries: [Stacks.Entry]
    /// Photos in it, frames of closed stacks included, also while it's folded.
    let count: Int
    let folded: Bool
}

@MainActor
final class CullModel: ObservableObject {
    @Published private(set) var folder: URL?
    @Published private(set) var photos: [Photo] = [] {
        didSet {
            index = Dictionary(photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            layoutRevision &+= 1
        }
    }
    private var index: [String: Int] = [:]
    @Published private(set) var marks: [String: Mark] = [:] { didSet { layoutRevision &+= 1 } }
    /// Bumped whenever anything the grid's layout depends on changes, so the layout is worked out once per change
    /// and not on every redraw (the grid redraws while scrolling, as tiles load and hints arrive).
    private var layoutRevision = 0
    /// Changes whenever the grid's layout can: for what is worked out from it and kept (the scroll label's rows).
    var layoutStamp: Int { layoutRevision }
    private var entriesCache: (rev: Int, value: [Stacks.Entry])?
    private var sectionsCache: (rev: Int, cols: Int, value: [GridLayout.Section])?
    @Published var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            showRAW = false
            if !focusStatus.isEmpty, status == focusStatus { status = "" }   // what F said was about the previous photo
            if !stackStatus.isEmpty, status == stackStatus { status = "" }
            describeStack()
        }
    }
    private var focusStatus = ""
    private var stackStatus = ""
    /// More than one grid entry selected (⌘-click, Shift-click, Shift-arrows, ⌘A, a drag over the grid): marks and E
    /// then go on all of them at once, as one step for ⌘Z. Entry ids (a closed stack by its cover); empty while
    /// only `selection` is selected. `selection` stays the photo in focus, where the arrows and Space start.
    @Published private(set) var multi: Set<String> = [] { didSet { multiRevision &+= 1 } }
    private var multiRevision = 0
    /// Where a Shift-click or Shift-arrow range starts; nil means the selection.
    private var anchor: String?
    /// A drag is drawing a selection rectangle over the grid: the tap that ends it isn't a click, and the grid
    /// doesn't scroll to the photo in focus while it changes under the pointer.
    var marqueeActive = false
    /// Counts the taps tiles took, so a tap on the grid as a whole can tell whether a tile had it (see GridPane).
    var tileTaps = 0
    @Published var loupe = false {
        didSet {
            if loupe { multi = []; anchor = nil }     // full screen shows one photo: marks go on that one
            if !loupe { actualSize = false; showRAW = false; loupeShownID = nil; revealSelection() }
        }
    }
    @Published var actualSize = false       // loupe at 100%
    @Published var showRAW = false          // loupe shows the developed RAW (downloads it); reset on every move
    var zoomCenter = CGPoint(x: 0.5, y: 0.5) // kept from photo to photo, to compare the same spot in a burst
    @Published var recenter = 0             // bumped to move the 100% view to zoomCenter
    @Published var focusPoint: FocusArea?   // of the photo in the loupe, if the camera recorded it
    @Published var showFocus = true
    /// Open or closed as you left it: the panel comes back at the next launch. Snapshot runs neither read nor write it.
    private static let remembersInfo = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] == nil
    /// The details panel in the full-screen view: open by default (the loupe has the room, and it holds what the chips
    /// over the photo used to say), and kept as you leave it, separately from the grid's.
    /// Full screen changes the panel without the slide, as every other change there is instant; the grid keeps it.
    func toggleDetails() {
        var t = Transaction(animation: nil)
        t.disablesAnimations = loupe
        withTransaction(t) { infoOpen.toggle() }
    }
    @Published var showLoupeInfo = !remembersInfo || (UserDefaults.standard.object(forKey: "showLoupeInfo") as? Bool ?? true) {
        didSet { if Self.remembersInfo { UserDefaults.standard.set(showLoupeInfo, forKey: "showLoupeInfo") } }
    }
    /// Whether the details panel is showing now, in whichever view is up. I and the Details button toggle this one.
    /// In the grid it is the window's inspector. In full screen the inspector is left exactly as the grid had it (so
    /// nothing around the grid resizes on the way in or out), and when it is closed the loupe draws its own panel
    /// beside the photo, which comes and goes with the loupe itself.
    var infoOpen: Bool {
        get { loupe ? (showInfo || showLoupeInfo) : showInfo }
        set {
            if !loupe { showInfo = newValue; return }
            if newValue { if !showInfo { showLoupeInfo = true } } else { showInfo = false; showLoupeInfo = false }
        }
    }
    /// The loupe's own panel is the one showing (the inspector is closed).
    var loupePanelEmbedded: Bool { loupe && showLoupeInfo && !showInfo }
    @Published var showInfo = remembersInfo && UserDefaults.standard.bool(forKey: "showInfo") {
        didSet {
            guard showInfo != oldValue else { return }
            if Self.remembersInfo { UserDefaults.standard.set(showInfo, forKey: "showInfo") }
            // Set in the same change as showInfo, so the grid never sees "closed and not sliding" for a frame.
            panelClosingRun &+= 1
            panelClosing = !showInfo
            guard !showInfo else { return }
            let run = panelClosingRun
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.panelClosingRun == run else { return }    // reopened meanwhile: that run is over
                self.panelClosing = false
            }
        }
    }
    /// The details panel is sliding out: the grid keeps its width until it has finished, so the tiles don't re-flow
    /// on every frame of the animation (and the grid is laid out once, not thirty times).
    @Published private(set) var panelClosing = false
    private var panelClosingRun = 0
    /// The keyboard shortcuts sheet (Help ▸ Keyboard Shortcuts, ⌘/).
    @Published var showKeys = false
    /// The welcome sheet: shown once at first launch, and from Help ▸ Welcome to Fuji Keep.
    @Published var showWelcome = false
    /// The photo the full-screen view is actually showing. It lags the selection while a photo loads (a RAW from
    /// Nextcloud takes a while), and a mark is only set on a photo that has been seen.
    @Published var loupeShownID: String?
    /// To Edit as it was before each mark, per photo (and whether R had put it there), so ⌘Z puts it back with the mark.
    private var editBeforeMark: [String: [(edit: Bool, auto: Bool)]] = [:]
    /// Photos that R added to To Edit by itself: only those leave again when R is undone or cleared.
    private var autoEdit: Set<String> = []
    @Published var refit = 0                // bumped to lay the grid out again for the window as it is now
    @Published private(set) var cloud: [String: CloudState] = [:]    // per photo: its files' worst state
    @Published private(set) var syncSummary = SyncSummary()
    @Published private(set) var cloudRevision = 0
    private(set) var fileCloud: [URL: CloudState] = [:]
    private var cloudBusy = false
    /// Files just moved to the Trash, as the Trash copy's URL. In a cloud folder the removal reaches the server after
    /// the move; while the Trash copy still reads as uploading, it counts as one more pending upload in the title, so
    /// the title doesn't say "Uploaded" while Nextcloud is still working on the deletion.
    private var trashWatch: [URL: Date] = [:]
    /// A file can still read as uploaded for a moment right after the move: it counts as pending at least this long.
    nonisolated static let trashGrace: TimeInterval = 1.5
    /// A removal Nextcloud hasn't settled in this long is no longer shown (the title never hangs on it).
    nonisolated static let trashGiveUp: TimeInterval = 120
    @Published private(set) var sharpness: [String: Double] = [:] { didSet { layoutRevision &+= 1 } }
    @Published private(set) var hints: [String: Sharpness.Hint] = [:]
    private var measuring = Set<String>()
    /// Scores measured but not yet published: they are handed to the grid together, a few times a second, so a
    /// fast scroll through bursts doesn't relayout the grid for every frame measured.
    private var measured: [String: (whole: Double, subject: Double?)] = [:]
    /// Every frame's two scores; `sharpness` (what the grid reads) is derived per burst from them.
    private var wholeScores: [String: Double] = [:], subjectScores: [String: Double] = [:]
    private var flushScheduled = false
    /// The frames waiting to be measured, newest request last: a worker takes the newest first, so after a long fling the
    /// photos the grid stopped on come before the backlog behind it.
    private let scoreJobs = ScoreStack()
    /// Every frame asked for, and those whose JPEG could not be measured (for FUJI_CULL_SCORE_CHECK).
    private var requested = Set<String>(), unmeasurable = Set<String>()
    private let measureQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    @Published var filter: Filter = .all { didSet { layoutRevision &+= 1; keepSelectionVisible() } }
    /// Bursts drawn as stacks in the grid (All and Unmarked; Kept and To Remove list every frame).
    @Published var stackBursts = UserDefaults.standard.object(forKey: Stacks.enabledKey) as? Bool ?? true {
        didSet {
            layoutRevision &+= 1
            UserDefaults.standard.set(stackBursts, forKey: Stacks.enabledKey)
            keepSelectionVisible()
        }
    }
    /// What K keeps of a RAW+JPEG pair (Settings). A photo with one file is just kept.
    @Published var keepKind: KeepKind = KeepKind(rawValue: UserDefaults.standard.string(forKey: KeepKind.key) ?? "") ?? .both {
        didSet { UserDefaults.standard.set(keepKind.rawValue, forKey: KeepKind.key) }
    }
    /// K: keeps the selected photo as `keepKind` says. For a selection, each photo that has both files gets it;
    /// a lone file is kept as it is.
    func keep() {
        guard !trashBusy else { return }
        if bulk { markSelection(keepKind.mark, loneAs: .pick); return }
        guard let p = selected else { mark(.pick); return }
        mark(keepKind.mark(for: p))
    }

    /// The longest pause between two frames of one burst, in seconds.
    @Published var burstGap: Double = {
        let v = UserDefaults.standard.double(forKey: Stacks.gapKey)
        return Stacks.gapRange.contains(v) ? v : Stacks.defaultGap
    }() {
        didSet {
            UserDefaults.standard.set(burstGap, forKey: Stacks.gapKey)
            keepingCover { regroup() }
            keepSelectionVisible()
        }
    }
    /// The grid in sections by the day the photos were taken, as Photos' Days view.
    @Published var groupByDay = UserDefaults.standard.object(forKey: "groupByDay") as? Bool ?? true {
        didSet { layoutRevision &+= 1; UserDefaults.standard.set(groupByDay, forKey: "groupByDay") }
    }
    /// Open stacks, by burst key (the burst's first frame).
    @Published var openStacks: Set<String> = [] { didSet { layoutRevision &+= 1 } }
    private(set) var bursts: [[String]] = [] { didSet { layoutRevision &+= 1 } }
    private var burstOf: [String: [String]] = [:]
    /// Which way the grid runs in time; day sections, stacks and the loupe's order follow it.
    @Published var sortOrder = SortOrder(rawValue: UserDefaults.standard.string(forKey: "sortOrder") ?? "") ?? .newestFirst {
        didSet { layoutRevision &+= 1; UserDefaults.standard.set(sortOrder.rawValue, forKey: "sortOrder") }
    }

    /// Photos sorted in an earlier pass (see ReviewState); the rest are new.
    @Published private(set) var sortedIDs: Set<String> = [] { didSet { layoutRevision &+= 1 } }
    /// Photos to edit later (E): the To Edit view.
    @Published private(set) var toEdit: Set<String> = [] { didSet { layoutRevision &+= 1 } }
    private var reviewStore = ReviewStore.standard
    /// Set while the app picks a photo by itself (opening a folder, a filter), which isn't looking at it.
    private var autoSelecting = false
    @Published var newStyle = NewStyle(rawValue: UserDefaults.standard.string(forKey: "newStyle") ?? "") ?? .sections {
        didSet {
            layoutRevision &+= 1
            if Self.keepsSettings { UserDefaults.standard.set(newStyle.rawValue, forKey: "newStyle") }
            keepSelectionVisible()
        }
    }
    /// In "sections", whether the sorted photos are shown under the new ones or folded into their heading.
    @Published var showSorted = UserDefaults.standard.bool(forKey: "showSorted") {
        didSet {
            layoutRevision &+= 1
            if Self.keepsSettings { UserDefaults.standard.set(showSorted, forKey: "showSorted") }
            keepSelectionVisible()
        }
    }
    /// Snapshot runs share the installed app's settings: what they switch for a picture isn't kept.
    nonisolated static let keepsSettings = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] == nil
    /// The grid's width while the details panel is closed (see GridPane), kept across full screen.
    // Not @Published: it is written on every step of a window resize, and publishing it made the whole window (toolbar, status bar, panel) run its bodies again and lay out twice per step.
    var gridSettledWidth: CGFloat = 0
    @Published var status = ""
    /// The last arrow key was an auto-repeat (a key held down): the grid then follows the selection without animating
    /// each step, which would lag behind a fast run of them. Not published: only read when the selection changes.
    var arrowRepeating = false
    /// Where moving to the Trash is: one sheet that goes from checking, to the confirmation, to the progress of the
    /// move (or the explanation of a refusal). Checking and moving run off the main thread, so the window never freezes.
    @Published var trashStep: TrashStep?
    /// Kept for this run after the dialog closes, so the next Trash dialog warns before trying again.
    @Published var lastDenial: TrashDenial?
    @Published private(set) var canUndo = false
    var columns = 4

    private var session: Session?
    private var store = MarkStore.standard
    private var trasher: Trasher = SystemTrash()
    private var trashLog = TrashLog.standard
    /// The importer's waiting files as of the last listing, kept here so the grid never reads the session while a
    /// move runs on another thread.
    private var waiting: Uploading = .files([])
    private let stopFlag = StopFlag()
    /// Busy with the Trash on another thread: marks, undo and reloads wait (the session isn't shared).
    var trashBusy: Bool {
        switch trashStep {
        case .checking?, .moving?: return true
        default: return false
        }
    }
    /// The demo library is open: generated photos, their own marks, a pretend Trash and pretend upload states.
    @Published private(set) var isDemo = false
    private static let lastFolderKey = "lastFolder"
    /// The one model of the window, for the development benches and folders opened from outside.
    nonisolated(unsafe) static weak var current: CullModel?
    /// A folder opened from outside before the model was made (AppDelegate.application(_:open:)).
    nonisolated(unsafe) static var pendingFolder: URL?

    init() {
        KeptDates.shared.store = AppSupport.dir.appendingPathComponent("kept-dates.json")
        WriteRecovery.dir = AppSupport.dir.appendingPathComponent("write-recovery")
        _ = WriteRecovery.launched
        Task.detached(priority: .utility) { WriteRecovery.recover() }
        Self.current = self
        WidgetCounts.shared.follow(self)     // the desktop widget: see widget/README.md
        // `open -a "Fuji Keep" --args --demo` opens the demo library (generated photos, nothing real is touched).
        if CommandLine.arguments.contains("--demo") || ProcessInfo.processInfo.environment["FUJI_CULL_DEMO"] == "1" {
            DispatchQueue.main.async { self.openDemo() }
            return
        }
        // `Fuji Keep.app/Contents/MacOS/Fuji Keep FOLDER` opens FOLDER without remembering it (for trying it out).
        if CommandLine.arguments.count > 1, !CommandLine.arguments[1].hasPrefix("-") {
            open(URL(fileURLWithPath: CommandLine.arguments[1]), remember: false)
            return
        }
        if let f = Self.pendingFolder {
            Self.pendingFolder = nil
            open(f)
            return
        }
        // A snapshot run only ever looks at a folder it was given, never the last one or the real photo folder.
        if ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] != nil { return }
        let last = UserDefaults.standard.string(forKey: Self.lastFolderKey).map { URL(fileURLWithPath: $0) }
        if let f = [last, ImporterState.destination()].compactMap({ $0 })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            open(f)
        }
    }

    var visible: [Photo] {
        if let c = visibleCache, c.rev == layoutRevision { return c.value }
        let value: [Photo]
        switch filter {
        case .all: value = photos
        case .unmarked: value = photos.filter { marks[$0.id] == nil }
        case .picks: value = photos.filter { marks[$0.id]?.keeps == true }
        case .removing: value = photos.filter { marks[$0.id]?.removes == true }
        case .toEdit: value = photos.filter { toEdit.contains($0.id) }
        }
        visibleCache = (layoutRevision, value)
        return value
    }
    private var visibleCache: (rev: Int, value: [Photo])?
    private var countsCache: (rev: Int, value: [Filter: Int])?
    private var daysCache: (rev: Int, value: Int)?

    /// How many closed stacks the grid shows, for the footer.
    var stacksShown: Int {
        if let c = stacksCache, c.rev == layoutRevision { return c.value }
        let value = entries.reduce(0) { n, e in if case .stack = e { return n + 1 }; return n }
        stacksCache = (layoutRevision, value)
        return value
    }
    private var stacksCache: (rev: Int, value: Int)?

    /// How many days the shown photos were taken on, for the footer.
    var daysShown: Int {
        if let c = daysCache, c.rev == layoutRevision { return c.value }
        let cal = Calendar.current
        let value = Set(visible.map { cal.startOfDay(for: $0.date) }).count
        daysCache = (layoutRevision, value)
        return value
    }

    var selected: Photo? { selection.flatMap(photo) }

    /// What the grid shows: photos, closed stacks and the frames of open ones, part after part.
    var entries: [Stacks.Entry] {
        if let c = entriesCache, c.rev == layoutRevision { return c.value }
        let value = parts.flatMap(\.entries)
        entriesCache = (layoutRevision, value)
        return value
    }

    /// Whether the grid is split into new and sorted photos: only in All and Unmarked (Kept and To Remove are lists
    /// of what was decided), and only when there are both.
    private var splits: Bool { newStyle != .off && (filter == .all || filter == .unmarked) }

    /// The grid's parts: the new photos and the sorted ones, in the order of the chosen style, or one part.
    var parts: [GridPart] {
        if let c = partsCache, c.rev == layoutRevision { return c.value }
        let shown = visible.map(\.id)
        func entries(_ ids: [String]) -> [Stacks.Entry] {
            let e: [Stacks.Entry]
            if stackBursts, filter == .all || filter == .unmarked {
                e = Stacks.entries(shown: ids, bursts: bursts, open: openStacks, scores: sharpness)
            } else {
                e = ids.map { .photo($0) }
            }
            return sortOrder == .newestFirst ? Stacks.newestFirst(e) : e
        }
        let value: [GridPart]
        let new = shown.filter { !sortedIDs.contains($0) }, old = shown.filter { sortedIDs.contains($0) }
        if !splits || new.isEmpty || old.isEmpty {
            value = [GridPart(part: nil, entries: entries(shown), count: shown.count, folded: false)]
        } else if newStyle == .divider {
            // The line sits between the two, so the new photos are on the side time runs to: last when oldest first.
            let o = GridPart(part: .sorted, entries: entries(old), count: old.count, folded: false)
            let n = GridPart(part: .new, entries: entries(new), count: new.count, folded: false)
            value = sortOrder == .newestFirst ? [n, o] : [o, n]
        } else {
            value = [GridPart(part: .new, entries: entries(new), count: new.count, folded: false),
                     GridPart(part: .sorted, entries: showSorted ? entries(old) : [], count: old.count, folded: !showSorted)]
        }
        partsCache = (layoutRevision, value)
        return value
    }
    private var partsCache: (rev: Int, value: [GridPart])?

    /// What the parts are, for the grid to see when they change (the first listing's baseline, a style, a fold).
    var partsKey: String { parts.map { "\($0.part.map { "\($0)" } ?? "-"):\($0.count):\($0.folded)" }.joined(separator: ",") + ":" + sortOrder.rawValue }

    /// Every photo shown, in grid order, frame by frame: what the loupe steps through.
    var shownIDs: [String] {
        if let c = shownCache, c.rev == layoutRevision { return c.value }
        let value = parts.flatMap { $0.entries.flatMap(\.photos) }
        shownCache = (layoutRevision, value)
        return value
    }
    private var shownCache: (rev: Int, value: [String])?

    /// How far the new photos are gone through: decided on (marked, or on To Edit), of all new ones (whatever the filter).
    var sortProgress: (done: Int, total: Int) {
        if let c = progressCache, c.rev == layoutRevision { return c.value }
        let value = Review.progress(photos: photos.map(\.id), state: ReviewState(sorted: sortedIDs, toEdit: toEdit), marks: marks)
        progressCache = (layoutRevision, value)
        return value
    }
    private var progressCache: (rev: Int, value: (done: Int, total: Int))?

    /// The grid as laid out on screen for `columns` columns: days, rows, open stacks on rows of their own.
    var sections: [GridLayout.Section] { sections(cols: columns) }

    func sections(cols: Int) -> [GridLayout.Section] {
        if let c = sectionsCache, c.rev == layoutRevision, c.cols == cols { return c.value }
        let cal = Calendar.current
        var value: [GridLayout.Section] = []
        for part in parts {
            var secs: [GridLayout.Section]
            if part.folded {
                secs = [GridLayout.Section(id: "folded", day: nil, items: [], count: part.count)]
            } else if groupByDay {
                var day: [String: Date] = [:]
                for e in part.entries { let id = e.photos.first ?? e.id; day[id] = cal.startOfDay(for: photo(id)?.date ?? .distantPast) }
                let days = day
                secs = GridLayout.sections(part.entries, cols: cols) { e in days[e.photos.first ?? e.id] ?? .distantPast }
            } else {
                secs = GridLayout.sections(part.entries, cols: cols)
            }
            if let p = part.part {
                let prefix = p == .new ? "new:" : "sorted:"
                secs = secs.map { s in
                    var s = GridLayout.Section(id: prefix + s.id, day: s.day, items: s.items, count: s.count)
                    s.part = p
                    return s
                }
            }
            value += secs
        }
        sectionsCache = (layoutRevision, cols, value)
        return value
    }

    /// The photos the arrow keys step through: the grid's entries (a closed stack is one step), or in the loupe
    /// every photo shown, frame by frame, so a burst can be compared at 100%.
    var navigationIDs: [String] {
        if loupe { return shownIDs }
        if let c = navigationCache, c.rev == layoutRevision { return c.value }
        let value = entries.map(\.id)
        navigationCache = (layoutRevision, value)
        return value
    }
    private var navigationCache: (rev: Int, value: [String])?

    /// The grid entry the selection is in: itself, or the closed stack hiding it.
    var selectedEntry: Stacks.Entry? {
        guard let sel = selection else { return nil }
        if let c = selectedEntryCache, c.rev == layoutRevision, c.selection == sel { return c.value }
        let value = entries.first { $0.holds(sel) }
        selectedEntryCache = (layoutRevision, sel, value)
        return value
    }
    private var selectedEntryCache: (rev: Int, selection: String, value: Stacks.Entry?)?

    func photo(_ id: String) -> Photo? { index[id].map { photos[$0] } }

    func isUploading(_ p: Photo) -> Bool { p.members.contains { waiting.blocks($0) } }

    /// The four filters' counts, worked out together once per change (the bar, the footer, the toolbar and the menus
    /// all ask on every redraw).
    func count(_ f: Filter) -> Int {
        if let c = countsCache, c.rev == layoutRevision { return c.value[f] ?? 0 }
        var picks = 0, removing = 0
        for m in marks.values { if m.keeps { picks += 1 }; if m.removes { removing += 1 } }    // Keep JPEG only is in both
        let editing = photos.reduce(0) { $0 + (toEdit.contains($1.id) ? 1 : 0) }
        let value: [Filter: Int] = [.all: photos.count, .unmarked: photos.count - marks.count, .picks: picks, .removing: removing,
                                    .toEdit: editing]
        countsCache = (layoutRevision, value)
        return value[f] ?? 0
    }

    // MARK: Folder

    func chooseFolder() {
        guard !trashBusy else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder ?? ImporterState.destination()
        panel.prompt = "Cull"
        if panel.runModal() == .OK, let url = panel.url {
            FolderAccess.remember(url)
            open(url)
        }
    }

    func open(_ url: URL, remember: Bool = true) {
        guard !trashBusy else { return }
        if isDemo, !Demo.isDemo(url) { leaveDemoServices() }
        FolderAccess.begin(url)
        folder = url
        openStacks = []
        multi = []; anchor = nil
        session = Session(folder: url, saved: store.load(for: url))
        if remember { UserDefaults.standard.set(url.path, forKey: Self.lastFolderKey) }
        sortedIDs = []; toEdit = []
        reload()
        loadReview()
        selectStart()
    }

    /// Where a folder opens: on the first new photo nobody decided on yet, else the first photo.
    private func selectStart() {
        let ids = shownIDs
        let start = ids.first { !sortedIDs.contains($0) && marks[$0] == nil && !toEdit.contains($0) } ?? ids.first
        autoSelecting = true
        selection = start.flatMap { id in entries.first { $0.photos.contains(id) }?.id ?? id }
        autoSelecting = false
    }

    /// A click on a photo in the Next Up widget: show it, whatever the filter, inside its stack if it is in one.
    func openFromWidget(_ id: String) {
        guard photos.contains(where: { $0.id == id }), !trashBusy else { return }
        if filter != .all { filter = .all }
        selection = entries.first { $0.photos.contains(id) }?.id ?? id
    }

    // MARK: New and sorted

    private func loadReview() {
        guard let f = folder else { return }
        if let st = reviewStore.load(for: f) {
            sortedIDs = st.sorted; toEdit = st.toEdit
        } else {
            sortedIDs = Review.baseline(photos: photos, marks: marks, lastMove: Review.lastMove(in: trashLog, folder: f))
            saveReview()
        }
        if let s = session, adoptOrphanEdits(s) > 0 { syncMarks() }
    }

    /// To Edit is a flag on a kept photo. A photo on it with no mark (from before that rule, or a mark cleared because
    /// its files changed) gets Keep Both, which moves nothing; one marked Delete both comes off it. Returns how many
    /// photos were kept. Never sets a mark that removes a file, never clears a mark.
    @discardableResult
    private func adoptOrphanEdits(_ s: Session) -> Int {
        guard !toEdit.isEmpty else { return 0 }
        let kept = s.adoptKeeps(toEdit.filter { s.marks[$0] == nil }.sorted())
        let deleted = toEdit.filter { s.marks[$0] == .reject }
        if !deleted.isEmpty { toEdit.subtract(deleted); autoEdit.subtract(deleted); saveReview() }
        return kept.count
    }

    private func saveReview() {
        guard let f = folder else { return }
        ReviewSaver.shared.save(ReviewState(sorted: sortedIDs, toEdit: toEdit), for: f, in: reviewStore)
    }

    /// E: sets the selected photo aside to edit, or takes it off. To Edit is a flag on a kept photo: on a photo with
    /// no mark, E keeps it (Keep Both) as well, and ⌘Z takes both back; Delete both can't be edited.
    func toggleEdit() {
        if bulk { editSelection(); return }
        guard let sel = selection, let p = photo(sel), !trashBusy, let s = session else { return }
        if marks[sel] == .reject {
            status = "\(p.stem) is marked \(Mark.reject.label(for: p)), so it can't be edited. Press U to clear the mark first."
            NSSound.beep()
            return
        }
        autoEdit.remove(sel)      // yours now: a later R / U leaves it alone
        if toEdit.contains(sel) {
            toEdit.remove(sel)
            status = "\(p.stem) taken off To Edit."
        } else {
            var kept = ""
            if marks[sel] == nil, s.setMark(.pick, for: sel) {
                editBeforeMark[sel, default: []].append((false, false))     // one per undo step
                syncMarks()
                kept = " and kept"
            }
            toEdit.insert(sel)
            status = "\(p.stem) added to To Edit\(kept) (\(count(.toEdit)) in To Edit, ⌘5)."
        }
        saveReview()
        if filter == .toEdit || filter == .unmarked { keepSelectionVisible() }
    }

    /// The photos to edit, and how many of them have an edit file next to them already.
    /// Worked out once per change, as the toolbar asks on every redraw (it went through every photo each time).
    var editProgress: (done: Int, total: Int) {
        if let c = editCache, c.rev == layoutRevision { return c.value }
        let queued = photos.filter { toEdit.contains($0.id) }
        let value = (queued.filter(Review.isEdited).count, queued.count)
        editCache = (layoutRevision, value)
        return value
    }
    private var editCache: (rev: Int, value: (done: Int, total: Int))?

    /// Mark All as Sorted: every photo here joins the sorted ones; the next new photos are the next card's.
    func markAllSorted() {
        sortedIDs = Set(photos.map(\.id))
        saveReview()
        keepSelectionVisible()
        status = "Everything here is sorted. Photos imported from now on show as new."
    }

    /// Mark All as New: start sorting this folder from the beginning.
    func markAllNew() {
        sortedIDs = []
        saveReview()
        keepSelectionVisible()
        status = "Every photo here is new again."
    }

    /// The end of a pass (a finished move to the Trash): what was decided on (marked, or put on To Edit) is sorted now.
    private func finishPass(marked: Set<String>) {
        let st = Review.finish(ReviewState(sorted: sortedIDs, toEdit: toEdit), photos: photos.map(\.id), marked: marked)
        sortedIDs = st.sorted; toEdit = st.toEdit
        saveReview()
    }

    /// Re-lists the folder (new imports, files changed in Finder) and the importer's waiting uploads.
    func reload() {
        guard let s = session, !trashBusy else { return }
        do {
            try s.reload()
            describeReload(s)
        } catch {
            status = "Can't read \(s.folder.lastPathComponent): \(error.localizedDescription)"
        }
        sync()
        keepSelectionVisible()
        refreshCloud()
    }

    /// What a fresh listing changed that the person should know, in the status line.
    private func describeReload(_ s: Session) {
        if case .unknown(let why) = s.uploading { status = "Nothing can be moved to the Trash: \(why)." }
        if !s.clearedAsChanged.isEmpty {
            let n = s.clearedAsChanged.count
            status = "\(n) mark\(n == 1 ? "" : "s") cleared: the files changed since they were marked ("
                + s.clearedAsChanged.sorted().prefix(3).joined(separator: ", ") + (n > 3 ? ", …" : "") + ")."
        }
    }

    /// Asks the File Provider (Nextcloud) for each file's upload state: metadata only, nothing is downloaded. The
    /// same state Finder's cloud icons and the importer use.
    func refreshCloud() {
        guard !cloudBusy, !photos.isEmpty else { return }
        cloudBusy = true
        let items = photos.map { ($0.id, $0.members) }
        let watch = trashWatch
        let drive = folder.flatMap { CloudDrive.name($0.path) } ?? "Nextcloud"
        Task.detached(priority: .utility) {
            var files: [URL: CloudState] = [:], perPhoto: [String: CloudState] = [:]
            for (id, urls) in items {
                let states = urls.map { CullModel.cloudState($0) }
                for (u, st) in zip(urls, states) { files[u] = st }
                perPhoto[id] = SyncSummary.worst(states)
            }
            var removing: [URL: CloudState] = [:], settled: [URL] = []
            let now = Date()
            for (u, since) in watch {
                let st = CullModel.cloudState(u), age = now.timeIntervalSince(since)
                // Only a Trash copy in the cloud folder is followed; one that left, was emptied, or is local isn't.
                if age > CullModel.trashGiveUp || !(st.isPending || st.isError || (st == .uploaded && age < CullModel.trashGrace)) {
                    settled.append(u)
                } else {
                    removing[u] = st == .uploaded ? .uploading : st
                }
            }
            var summary = SelfSnapshot.syncOverride ?? SyncSummary(Array(files.values) + Array(removing.values))
            summary.drive = drive
            let byFile = files, byPhoto = perPhoto      // constants for the main actor (Swift 6 capture rule)
            let done = settled, stillWatching = !removing.isEmpty
            await MainActor.run {
                self.cloudBusy = false
                for u in done { self.trashWatch[u] = nil }
                if stillWatching {      // check again soon, the 15 s timer would show the end late
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.refreshCloud() }
                }
                self.fileCloud = byFile
                if self.cloud != byPhoto { self.cloud = byPhoto }
                if self.syncSummary != summary { self.syncSummary = summary }
                self.cloudRevision += 1
            }
        }
    }

    nonisolated static func cloudState(_ url: URL) -> CloudState {
        if let pretend = Demo.cloudState(url) { return pretend }
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                                         .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let v = try? url.resourceValues(forKeys: keys) else { return .error("can't read its state") }
        if v.isUbiquitousItem != true { return .local }
        if let e = v.ubiquitousItemUploadingError { return .error(e.localizedDescription) }
        if v.ubiquitousItemIsUploaded == true { return .uploaded }
        return v.ubiquitousItemIsUploading == true ? .uploading : .waiting
    }

    /// Takes the session's photos and marks after a listing, a move or an undo, and saves the marks.
    private func sync() {
        guard let s = session else { return }
        _ = adoptOrphanEdits(s)
        keepingCover {
            photos = s.photos
            marks = s.marks
            regroup()
        }
        waiting = s.uploading
        canUndo = s.canUndo || (editIsLatest && !editUndo.isEmpty)
        saveMarks()
    }

    /// After a mark only: the photos and bursts are as they were, so only the marks are taken (re-listing the photos
    /// and regrouping the bursts on every key press is what made marking slow in a big folder).
    private func syncMarks() {
        guard let s = session else { return }
        keepingCover { marks = s.marks }
        editIsLatest = false        // a mark since: ⌘Z takes that back first
        if draftUndo { draftUndo = false }
        canUndo = s.canUndo
        saveMarks()
    }

    /// Marks are saved on every change, on a queue of their own: the file holds every folder's marks and is
    /// rewritten whole. The last state always wins; quitting waits for it (AppDelegate).
    private func saveMarks() {
        guard let s = session, let f = folder else { return }
        MarkSaver.shared.save(s.saved, for: f, in: store) { [weak self] error in
            self?.status = "Marks couldn't be saved: \(error.localizedDescription)"
        }
    }

    // MARK: Navigation

    private func keepSelectionVisible() {
        normalizeMulti()
        if let sel = selection, shownIDs.contains(sel) { revealSelection(); return }
        autoSelecting = true
        selection = navigationIDs.first
        autoSelecting = false
    }

    /// Up and down in the grid: the photo in the same column of the row above or below, as laid out on screen
    /// (rows end where a day or an open stack does). In the loupe, the previous or next photo.
    func moveRow(_ by: Int) {
        if loupe { move(by); return }
        multi = []; anchor = nil      // a plain arrow selects one photo again, as in the Finder
        if let next = step(by, rows: true) { selection = next }
    }

    /// Home and End: the first or the last photo shown.
    func jump(toStart: Bool) {
        multi = []; anchor = nil
        if let id = toStart ? navigationIDs.first : navigationIDs.last { selection = id }
    }

    func move(_ delta: Int) {
        multi = []; anchor = nil
        if let next = step(delta, rows: false) { selection = next }
    }

    /// The entry an arrow leads to from the selection: along the grid's order, or a row up or down as laid out.
    private func step(_ by: Int, rows: Bool) -> String? {
        if rows, !loupe, let id = selectedEntry?.id ?? selection {
            return GridLayout.step(from: id, rows: GridLayout.rows(sections), by: by)
        }
        let v = navigationIDs
        guard !v.isEmpty else { return nil }
        let i = selection.flatMap { id in v.firstIndex(of: id) } ?? 0
        return v[max(0, min(v.count - 1, i + by))]
    }

    // MARK: Selecting several

    /// Several entries are selected and the grid is showing: marks, E and the context menu act on all of them.
    var bulk: Bool { multi.count > 1 && !loupe }

    /// Whether the grid draws this entry as selected.
    func isSelected(_ id: String) -> Bool { selection == id || multi.contains(id) }

    /// The selected entries: the multiple selection, or the one in focus.
    private var selectedEntryIDs: Set<String> {
        if !multi.isEmpty { return multi }
        return (selectedEntry?.id ?? selection).map { [$0] } ?? []
    }

    /// The photos the selection stands for, in grid order, a closed stack's frames included.
    var selectedPhotoIDs: [String] {
        if let c = selectedPhotosCache, c.rev == layoutRevision, c.multi == multiRevision { return c.value }
        let value = Bulk.photos(selected: multi, entries: entries)
        selectedPhotosCache = (layoutRevision, multiRevision, value)
        return value
    }
    private var selectedPhotosCache: (rev: Int, multi: Int, value: [String])?

    /// A click on a tile, as in the Finder: alone it selects that photo; ⌘ adds it to the selection or takes it out;
    /// Shift selects everything from where the selection started to it.
    func click(_ id: String) {
        guard !marqueeActive else { return }      // the end of a drag over the grid, not a click
        arrowRepeating = false
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            var set = selectedEntryIDs
            if set.contains(id) {
                set.remove(id)
                if set.isEmpty { return }           // the last selected photo stays selected
                if selection == id { selection = navigationIDs.first(where: set.contains) }
            } else {
                set.insert(id)
                selection = id
            }
            anchor = id
            setMulti(set)
        } else if mods.contains(.shift), let from = anchor ?? selectedEntry?.id ?? selection {
            anchor = from
            selection = id
            setMulti(Set(Bulk.range(from: from, to: id, in: navigationIDs)))
        } else {
            multi = []; anchor = nil
            selection = id
        }
    }

    /// A drag out of the grid started on tile `id`: an unselected tile is selected first (alone), as in the Finder;
    /// a tile of the selection takes the whole selection along. The files to carry (see Bulk.dragFiles).
    func dragOutFiles(from id: String, preferRaw: Bool) -> [URL] {
        guard !loupe, !marqueeActive else { return [] }
        if !isSelected(id) { multi = []; anchor = nil; selection = id }
        let sel: Set<String> = multi.isEmpty ? [id] : multi
        return Bulk.dragFiles(selected: sel, entries: entries, preferRaw: preferRaw, photo: photo)
    }

    /// A click on empty space in the grid deselects everything, as clicking away does in the Finder (arrow keys then
    /// start from the first photo). With ⌘ or Shift the selection is left alone.
    func clickEmpty() {
        guard !marqueeActive, !loupe, !multi.isEmpty || selection != nil else { return }
        guard NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) else { return }
        deselectAll()
        selection = nil
    }

    /// Shift-arrows: the selection grows (or shrinks) from where it started to the photo the arrow leads to.
    func extend(_ by: Int, rows: Bool) {
        guard !loupe else { if rows { moveRow(by) } else { move(by) }; return }
        guard let from = anchor ?? selectedEntry?.id ?? selection, let next = step(by, rows: rows) else { return }
        anchor = from
        selection = next
        setMulti(Set(Bulk.range(from: from, to: next, in: navigationIDs)))
    }

    /// ⌘A: every photo the grid shows (closed stacks with all their frames).
    func selectAll() {
        guard !loupe, !trashBusy else { return }
        let ids = navigationIDs
        guard !ids.isEmpty else { return }
        if selection.map({ !ids.contains($0) }) ?? true { selection = ids.first }
        anchor = selection
        setMulti(Set(ids))
    }

    /// ⌥⌘A or Esc: back to the one photo in focus.
    func deselectAll() {
        multi = []; anchor = nil
    }

    /// A drag over the grid: `hit` are the tiles under the rectangle, `base` what was selected before (kept when the
    /// drag started with ⌘ or Shift).
    func selectByMarquee(base: Set<String>, hit: [String]) {
        let set = base.union(hit)
        guard !set.isEmpty else { if !multi.isEmpty { multi = [] }; return }
        if selection.map({ !set.contains($0) }) ?? true {
            selection = navigationIDs.first(where: set.contains)
        }
        anchor = selection
        setMulti(set)
    }

    /// What is selected when a drag over the grid starts with ⌘ or Shift held.
    var selectionForMarquee: Set<String> { selectedEntryIDs }

    private func setMulti(_ set: Set<String>) {
        let value = set.count > 1 ? set : []
        if multi != value { multi = value }
        if set.count == 1, let only = set.first, selection != only { selection = only }
    }

    /// The selection after the grid changed (a filter, a stack opened or closed, a cover that changed, a mark that
    /// took photos out of the filter): only entries still shown, each by its id as it is now.
    private func normalizeMulti() {
        guard !multi.isEmpty else { return }
        let set = Bulk.normalized(multi, entries: entries)
        let value = set.count > 1 ? set : []
        if value != multi { multi = value }
        // The photo in focus stays one of the selected ones, so what looks selected is what gets marked.
        if !multi.isEmpty, selection.map({ !multi.contains($0) }) ?? true {
            selection = navigationIDs.first(where: multi.contains)
        } else if set.count == 1, let only = set.first, selection != only {
            selection = only
        }
    }

    /// "14 of 1,500 selected · 9 in closed stacks", for the footer while several photos are selected.
    var selectionLine: String? {
        guard bulk else { return nil }
        let n = selectedPhotoIDs.count
        var line = "\(n.formatted()) of \(visible.count.formatted()) selected"
        let hidden = Bulk.hidden(selected: multi, entries: entries)
        if hidden.frames > 0 { line += " · \(hidden.frames.formatted()) in closed stacks" }
        return line
    }

    // MARK: Stacks

    private func regroup() {
        bursts = Sharpness.bursts(photos, gap: burstGap)
        burstOf = [:]
        for b in bursts { for id in b { burstOf[id] = b } }
        sharpness = Sharpness.effective(whole: wholeScores, subject: subjectScores, bursts: bursts)
        hints = Sharpness.hints(bursts: bursts, scores: sharpness)
    }

    /// Keeps the selection on a closed stack's cover when the cover changes (the frames got measured, a frame was
    /// marked out of the filter): the selected photo is always one on screen.
    private func keepingCover(_ change: () -> Void) {
        let before = loupe ? nil : selectedEntry
        change()
        normalizeMulti()
        guard case .stack(let old, _, let key)? = before, old == selection,
              case .stack(let new, _, let k)? = selectedEntry, k == key, new != old else { return }
        selection = new
    }

    /// In the grid, the selected photo is on screen: a frame inside a closed stack (after the loupe, or a filter)
    /// opens its stack.
    private func revealSelection() {
        guard !loupe, let sel = selection, case .stack(let cover, _, let key)? = selectedEntry, cover != sel else { return }
        openStacks.insert(key)
    }

    /// The shown frames of the burst `id` is in, when it is in one of two or more: the loupe's strip.
    func burstFrames(of id: String) -> [String]? {
        guard let b = burstOf[id], b.count >= 2 else { return nil }
        let shown = Set(shownIDs)
        let frames = b.filter { shown.contains($0) }
        return frames.count >= 2 ? frames : nil
    }

    /// Where the selection is among the photos shown: "214 of 1,500".
    var position: (index: Int, total: Int)? {
        guard let sel = selection else { return nil }
        let ids = shownIDs
        return ids.firstIndex(of: sel).map { ($0 + 1, ids.count) }
    }

    /// Opens the selected stack, or closes the stack the selected frame is in (S).
    func toggleStack() {
        guard !loupe, let entry = selectedEntry else { return }
        switch entry {
        case .photo(let id):
            status = "\(photo(id)?.stem ?? id) isn't part of a burst."
            NSSound.beep()
        case .stack(let cover, let frames, let key):
            openStacks.insert(key)
            selection = cover
            status = "Burst of \(frames.count) open: marks go on one frame at a time. S closes it."
        case .frame(_, _, _, let key):
            openStacks.remove(key)
            if case .stack(let cover, let frames, _)? = selectedEntry {
                selection = cover
                status = "Burst of \(frames.count) closed" + Self.summaryText(Stacks.summary(frames: frames, cover: cover, marks: marks))
                stackStatus = status
            }
        }
    }

    func toggleStack(_ key: String) {
        guard let e = entries.first(where: {
            if case .stack(_, _, let k) = $0 { return k == key }
            if case .frame(_, _, _, let k) = $0 { return k == key }
            return false
        }) else { return }
        selection = e.id
        toggleStack()
    }

    func openAllStacks(_ open: Bool) {
        openStacks = open ? Set(bursts.filter { $0.count >= 2 }.map(Stacks.key)) : []
        keepingCover {}
        if !open, case .stack(let cover, _, _)? = selectedEntry { selection = cover }
    }

    /// The footer line for a selected closed stack: how many frames it holds, and how many of the others are marked.
    private func describeStack() {
        guard !loupe, let sel = selection, case .stack(let cover, let frames, _)? = selectedEntry, cover == sel else { return }
        let sharpest = hints[cover] == .sharpest ? ", the sharpest one on top" : ""
        status = "Burst of \(frames.count) frames\(sharpest)"
            + Self.summaryText(Stacks.summary(frames: frames, cover: cover, marks: marks)) + ". S opens it."
        stackStatus = status
    }

    static func summaryText(_ s: Stacks.Summary) -> String {
        var parts: [String] = []
        if s.removing > 0 { parts.append("\(s.removing) other\(s.removing == 1 ? "" : "s") marked for removal") }
        if s.picks > 0 { parts.append("\(s.picks) other\(s.picks == 1 ? "" : "s") kept") }
        return parts.isEmpty ? "" : "; " + parts.joined(separator: ", ")
    }

    // MARK: Loupe

    func toggleZoom(at point: CGPoint? = nil) {
        if let point, !actualSize { zoomCenter = point }
        actualSize.toggle()
    }

    func toggleRAW() {
        guard let p = selected, p.raw != nil else { status = "No RAW for this photo."; return }
        showRAW.toggle()
    }

    func zoomToFocus() {
        guard let f = focusPoint else { zoomToSharpest(); return }
        status = "Focus point recorded by the camera"; focusStatus = status
        zoomCenter = f.center
        actualSize = true
        recenter += 1
    }

    /// For photos without a recorded focus point (other makes, edited or converted JPEGs): zoom to where the picture
    /// is sharpest instead, and say so.
    private func zoomToSharpest() {
        guard let p = selected, let jpeg = p.jpeg else {
            status = "No focus point recorded, and no JPEG to look for the sharpest area in."; focusStatus = status
            NSSound.beep()
            return
        }
        let id = p.id
        Task {
            let spot = await Task.detached(priority: .userInitiated) { FullImages.sharpestSpot(jpeg) }.value
            guard selection == id else { return }
            guard let spot else { status = "No focus point recorded, and no sharp area found."; focusStatus = status; return }
            zoomCenter = spot
            actualSize = true
            recenter += 1
            status = "This photo has no recorded focus point (not every camera saves one): showing its sharpest area instead."; focusStatus = status
        }
    }

    /// Measures sharpness for this photo and the rest of its burst (hints compare frames within a burst). Reads
    /// the JPEGs only, which the grid reads anyway.
    /// Only frames of a burst are measured: the scores are only ever compared within a burst (hints, the cover,
    /// the loupe's relative figure), and each one decodes the JPEG at 1600 px.
    func requestSharpness(_ p: Photo) {
        guard let burst = burstOf[p.id], burst.count >= 2 else { return }
        for id in burst where wholeScores[id] == nil && measured[id] == nil && !measuring.contains(id) {
            guard let url = photo(id)?.jpeg else { continue }
            measuring.insert(id); requested.insert(id)
            scoreJobs.push(id, url, photo(id)?.raw)
            measureQueue.addOperation { [weak self] in
                // The decoding takes the cores the scrolling needs: it waits for the grid to be still.
                while ScrubState.isScrolling { Thread.sleep(forTimeInterval: 0.1) }
                guard let job = self?.scoreJobs.pop() else { return }
                let v = FullImages.sharpness(job.url, raw: job.raw)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.measuring.remove(job.id)
                    if let v { self.measured[job.id] = v; self.scheduleFlush() } else { self.unmeasurable.insert(job.id) }
                }
            }
        }
    }

    /// For FUJI_CULL_SCORE_CHECK: the frames asked for, how many have a score, how many could not be measured, and what is
    /// still pending.
    func scoreCounts() -> (requested: Int, scored: Int, unmeasurable: Int, measuring: Int, unflushed: Int) {
        (requested.count, requested.filter { wholeScores[$0] != nil }.count, unmeasurable.count, measuring.count, measured.count)
    }

    /// Whether scores are still being measured or waiting to be handed to the grid (the resize benchmark waits it out).
    var isMeasuring: Bool { !measuring.isEmpty || !measured.isEmpty || flushScheduled }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            // Not while the window is being dragged or the grid is scrolling: the grid redrawing for scores made it slower still. Next turn.
            if NSApp.windows.contains(where: \.inLiveResize) || ScrubState.isScrolling { self.scheduleFlush(); return }
            let batch = self.measured
            self.measured = [:]
            guard !batch.isEmpty else { return }
            self.keepingCover {
                for (id, v) in batch {
                    self.wholeScores[id] = v.whole
                    self.subjectScores[id] = v.subject
                }
                self.sharpness = Sharpness.effective(whole: self.wholeScores, subject: self.subjectScores, bursts: self.bursts)
                self.updateHints()
            }
        }
    }

    private func updateHints() { hints = Sharpness.hints(bursts: bursts, scores: sharpness) }

    /// The score as a share of the best in its burst, for the loupe.
    func relativeSharpness(_ p: Photo) -> Int? {
        guard let v = sharpness[p.id], let burst = burstOf[p.id],
              burst.count >= 2, let best = burst.compactMap({ sharpness[$0] }).max(), best > 0 else { return nil }
        return Int((v / best * 100).rounded())
    }

    /// Decodes the photos either side of the loupe, so moving through a burst at 100% doesn't wait.
    func prefetchNeighbours() {
        let v = visible
        guard let i = selection.flatMap({ id in v.firstIndex { $0.id == id } }) else { return }
        for j in [i + 1, i - 1] where v.indices.contains(j) {
            if let url = v[j].jpeg { Task.detached(priority: .utility) { _ = await FullImages.shared.jpeg(url) } }
        }
    }

    // MARK: Turning and naming the camera (written into the JPEG's tags)

    /// Bumped after tags were rewritten, for what is shown from the files.
    @Published private(set) var editRevision = 0
    @Published private(set) var editBusy = false
    /// One file's rewritten tags: what it had before, and which of them were touched, to put back with ⌘Z.
    private struct TagEdit { let id: String, url: URL, before: ExifTags, touched: Set<PhotoProperty>, turned: Bool }
    /// What to write into one photo's file.
    private struct TagPlan: Sendable {
        var orientation: Int?
        var set: [PhotoProperty: PropertyValue] = [:]
        var remove: Set<PhotoProperty> = []
    }
    /// What each turn or save changed, newest last.
    private var editUndo: [[TagEdit]] = []
    /// The last thing done was such a command, so ⌘Z takes it back (any mark since makes ⌘Z undo the mark first).
    private var editIsLatest = false

    /// Property changes typed in the Details panel and not saved yet.
    let drafts = DetailDrafts()
    /// The keyboard is in the Details panel: ⌘Z, ⌘A, ⌘⌫ and the Edit menu act on its text.
    @Published var textEditing = false
    /// The last thing done was a change in the Details panel that isn't saved yet, so ⌘Z takes that back.
    @Published var draftUndo = false
    /// Bumped to hand the keyboard back to the photos, and to leave the field being edited.
    @Published var focusPhotos = 0
    @Published var endEditing = 0

    /// The photos a turn or a property edit goes on: the whole selection, or the photo in focus.
    var adjustTargets: [String] { bulk ? selectedPhotoIDs : (selected.map { [$0.id] } ?? []) }

    func turn(clockwise q: Int) {
        runEdit(adjustTargets, done: q > 0 ? "turned right" : "turned left") { tags in
            TagPlan(orientation: Orientation.turned(tags.orientation ?? 1, clockwise: q))
        }
    }

    /// Save in the Details panel: every change of the draft in one write per file, and one ⌘Z for all of it.
    func saveDetails(_ draft: PropertyDraft, recorded: SharedProperties) {
        guard !editBusy, !trashBusy, let edit = draft.edit(from: recorded), !(edit.set.isEmpty && edit.remove.isEmpty) else { return }
        drafts.began(draft)
        draftUndo = false
        rememberNames(edit.set, recorded: recorded)
        runEdit(draft.ids, done: "saved", draft: draft) { tags in
            // A photo that has it all already isn't written, or uploaded, again.
            let set = edit.set.filter { !$0.value.matches(tags.values[$0.key]) }
            let remove = edit.remove.filter { tags.values[$0] != nil }
            return set.isEmpty && remove.isEmpty ? nil : TagPlan(set: set, remove: remove)
        }
    }

    /// Names that were typed are offered next time, a camera by its whole name.
    private func rememberNames(_ set: [PhotoProperty: PropertyValue], recorded: SharedProperties) {
        func text(_ p: PhotoProperty) -> String { set[p].map(p.display) ?? recorded.text(p) }
        if set[.model] != nil {
            let (make, model) = (text(.make), text(.model))
            CameraList.standard.remember(make.isEmpty || model.lowercased().hasPrefix(make.lowercased()) ? model : "\(make) \(model)")
        }
        if set[.lens] != nil { CameraList.lenses.remember(text(.lens)) }
    }

    /// Edit ▸ Undo: the text being typed, then the change made in the Details panel, then marks and saved changes.
    func undoCommand() {
        if textEditing, TextEditing.canUndo { TextEditing.send("undo:"); return }
        guard draftUndo else { if !textEditing { undo() }; return }
        endEditing &+= 1
        // After the field has let go, or its text would be put back.
        DispatchQueue.main.async { self.drafts.undo(); self.draftUndo = self.drafts.canUndo }
    }

    /// Selects the photos a draft is for, so the panel shows it.
    func show(_ draft: PropertyDraft) {
        let there = draft.ids.filter { photo($0) != nil }
        guard let first = there.first else { return }
        if there.count > 1 { loupe = false }
        selection = first
        setMulti(Set(there))
    }

    /// Snapshot runs only: the selected photo turned right and named, in one write.
    func snapshotEdit() {
        runEdit(adjustTargets, done: "turned right, camera set to Kodak Charmera") { tags in
            TagPlan(orientation: Orientation.turned(tags.orientation ?? 1, clockwise: 1),
                    set: tags.hasCamera ? [:] : [.make: .text("Kodak"), .model: .text("Charmera"), .aperture: .number(2.8),
                                                 .iso: .number(400), .taken: .date("2026:12:24 16:02:11"),
                                                 .coordinates: .coordinates(latitude: 35.3606, longitude: 138.7274)])
        }
    }

    /// Rewrites the tags of each target's JPEG (never a RAW) off the main thread, one by one. A file is only touched
    /// when it is fully uploaded and on this Mac and the importer isn't waiting on it, as for the Trash: an edit
    /// mid-upload would be uploaded half done, and the importer matches uploads to the card by checksum.
    private func runEdit(_ ids: [String], done verb: String, draft: PropertyDraft? = nil, plan: @escaping @Sendable (ExifTags) -> TagPlan?) {
        let targets = ids.compactMap { photo($0) }
        guard !trashBusy, !editBusy, let s = session, !targets.isEmpty else {
            if let draft { drafts.ended(draft, problem: "Fuji Keep is busy. Try again in a moment.") }
            return
        }
        editBusy = true
        status = "Writing…"
        let importerHome = s.importerDirectory
        Task.detached(priority: .userInitiated) { [weak self] in
            var written: [TagEdit] = []
            var rawOnly = 0, notReady = 0, unchanged = 0
            var failed: [String] = []
            for p in targets {
                guard let url = p.jpeg else { rawOnly += 1; continue }
                let state = CullModel.cloudState(url)
                // The importer's list is read again for each photo: a card can be put in while a batch is being written.
                guard mayRewrite(state, onThisMac: FullImages.isLocal(url), importerWaiting: ImporterState.uploading(home: importerHome).blocks(url),
                                 editedHere: EditGenerations.shared.edited(url)) else { notReady += 1; continue }
                guard let tags = ExifTags.read(url) else { failed.append("\(p.stem): can't read it"); continue }
                guard let t = plan(tags) else { unchanged += 1; continue }
                do {
                    let before = try ExifTags.write(url, orientation: t.orientation, set: t.set, remove: t.remove)
                    EditGenerations.shared.bump(url)
                    written.append(TagEdit(id: p.id, url: url, before: before, touched: Set(t.set.keys).union(t.remove), turned: t.orientation != nil))
                } catch { failed.append("\(p.stem): \(error.localizedDescription)") }
            }
            let (w, r, n, u, f) = (written, rawOnly, notReady, unchanged, failed)
            await MainActor.run { self?.finishEdit(verb, draft: draft, written: w, rawOnly: r, notReady: n, unchanged: u, failed: f) }
        }
    }

    private func finishEdit(_ verb: String, draft: PropertyDraft?, written: [TagEdit],
                            rawOnly: Int, notReady: Int, unchanged: Int, failed: [String]) {
        editBusy = false
        if !written.isEmpty {
            session?.adoptEdited(written.map(\.id))
            editUndo.append(written)
            editIsLatest = true
            canUndo = true
            EditSignal.shared.revision &+= 1
            reload()
            // Nextcloud may give the file the time of the upload some seconds later: read the folder again, which puts
            // the kept date back before the marks are compared with the files.
            for delay in [6.0, 25.0, 90.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.editBusy else { return }
                    self.reload()
                }
            }
        }
        var parts: [String] = [], problems: [String] = []
        if !written.isEmpty {
            parts.append(written.count == 1 ? "\(photo(written[0].id)?.stem ?? "Photo") \(verb)." : "\(written.count) photos \(verb).")
        }
        if notReady > 0 {
            let one = notReady == 1 && draft?.ids.count ?? 1 == 1
            problems.append(one ? "Not changed yet: this photo is still syncing. Try again in a moment." : "\(notReady) not changed yet: still syncing. Try again in a moment.")
        }
        if let f = failed.first { problems.append("Not changed, " + f + (failed.count > 1 ? " (and \(failed.count - 1) more)." : ".")) }
        parts += problems
        if rawOnly > 0 { parts.append("\(rawOnly) RAW only: nothing to write to.") }
        if unchanged > 0, draft != nil, written.isEmpty { parts.append("Already saved.") }
        status = parts.isEmpty ? "Nothing to change." : parts.joined(separator: " ")
        if !failed.isEmpty { NSSound.beep() }
        // What couldn't be written stays in the panel, to save again.
        if let draft { drafts.ended(draft, problem: problems.isEmpty ? nil : problems.joined(separator: " ")) }
        editRevision &+= 1        // last: the panel reads the files again and then lets go of the saved draft
    }

    /// ⌘Z for a turn or a save: puts the tags back the way the files had them.
    private func undoEdit() {
        guard !editBusy, let s = session, let step = editUndo.popLast() else { return }
        editBusy = true
        status = "Undoing…"
        let importerHome = s.importerDirectory
        Task.detached(priority: .userInitiated) { [weak self] in
            var restored: [String] = [], left: [TagEdit] = []
            for e in step {
                // The same rule as for the edit itself (a photo Fuji Keep rewrote may be rewritten while that is uploading).
                let state = CullModel.cloudState(e.url)
                guard mayRewrite(state, onThisMac: FullImages.isLocal(e.url), importerWaiting: ImporterState.uploading(home: importerHome).blocks(e.url),
                                 editedHere: true) else { left.append(e); continue }
                do {
                    try ExifTags.restore(e.url, to: e.before, touched: e.touched, turned: e.turned)
                    EditGenerations.shared.bump(e.url)
                    restored.append(e.id)
                } catch { left.append(e) }
            }
            let (r, l) = (restored, left)
            await MainActor.run {
                guard let self else { return }
                self.editBusy = false
                if !l.isEmpty { self.editUndo.append(l) }      // ⌘Z again tries these again
                if !r.isEmpty {
                    self.session?.adoptEdited(r)
                    self.editRevision &+= 1
                    EditSignal.shared.revision &+= 1
                    self.reload()
                }
                self.editIsLatest = !self.editUndo.isEmpty
                self.canUndo = self.editIsLatest || (self.session?.canUndo ?? false)
                self.status = l.isEmpty ? "Undone: \(r.count == 1 ? "1 photo" : "\(r.count) photos") back as they were."
                    : r.isEmpty ? "Not undone yet: still syncing. Press ⌘Z again in a moment."
                    : "\(r.count) undone, \(l.count) still syncing. Press ⌘Z again for the rest."
            }
        }
    }

    // MARK: Marks

    func mark(_ m: Mark?) {
        guard !trashBusy else { return }
        if bulk { markSelection(m); return }
        revealSelection()       // never mark a frame that isn't on screen
        guard let s = session, let p = selected else { return }
        // In full screen the picture lags the selection while a photo loads: no marking a photo that hasn't appeared.
        if loupe, loupeShownID != p.id {
            status = "\(p.stem) is still loading. Mark it once you can see it."
            NSSound.beep()
            return
        }
        var others = 0
        if !loupe, case .stack(let cover, let frames, _)? = selectedEntry, cover == p.id { others = frames.count - 1 }
        let previousMark = marks[p.id]
        let wasEditing = toEdit.contains(p.id), wasAuto = autoEdit.contains(p.id)
        let target = (m != nil && marks[p.id] == m) ? nil : m      // same key again clears it
        guard s.setMark(target, for: p.id) else {
            // J or R on a photo that is already only one file: there is no other half to delete, so nothing to mark.
            let only = p.jpeg == nil ? "RAW" : "JPEG"
            status = "\(p.stem) is only a \(only), so there is no other file to remove. K keeps it, X deletes it."
            return
        }
        // A deleted photo can't be edited; a RAW kept alone is there to be developed, so it joins To Edit, and leaves
        // again when that mark goes (R again, or U), unless you put it there yourself with E.
        var editNote = ""
        if target != previousMark { editBeforeMark[p.id, default: []].append((wasEditing, wasAuto)) }     // one per undo step
        let after = EditFollow.after(target: target, previous: previousMark, editing: wasEditing, auto: wasAuto)
        if after.auto { autoEdit.insert(p.id) } else { autoEdit.remove(p.id) }
        if after.edit != wasEditing {
            if after.edit { toEdit.insert(p.id); editNote = ", added to To Edit" } else { toEdit.remove(p.id); editNote = ", taken off To Edit" }
            saveReview()
        }
        status = target.map { "\(p.stem): \($0.label(for: p))\(editNote)" } ?? "\(p.stem): mark cleared\(editNote)"
        if others > 0 { status += " (this frame only, not the \(others) other\(others == 1 ? "" : "s") in its burst)" }
        let wasShown = navigationIDs
        syncMarks()
        // Move on after marking, as you would through a card. In a filter the photo may just have left the list.
        if target != nil, let i = wasShown.firstIndex(of: p.id) {
            let v = Set(navigationIDs)
            if let next = wasShown.dropFirst(i + 1).first(where: { v.contains($0) }) {
                let keep = status
                selection = next
                status = keep
            } else {
                keepSelectionVisible()
            }
        } else {
            keepSelectionVisible()
        }
    }

    /// ⇧P: keeps the selected frame of a burst and marks every other frame of it Delete both, as one step (one ⌘Z
    /// takes it all back). Only marks change: nothing is moved to the Trash until ⌘⌫ lists it. A frame that was picked
    /// stays picked, and the status line says so. In the grid the selected closed stack stands for its cover.
    /// ⇧J and ⇧R do the same but keep only that frame's JPEG or only its RAW (`as`), for a burst shot to edit one file.
    func keepOnlyThisFrame(as keepMark: Mark? = nil) {
        guard !trashBusy, let s = session else { return }
        if bulk {
            status = "Select one photo of the burst to keep. Several are selected."
            NSSound.beep()
            return
        }
        revealSelection()
        guard let p = selected else { return }
        if loupe, loupeShownID != p.id {
            status = "\(p.stem) is still loading. Mark it once you can see it."
            NSSound.beep()
            return
        }
        guard let frames = burstFrames(of: p.id) else {
            status = "\(p.stem) isn't part of a burst."
            NSSound.beep()
            return
        }
        let keepMark = keepMark ?? keepKind.mark(for: p)
        guard Session.valid(keepMark, for: p) else {
            status = "\(p.stem) has only one file, so \(keepMark.label) doesn't apply to it."
            NSSound.beep()
            return
        }
        let plan = Bulk.keepOne(p.id, in: frames, marks: marks, toEdit: toEdit, as: keepMark)
        guard !plan.changes.isEmpty else {
            status = "\(p.stem) is already the one kept from its burst."
            return
        }
        let before = marks
        let changed = s.setMarks(plan.changes.map { (id: $0.id, mark: $0.mark) })
        // To Edit follows each frame's new mark, as for a batch: a frame that goes to the Trash leaves it.
        var editing = toEdit
        for id in changed {
            let wasEditing = editing.contains(id), wasAuto = autoEdit.contains(id)
            editBeforeMark[id, default: []].append((wasEditing, wasAuto))
            let after = EditFollow.after(target: s.marks[id], previous: before[id], editing: wasEditing, auto: wasAuto)
            if after.auto { autoEdit.insert(id) } else { autoEdit.remove(id) }
            if after.edit { editing.insert(id) } else { editing.remove(id) }
        }
        if editing != toEdit { toEdit = editing; saveReview() }
        let n = plan.removing.count
        let what = keepMark == .jpegOnly ? "the JPEG of " : keepMark == .rawOnly ? "the RAW of " : ""
        var line = "Kept \(what)\(p.stem). \(n) other frame\(n == 1 ? " is" : "s are") of the burst marked Delete both"
        if !plan.left.isEmpty {
            line += ". Left as they were (kept, kept as one file or on To Edit): " + Bulk.names(plan.left.compactMap { photo($0)?.stem })
        }
        status = line + ". ⌘Z undoes it."
        let wasShown = navigationIDs
        syncMarks()
        // Move on past the burst, as after any mark.
        let burstSet = Set(frames)
        let v = Set(navigationIDs)
        if let last = wasShown.lastIndex(where: burstSet.contains),
           let next = wasShown.dropFirst(last + 1).first(where: { v.contains($0) }) {
            let keep = status
            selection = next
            status = keep
        } else {
            keepSelectionVisible()
        }
    }

    func undo() {
        if editIsLatest, !editUndo.isEmpty { undoEdit(); return }
        guard let s = session, !trashBusy else { return }
        status = s.undo(trasher: trasher) ?? "Nothing to undo"
        // The mark came back; To Edit goes back to what it was before that mark too.
        // A batch from a selection comes back as a whole, each photo's To Edit with it (one write, one relayout).
        var editing = toEdit
        for id in s.lastUndoneMarkIDs {
            guard var history = editBeforeMark[id], let was = history.popLast() else { continue }
            editBeforeMark[id] = history
            if was.auto { autoEdit.insert(id) } else { autoEdit.remove(id) }    // R's To Edit is R's again
            if was.edit { editing.insert(id) } else { editing.remove(id) }
        }
        if editing != toEdit { toEdit = editing; saveReview() }
        sync()
        keepSelectionVisible()
    }

    // MARK: Marks on a selection

    /// A mark key with several photos selected: the mark goes on every photo of the selection (a closed stack's frames
    /// included) as one step, so one ⌘Z takes the whole batch back. Pressing it again on a selection that already has
    /// it clears it, as for one photo. Photos the mark can't apply to are left as they were and named in the status
    /// line. The selection stays where it is (no moving on, unlike one photo). Only marks change: nothing is moved
    /// to the Trash here; ⌘⌫ still lists every photo marked for removal before anything moves.
    func markSelection(_ m: Mark?, loneAs: Mark? = nil) {
        guard let s = session, !trashBusy else { return }
        let ids = selectedPhotoIDs
        guard !ids.isEmpty else { return }
        let plan = Bulk.plan(m, photos: ids.compactMap(photo), marks: marks, loneAs: loneAs)
        let before = marks
        let changed = s.setMarks(plan.changes.map { (id: $0.id, mark: $0.mark) })
        // To Edit follows each photo's new mark, as for one photo; worked out on copies and published once.
        var editing = toEdit, added = 0, removed = 0
        for id in changed {
            let wasEditing = editing.contains(id), wasAuto = autoEdit.contains(id)
            editBeforeMark[id, default: []].append((wasEditing, wasAuto))
            let after = EditFollow.after(target: s.marks[id], previous: before[id], editing: wasEditing, auto: wasAuto)
            if after.auto { autoEdit.insert(id) } else { autoEdit.remove(id) }
            if after.edit != wasEditing {
                if after.edit { editing.insert(id); added += 1 } else { editing.remove(id); removed += 1 }
            }
        }
        if editing != toEdit { toEdit = editing; saveReview() }
        status = Self.bulkStatus(mark: m, plan: plan, changed: changed.count, of: ids.count,
                                 inStacks: Bulk.hidden(selected: multi, entries: entries).frames,
                                 skipped: plan.skipped.compactMap { photo($0)?.stem }, added: added, removed: removed)
        if changed.isEmpty, plan.skipped.count == ids.count { NSSound.beep() }
        let wasShown = navigationIDs
        syncMarks()
        keepBulkSelectionVisible(wasShown: wasShown)
    }

    /// The status line after a mark on a selection: what it did, to how many, and what it left alone and why.
    static func bulkStatus(mark m: Mark?, plan: Bulk.Plan, changed: Int, of total: Int, inStacks: Int,
                           skipped: [String], added: Int, removed: Int) -> String {
        func photos(_ n: Int) -> String { "\(n.formatted()) photo\(n == 1 ? "" : "s")" }
        var line: String
        if changed == 0 {
            line = m == nil ? "None of the \(photos(total)) selected had a mark" : "Nothing changed"
        } else if m == nil || plan.clears {
            line = "Mark cleared on \(photos(changed))"
        } else {
            line = "\(m!.label) on \(photos(changed))"
        }
        if changed > 0, inStacks > 0 { line += " (\(inStacks.formatted()) of them inside closed stacks)" }
        if let m, !skipped.isEmpty {
            let why = m == .jpegOnly || m == .rawOnly ? "only one file, nothing else to remove" : "can't take that mark"
            line += ". \(skipped.count.formatted()) left as \(skipped.count == 1 ? "it was" : "they were") (\(why)): " + Bulk.names(skipped)
        }
        if added > 0 { line += ". \(photos(added)) added to To Edit" }
        if removed > 0 { line += ". \(photos(removed)) taken off To Edit" }
        return line + "."
    }

    /// After a change to a selection that took photos out of the filter (marked in Unmarked, cleared in Picks): the
    /// selection keeps what is still shown; when nothing is, the photo after it is selected.
    private func keepBulkSelectionVisible(wasShown: [String]) {
        let shown = Set(navigationIDs)
        let lastSelected = wasShown.lastIndex(where: { multi.contains($0) || $0 == selection })
        normalizeMulti()
        if let sel = selection, shown.contains(sel) { return }
        if let first = navigationIDs.first(where: multi.contains) { selection = first; return }
        if let i = lastSelected, let next = wasShown.dropFirst(i + 1).first(where: shown.contains) {
            selection = next
        } else {
            keepSelectionVisible()
        }
    }

    /// E with several photos selected: all of them go on To Edit, or, when all are on it already, come off it.
    /// Photos marked Delete both can't be edited and are left out, as for one photo.
    func editSelection() {
        guard !trashBusy else { return }
        let ids = bulk ? selectedPhotoIDs : (selectedEntry?.photos ?? [])
        guard !ids.isEmpty else { return }
        let r = Bulk.edit(photos: ids, marks: marks, toEdit: toEdit)
        // To Edit is a flag on a kept photo: those with no mark are kept (Keep Both) as one undo step.
        var keptNow = 0
        if let s = session {
            let changed = s.setMarks(r.add.filter { marks[$0] == nil }.map { (id: $0, mark: Mark.pick) })
            for id in changed { editBeforeMark[id, default: []].append((false, false)) }
            keptNow = changed.count
            if !changed.isEmpty { syncMarks() }
        }
        var editing = toEdit
        editing.formUnion(r.add); editing.subtract(r.remove)
        autoEdit.subtract(r.add); autoEdit.subtract(r.remove)      // yours now: a later R / U leaves them alone
        if editing != toEdit { toEdit = editing }
        var line: String
        if !r.add.isEmpty {
            line = "\(r.add.count.formatted()) photo\(r.add.count == 1 ? "" : "s") added to To Edit"
                + (keptNow > 0 ? ", \(keptNow.formatted()) of them kept too" : "") + " (\(count(.toEdit)) in To Edit, ⌘5)"
        } else if !r.remove.isEmpty {
            line = "\(r.remove.count.formatted()) photo\(r.remove.count == 1 ? "" : "s") taken off To Edit"
        } else {
            line = "Nothing changed"
        }
        if !r.skipped.isEmpty {
            line += ". \(r.skipped.count.formatted()) marked Delete both left out (a photo to delete can't be edited): "
                + Bulk.names(r.skipped.compactMap { photo($0)?.stem })
        }
        status = line + "."
        if r.add.isEmpty, r.remove.isEmpty { NSSound.beep(); return }
        saveReview()
        if filter == .toEdit { keepBulkSelectionVisible(wasShown: navigationIDs) }
    }

    /// Mark as Sorted or Mark as New for the selection (the context menu): those photos join the sorted ones, or
    /// count as new again. A closed stack counts with all its frames.
    func markSelection(sorted: Bool) {
        guard !trashBusy else { return }
        let ids = bulk ? selectedPhotoIDs : (selectedEntry?.photos ?? [])
        guard !ids.isEmpty else { return }
        let wasShown = navigationIDs
        if sorted { sortedIDs.formUnion(ids) } else { sortedIDs.subtract(ids) }
        saveReview()
        status = "\(ids.count.formatted()) photo\(ids.count == 1 ? "" : "s") marked as \(sorted ? "sorted" : "new")."
        keepBulkSelectionVisible(wasShown: wasShown)
    }

    /// Before a context-menu command: a right-click on a tile outside the selection selects that tile alone, as in
    /// the Finder; on a selected tile the command is for the whole selection.
    func prepareContext(_ id: String) {
        guard !isSelected(id) else { return }
        multi = []; anchor = nil
        selection = id
    }

    // MARK: Trash

    /// ⌘⌫: lists the folder again and asks Nextcloud which marked files it has, off the main thread (a few hundred
    /// marked photos in a cloud folder take a moment), then shows what would move.
    func prepareTrash() {
        guard let s = session, !trashBusy else { return }
        if case .confirm? = trashStep { return }
        let n = count(.removing)
        guard n > 0 else { status = "Nothing is marked for removal."; NSSound.beep(); return }
        trashStep = .checking(photos: n)
        let box = SessionBox(s)
        Task.detached(priority: .userInitiated) {
            let outcome: Result<Plan, Error> = Result {
                try box.session.reload()
                return box.session.plan(cloud: { CullModel.cloudState($0) })
            }
            await MainActor.run { self.planned(outcome, session: box.session) }
        }
    }

    private func planned(_ outcome: Result<Plan, Error>, session s: Session) {
        guard session === s else { trashStep = nil; return }
        trashStep = nil
        switch outcome {
        case .failure(let error):
            status = "Can't read \(s.folder.lastPathComponent): \(error.localizedDescription)"
        case .success(let plan):
            describeReload(s)
            if plan.items.isEmpty {
                status = plan.blocked.isEmpty ? "Nothing is marked for removal."
                    : "\(plan.blocked.count) marked photo\(plan.blocked.count == 1 ? " isn't" : "s aren't") uploaded yet "
                        + "(still uploading to the cloud drive, or the upload failed). Try again once they're uploaded."
            } else {
                trashStep = .confirm(plan)
            }
        }
        sync()
        keepSelectionVisible()
    }

    /// Photos in the plan that are on the To Edit list and would lose their RAW (Delete Both, or Keep JPEG): the
    /// Trash dialog says so before anything moves.
    func editingInPlan(_ plan: Plan) -> [PlanItem] {
        plan.items.filter { toEdit.contains($0.photoID) && ($0.mark == .reject || $0.mark == .jpegOnly) }
    }

    /// Whether the folder still needs the person's one-time OK before files in it can be moved (cloud folders).
    var needsFolderGrant: Bool { folder.map(FolderAccess.needsGrant) ?? false }

    /// For the self-snapshot of stacks only (FUJI_CULL_SNAPSHOT_STACK=open|closed, with FUJI_CULL_HOME set): marks
    /// two frames of the first burst of three or more for removal, if nothing in it is marked yet, and shows that
    /// burst open (its second frame selected) or closed (its cover selected).
    func snapshotStacks(open: Bool) {
        // A burst the grid shows: in the default style the sorted photos are folded away.
        let shown = Set(shownIDs)
        guard let s = session, ProcessInfo.processInfo.environment["FUJI_CULL_HOME"] != nil,
              let burst = bursts.first(where: { b in b.count >= 3 && b.allSatisfy(shown.contains) })
                ?? bursts.first(where: { $0.count >= 3 }) else { return }
        if !burst.contains(where: { marks[$0] != nil }) {
            _ = s.setMark(.reject, for: burst[1])
            _ = s.setMark(.jpegOnly, for: burst[burst.count - 1])
            sync()
        }
        if open {
            openStacks.insert(Stacks.key(burst))
            selection = burst[1]
        } else {
            openStacks.remove(Stacks.key(burst))
            let cover = Stacks.cover(burst, scores: sharpness)
            if marks[cover] == nil { _ = s.setMark(.pick, for: cover); sync() }     // so the panel shows a current mark
            selection = cover
        }
    }

    /// For the self-snapshot of the Trash dialog only (FUJI_CULL_SNAPSHOT_TRASH=1|denied|moving|checking, and only
    /// with FUJI_CULL_HOME set so the real marks file is never touched): marks a few photos if none are marked for
    /// removal yet, then shows that step of the dialog. Nothing is moved; the run quits with the dialog still open.
    func snapshotTrashDialog() {
        guard let s = session, ProcessInfo.processInfo.environment["FUJI_CULL_HOME"] != nil || isDemo else { return }
        let which = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT_TRASH"] ?? "1"
        if which == "denied" { showDemoDenial(); return }
        if s.plan().items.isEmpty {
            let demo: [Mark] = [.reject, .reject, .reject, .jpegOnly, .rawOnly]
            for (p, m) in zip(s.photos.filter(\.hasPair), demo) { _ = s.setMark(m, for: p.id) }
            sync()
        }
        switch which {
        case "checking": trashStep = .checking(photos: count(.removing))
        case "moving":
            let plan = s.plan()
            trashStep = .moving(done: plan.fileCount * 2 / 5, total: plan.fileCount, stopping: false)
        default: prepareTrash()
        }
    }

    /// For the self-snapshots of the new photos (demo only): the style asked for, the first third of the new photos
    /// looked at, the selection where the part's heading is in view: the first new photo (the New heading, or the
    /// New line under the sorted photos), or with "sections-end" the last one (the folded Sorted Earlier heading).
    func snapshotNew(_ style: String) {
        let end = style.hasSuffix("-end")
        guard isDemo, let st = NewStyle(rawValue: end ? String(style.dropLast(4)) : style) else { return }
        newStyle = st
        let new = shownIDs.filter { !sortedIDs.contains($0) }
        for id in new.prefix(new.count / 3) { _ = session?.setMark(.pick, for: id) }     // a third decided on
        sync()
        autoSelecting = true
        selection = (end ? new.last : new.first).flatMap { id in entries.first { $0.photos.contains(id) }?.id ?? id }
        autoSelecting = false
    }

    /// For the self-snapshot of the loupe's burst strip (demo only): the third frame of a burst of five or more,
    /// one other frame marked for removal and one picked.
    func snapshotLoupeBurst() {
        guard isDemo, let s = session, let b = bursts.first(where: { $0.count >= 5 && !sortedIDs.contains($0[0]) })
                ?? bursts.first(where: { $0.count >= 5 }) else { return }
        _ = s.setMark(.reject, for: b[1])
        _ = s.setMark(.pick, for: b[3])
        syncMarks()
        loupe = true
        selection = b[2]
    }

    /// For the self-snapshots of bulk marking (demo only, FUJI_CULL_SNAPSHOT_BULK=select|mark): a run of new entries
    /// that takes in a closed stack is selected; "mark" then marks them all Delete both, as X would.
    func snapshotBulk(_ how: String) {
        guard isDemo else { return }
        let ids = navigationIDs
        let start = entries.firstIndex { if case .stack = $0 { return true }; return false }.map { max(0, $0 - 3) } ?? 0
        let run = Array(ids.dropFirst(start).prefix(9))
        guard run.count > 1 else { return }
        autoSelecting = true
        selection = run[0]
        autoSelecting = false
        anchor = run[0]
        setMulti(Set(run))
        if how == "mark" { markSelection(.reject) }
    }

    /// A refusal as macOS gives it, for the demo and the snapshots: the permission dialog without a real refusal.
    func showDemoDenial() {
        let e = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                        userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
        trashStep = TrashDenial.from(e, file: photos.first?.jpeg ?? folder ?? URL(fileURLWithPath: "/")).map { .denied($0) }
    }

    /// The Move button. `confirmed` is the plan the dialog showed, handed over by the button (never read back from
    /// state the closing dialog clears: the "moved 0 files" bug of 2026-12-05). A cloud folder that was never
    /// confirmed in the Open dialog asks for that first, on the dialog itself.
    func confirmTrash(_ confirmed: Plan) {
        guard let s = session, !trashBusy else { return }
        guard FolderAccess.needsGrant(s.folder) else { startMoving(confirmed); return }
        FolderAccess.ask(for: s.folder, attachedTo: NSApp.keyWindow) { [weak self] allowed in
            guard let self else { return }
            if allowed {
                self.startMoving(confirmed)
            } else {
                self.trashStep = nil
                self.status = "Nothing moved. Fuji Keep needs your OK for \(s.folder.lastPathComponent) once. Press ⌘⌫ to ask again."
            }
        }
    }

    /// Moves the confirmed files on another thread, the dialog showing how far it is. The folder and the uploads are
    /// checked again at the moment of moving; anything that changed since the dialog stays.
    private func startMoving(_ confirmed: Plan) {
        guard let s = session, !trashBusy else { return }
        MarkSaver.shared.flush()        // the marks on disk are the ones being acted on
        markedBeforeMove = Set(marks.keys)
        stopFlag.reset()
        trashStep = .moving(done: 0, total: confirmed.fileCount, stopping: false)
        let box = SessionBox(s), trasher = self.trasher, log = self.trashLog, stop = self.stopFlag
        Task.detached(priority: .userInitiated) {
            let s = box.session
            do { try s.reload() } catch {
                await MainActor.run { self.moved(nil, plan: Plan(), dropped: [], logError: nil, readError: error, session: s) }
                return
            }
            let plan = s.plan(cloud: { CullModel.cloudState($0) }).limited(to: confirmed)
            let dropped = plan.dropped(from: confirmed).filter { id in !s.clearedAsChanged.contains { $0.lowercased() == id } }
            var last = 0.0
            var logError: Error?
            let r = s.apply(plan, trasher: trasher, progress: { done, total in
                let now = CACurrentMediaTime()
                guard done == total || now - last > 1.0 / 30 else { return }     // the bar moves smoothly, the main thread isn't flooded
                last = now
                DispatchQueue.main.async { self.progressed(done, total) }
            }, moved: { t in
                // Logged file by file, so a quit or a crash part-way still leaves a record of where each file went.
                do { try log.append([t]) } catch { if logError == nil { logError = error } }
            }, stop: { stop.isSet })
            let le = logError
            await MainActor.run { self.moved(r, plan: plan, dropped: dropped, logError: le, readError: nil, session: s) }
        }
    }

    /// The photos marked when the move started: they were decided on, so the pass that ends with the move sorted them.
    private var markedBeforeMove: Set<String> = []

    /// Quit asked for while files are moving: stop after the photo in hand, then quit (see `moved`). Checking reads
    /// only, so it never holds the quit.
    private var quitWhenMoved = false
    func shouldQuit() -> NSApplication.TerminateReply {
        guard case .moving? = trashStep else { return mayLoseDrafts() ? .terminateNow : .terminateCancel }
        quitWhenMoved = true
        stopMoving()
        return .terminateLater
    }

    /// Changes typed in the Details panel are only in memory: quitting asks before it drops them.
    private func mayLoseDrafts() -> Bool {
        let n = drafts.unsaved
        guard n > 0, !SelfSnapshot.running else { return true }
        let alert = NSAlert()
        alert.messageText = "Quit without saving your changes?"
        alert.informativeText = n == 1 ? "The details you edited haven't been saved to the photo."
                                       : "Details you edited in \(n) places haven't been saved to the photos."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Without Saving").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// The Stop button: the photo being moved finishes, the rest stays marked.
    func stopMoving() {
        guard case .moving(let done, let total, false)? = trashStep else { return }
        stopFlag.set()
        trashStep = .moving(done: done, total: total, stopping: true)
    }

    private func progressed(_ done: Int, _ total: Int) {
        guard case .moving(let before, _, let stopping)? = trashStep, done >= before else { return }
        trashStep = .moving(done: done, total: total, stopping: stopping)
    }

    private func moved(_ r: ApplyResult?, plan: Plan, dropped: [String], logError: Error?, readError: Error?, session s: Session) {
        trashStep = nil
        defer {
            if quitWhenMoved {     // marks are saved by the delegate's flush on the way out
                quitWhenMoved = false
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        guard session === s else { return }
        guard let r else {
            status = "Nothing moved: can't read \(s.folder.lastPathComponent) (\(readError?.localizedDescription ?? "?"))."
            sync()
            return
        }
        if let d = r.denied {
            NSLog("Fuji Keep: macOS refused to move %@ to the Trash: %@ (%@)", d.file, d.message, d.detail)
        }
        var msg = "Moved \(r.moved.count) file\(r.moved.count == 1 ? "" : "s") to the Trash (⌘Z puts them back until you quit)."
        if let logError { msg += " The list of moved files couldn't be logged (\(logError.localizedDescription))." }
        if let d = r.denied {
            let left = r.notTried + r.failed.count
            msg += " Stopped: macOS doesn't let Fuji Keep change files here (\(d.detail)). \(left) file\(left == 1 ? "" : "s") left, still marked."
        } else if r.stopped {
            msg += " Stopped: \(r.notTried) file\(r.notTried == 1 ? "" : "s") left, still marked."
        } else if !r.failed.isEmpty {
            msg += " Not moved: " + r.failed.prefix(3).map { "\($0.url.lastPathComponent) (\($0.error))" }.joined(separator: ", ")
        }
        if !plan.blocked.isEmpty {
            let n = plan.blocked.count
            msg += " \(n) left marked (\(plan.blocked[0].reason)\(n > 1 ? ", …" : ""))."
        }
        if !dropped.isEmpty {
            msg += " \(dropped.count) not moved: no longer marked, or no longer in the folder."
        }
        if !s.clearedAsChanged.isEmpty {
            let n = s.clearedAsChanged.count
            msg += " \(n) mark\(n == 1 ? "" : "s") cleared and not moved: the files changed since you confirmed ("
                + s.clearedAsChanged.sorted().prefix(3).joined(separator: ", ") + (n > 3 ? ", …" : "") + ")."
        }
        status = msg
        let at = Date()
        for t in r.moved { if let u = t.inTrash { trashWatch[u] = at } }
        sync()
        refreshCloud()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refreshCloud() }     // in case a check was already running
        if r.denied == nil, !r.stopped, r.failed.isEmpty { finishPass(marked: markedBeforeMove) }
        keepSelectionVisible()
        if let d = r.denied { lastDenial = d; trashStep = .denied(d) } else if !r.moved.isEmpty { lastDenial = nil }
    }

    // MARK: Demo library

    /// How far making the demo library is (0 to 1), while it is being made.
    @Published private(set) var demoProgress: Double?
    @Published private(set) var demoUpload = Demo.Upload.uploaded
    @Published private(set) var demoAskAccess = false
    @Published private(set) var demoRefuses = false

    /// Opens the demo library, making it first if it isn't there yet (a few seconds, on every core).
    func openDemo(fresh: Bool = false) {
        guard !trashBusy, demoProgress == nil else { return }
        if Demo.isReady && !fresh { enterDemo(); return }
        leaveDemoServices()
        folder = nil; session = nil; photos = []; marks = [:]; selection = nil; loupe = false
        demoProgress = 0
        status = "Making the demo library: \(Demo.photoCount.formatted()) generated photos, nothing of yours is touched."
        let total = Double(Demo.photoCount)
        Task.detached(priority: .userInitiated) {
            let error: Error?
            do {
                try Demo.generate { n in DispatchQueue.main.async { self.demoProgress = Double(n) / total } }
                error = nil
            } catch let e { error = e }
            let failure = error?.localizedDescription
            await MainActor.run {
                self.demoProgress = nil
                if let failure { self.status = "The demo library couldn't be made: \(failure)" } else { self.enterDemo() }
            }
        }
    }

    private func enterDemo() {
        store = Demo.marks
        reviewStore = Demo.review
        trasher = DemoTrash()
        trashLog = Demo.trashLog
        isDemo = true
        Demo.state.upload = demoUpload
        let firstTime = Demo.review.load(for: Demo.library) == nil
        open(Demo.library, remember: false)
        if firstTime {
            // A library as it is after a few cards: the first days sorted earlier, the last two days' photos new.
            let days = Set(photos.map { Calendar.current.startOfDay(for: $0.date) }).sorted()
            if days.count > 2 {
                let cutoff = days[days.count - 2]
                sortedIDs = Set(photos.filter { $0.date < cutoff }.map(\.id))
                saveReview()
                keepSelectionVisible()
                selectStart()
            }
        }
        status = "Demo library: \(Demo.usesSamplePhotos ? "sample photos" : "generated photos"). Help ▸ Demo shows upload states, the permission dialogs and more."
    }

    /// Back to the real folder (the last one opened, else the importer's).
    func leaveDemo() {
        guard isDemo, !trashBusy else { return }
        leaveDemoServices()
        let last = UserDefaults.standard.string(forKey: Self.lastFolderKey).map { URL(fileURLWithPath: $0) }
        if let f = [last, ImporterState.destination()].compactMap({ $0 })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            open(f)
        } else {
            folder = nil; session = nil; photos = []; marks = [:]; selection = nil
            status = ""
        }
    }

    private func leaveDemoServices() {
        guard isDemo else { return }
        MarkSaver.shared.flush()
        ReviewSaver.shared.flush()
        store = .standard
        reviewStore = .standard
        trasher = SystemTrash()
        trashLog = .standard
        isDemo = false
    }

    func setDemoUpload(_ u: Demo.Upload) { demoUpload = u; Demo.state.upload = u; refreshCloud() }
    func setDemoAskAccess(_ on: Bool) { demoAskAccess = on; Demo.state.askAccess = on }
    func setDemoRefuses(_ on: Bool) { demoRefuses = on; Demo.state.refuseMoves = on }

    /// Marks about `fraction` of the photos, the same ones every time: half Delete both, the rest Keep JPEG only, Keep
    /// RAW only and Pick. For the demo, and for the benches (which only run with FUJI_CULL_HOME set).
    func demoMarkRandom(_ fraction: Double) {
        guard let s = session, !trashBusy,
              isDemo || ProcessInfo.processInfo.environment["FUJI_CULL_HOME"] != nil else { return }
        var rng = SeededRandom(seed: 42)
        for p in s.photos where Double.random(in: 0...1, using: &rng) < fraction {
            let r = Double.random(in: 0...1, using: &rng)
            let m: Mark = r < 0.5 ? .reject : r < 0.7 ? .jpegOnly : r < 0.8 ? .rawOnly : .pick
            if !s.setMark(Session.valid(m, for: p) ? m : .reject, for: p.id) { continue }
        }
        sync()
        // Some photos to edit too: every one with an Affinity file next to it (edited), and every third pick.
        var picks = 0
        for p in s.photos {
            if Review.isEdited(p) { toEdit.insert(p.id) }
            else if marks[p.id] == .pick { picks += 1; if picks % 3 == 0 { toEdit.insert(p.id) } }
        }
        saveReview()
        keepSelectionVisible()
        status = "Marked \(count(.removing).formatted()) to remove, \(count(.picks).formatted()) kept and \(count(.toEdit).formatted()) to edit (demo)."
    }

    func demoClearMarks() {
        guard let s = session, isDemo, !trashBusy else { return }
        for id in s.marks.keys { s.setMark(nil, for: id) }
        sync()
        status = "Every mark cleared (demo)."
    }

    // MARK: Other apps

    func openInAffinity() {
        guard let p = selected, let url = p.raw ?? p.jpeg else { return }
        guard let app = Self.affinity(for: url) else {
            status = "Affinity isn't installed. Press ⇧⌘R to show the file in the Finder, then use Open With."
            NSSound.beep()
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        status = "Opening \(url.lastPathComponent) in \(app.deletingPathExtension().lastPathComponent)"
    }

    /// Affinity (the 2025 all-in-one app) or Affinity Photo 2/1, whichever is installed. Guessed bundle ids are only a
    /// fallback: apps that say they open this file and have "Affinity" in their name come first.
    static func affinity(for url: URL) -> URL? {
        let ws = NSWorkspace.shared
        let candidates = ws.urlsForApplications(toOpen: url)
            .filter { $0.lastPathComponent.localizedCaseInsensitiveContains("affinity") }
        if let best = candidates.first(where: { !$0.lastPathComponent.localizedCaseInsensitiveContains("designer")
                && !$0.lastPathComponent.localizedCaseInsensitiveContains("publisher") }) ?? candidates.first {
            return best
        }
        for id in ["com.canva.affinity", "com.seriflabs.affinityphoto2", "com.seriflabs.affinityphoto"] {
            if let u = ws.urlForApplication(withBundleIdentifier: id) { return u }
        }
        for name in ["Affinity.app", "Affinity Photo 2.app", "Affinity Photo.app"] {
            let u = URL(fileURLWithPath: "/Applications").appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    func showInFinder() {
        if bulk {
            NSWorkspace.shared.activateFileViewerSelecting(selectedPhotoIDs.compactMap(photo).flatMap(\.members))
            return
        }
        guard let p = selected else { return }
        NSWorkspace.shared.activateFileViewerSelecting(p.members)
    }
}

// MARK: - Views

/// The window's own surfaces, one value for the light appearance and one for the dark. They are dynamic NSColors,
/// so they follow the system live when it switches between light and dark (Auto appearance), as the Finder does.
enum Palette {
    static let grid = adaptive(light: 0.965, dark: 0.10)
    static let footer = adaptive(light: 0.93, dark: 0.08)
    static let tile = adaptive(light: 1.0, dark: 0.13)
    static let openTile = adaptive(light: 1.0, dark: 0.17)
    /// `tile` or `openTile` in one appearance, for a view drawn in another (a chip's backdrop).
    static func card(open: Bool, dark: Bool) -> Color { Color(white: dark ? (open ? 0.17 : 0.13) : 1.0) }
    static let pileBack = adaptive(light: 0.87, dark: 0.16)
    static let pileMiddle = adaptive(light: 0.92, dark: 0.20)

    static func adaptive(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light, alpha: 1)
        })
    }
}

struct Badge: View {
    let text: String
    var on = true
    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(on ? Color.primary.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(on ? 0 : 0.22)))
            .foregroundStyle(on ? Color.primary.opacity(0.85) : Color.primary.opacity(0.35))
            .strikethrough(!on)
    }
}

/// Which halves will remain once the marks are applied.
struct HalvesBadges: View {
    let photo: Photo
    let mark: Mark?
    var body: some View {
        HStack(spacing: 3) {
            if photo.jpeg != nil { Badge(text: "JPEG", on: !(mark == .reject || mark == .rawOnly)) }
            if photo.raw != nil { Badge(text: "RAW", on: !(mark == .reject || mark == .jpegOnly)) }
        }
    }
}

/// How the chips over photos are drawn. Glass samples and blurs what is under each chip on every frame: over a grid
/// of hundreds of marked photos that is hundreds of blurs per frame while scrolling, which is what made a heavily
/// marked folder crawl. So the grid's chips are real Liquid Glass while it is at rest, and while it scrolls they are
/// baked: the same stained glass over a blurred copy of the tile's photo made once when the thumbnail loads
/// (ChipBackdrop), which is an image per chip and costs next to nothing. The loupe keeps live glass.
/// `gridChips` = "glass" or "baked" brings back the old looks (to compare); unset, the grid uses `solid`.
///
/// Apple's guidance keeps Liquid Glass for the controls and navigation floating above content ("Don't use Liquid
/// Glass in the content layer", HIG ▸ Materials), and a grid tile is content. So the grid's chips are flat: a dark
/// base with the status colour on it, icon and word, one fill and nothing to blur or swap while scrolling. The
/// loupe, a floating control over one photo, keeps live glass.
enum ChipStyle: String {
    case glass, baked, solid
    /// The look chosen by `defaults write local.fuji-cull gridChips glass|baked` (to compare), nil when unset.
    static var override: ChipStyle? {
        switch UserDefaults.standard.string(forKey: "gridChips") {
        case "baked": return .baked
        case "glass": return .glass
        default: return nil
        }
    }
    /// What the grid uses when `gridChips` is unset.
    static let standard = ChipStyle.solid
    static func grid(scrolling: Bool) -> ChipStyle { override ?? standard }
}

private struct ChipStyleKey: EnvironmentKey { static let defaultValue = ChipStyle.glass }
extension EnvironmentValues {
    var chipStyle: ChipStyle {
        get { self[ChipStyleKey.self] }
        set { self[ChipStyleKey.self] = newValue }
    }
}

/// What a baked chip shows through it: the tile's photo area as the tile draws it (its card colour, the dark
/// letterbox, the photo dimmed as the tile dims it), with the photo blurred. Laid out in the tile's own photo
/// coordinates (`space`), so each chip shows the part of the photo it sits on.
struct ChipBackdrop {
    static let space = "tilePhoto"
    var image: CGImage?
    var card: Color
    var opacity: Double

    /// Drawn under a chip: the whole photo area, moved so the chip's own spot lines up with it.
    struct Layer: View {
        let backdrop: ChipBackdrop
        var body: some View {
            GeometryReader { g in
                if let area = g.bounds(of: .named(ChipBackdrop.space)) {
                    ZStack {
                        backdrop.card
                        Color.black.opacity(0.25)
                        if let image = backdrop.image {
                            Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                                .opacity(backdrop.opacity)
                        }
                    }
                    .frame(width: area.width, height: area.height)
                    .offset(x: area.minX, y: area.minY)
                }
            }
        }
    }
}

private struct ChipBackdropKey: EnvironmentKey { static let defaultValue: ChipBackdrop? = nil }
extension EnvironmentValues {
    var chipBackdrop: ChipBackdrop? {
        get { self[ChipBackdropKey.self] }
        set { self[ChipBackdropKey.self] = newValue }
    }
}

/// A chip's background: live glass (stained with its colour) or, in the grid, the same glass baked: the blurred
/// photo under it, the glass's dark base and stain, a lit top edge. It reads the same as live glass at a glance,
/// from the first frame, and costs nothing to scroll.
struct ChipBackground<S: InsettableShape>: ViewModifier {
    @Environment(\.chipStyle) private var style
    @Environment(\.chipBackdrop) private var backdrop
    let shape: S
    let tint: Color?
    let stain: GlassChip.Stain

    private var hasBackdrop: Bool { if case .some = backdrop { return true } else { return false } }

    static var rim: LinearGradient {
        LinearGradient(stops: [
            .init(color: .white.opacity(0.30), location: 0),
            .init(color: .white.opacity(0.07), location: 0.3),
            .init(color: .white.opacity(0.05), location: 0.5),
            .init(color: .white.opacity(0.07), location: 0.7),
            .init(color: .white.opacity(0.24), location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    func body(content: Content) -> some View {
        if style == .solid {
            // The blurred copy of the photo (ChipBackdrop: made once per thumbnail, an image per chip, so it costs
            // nothing to scroll) under a dark base, so the chip is frosted, not see-through. Monochrome: colour only
            // where it means something (red for what is deleted or failed), as in Apple's own apps.
            content.background {
                ZStack {
                    if let backdrop { ChipBackdrop.Layer(backdrop: backdrop) }
                    Color.black.opacity(hasBackdrop ? 0.5 : 0.72)
                    if let tint, GlassChip.keepsColour(tint) { tint.opacity(0.32) }
                }
                // A point wider than the chip on every side, so the frosting runs under the whole rim and the
                // anti-aliased edge never shows the sharp photo beneath; the rim is drawn on top of that edge.
                .padding(-1)
                .clipShape(shape)
            }
            .overlay { shape.strokeBorder(Color.white.opacity(0.2), lineWidth: 0.75).padding(-1) }
        } else if style == .baked {
            content.background {
                ZStack {
                    if let backdrop {
                        ChipBackdrop.Layer(backdrop: backdrop)
                    }
                    // Live glass is flat inside: a calm dark base and the stain, no gradient, no inner shading.
                    // Measured against captures of real glass at rest, the old extra dimming made the baked chip
                    // far darker and duller than the glass it hands over to, so the base is as light as the glass's own.
                    Color.black.opacity(hasBackdrop ? 0.2 : 0.4)
                    if let tint { tint.opacity(stain.fill + stain.glass * 0.7) }
                }
                .clipShape(shape)
            }
            // The rim is what makes it glass: a thin specular edge, brightest along the top and the bottom,
            // faint down the sides, as real glass catches the light.
            .overlay(shape.strokeBorder(Self.rim, lineWidth: 0.5))
        } else {
            content.glassChip(in: shape, tint: tint, stain: stain)
        }
    }
}

extension View {
    func chipBackground<S: InsettableShape>(in shape: S, tint: Color? = nil, stain: GlassChip.Stain = .standard) -> some View {
        modifier(ChipBackground(shape: shape, tint: tint, stain: stain))
    }

    /// Controls over a photo sit on Liquid Glass, as the Photos and Camera apps' overlays do: the photo shows
    /// through. A status chip may stain the glass with its colour (the HIG's "colored or stained glass", kept for
    /// status), never an opaque fill. Before macOS 26, the thin material that glass replaced, washed with the colour.
    @ViewBuilder func glassChip<S: Shape>(in shape: S, tint: Color? = nil, stain: GlassChip.Stain = .standard) -> some View {
        // Self-drawn snapshots (cacheDisplay) can't render Liquid Glass: it comes out as a white sheet. Use the material path there.
        if #available(macOS 26, *), !SelfSnapshot.drawsItself {
            // Glass's own tint is absorbed by a busy photo underneath (even at 60% the chips stayed the photo's
            // colour), so the stain is also a translucent fill of the colour on the glass, under the label.
            self.background {
                ZStack {
                    // A calm base under the glass: a busy photo behind it would put noise behind the label.
                    shape.fill(Color.black.opacity(0.18))
                    if let tint { shape.fill(tint.opacity(stain.fill)) }
                }
            }
            .glassEffect(.regular.tint(tint?.opacity(stain.glass)), in: shape)
        } else {
            self.background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(stain.fill)) }
                }
            }
        }
    }
}

extension Color {
    /// A system colour lifted toward white, for a label on glass stained with that same colour.
    var softened: Color {
        if #available(macOS 15, *) { return mix(with: .white, by: 0.65) }
        return opacity(0.85)
    }
}

/// A small status label over a photo: stained glass with the symbol and text in a softened shade of the same
/// colour, so the whole chip reads as one tinted piece instead of a bright icon on grey.
struct GlassChip: View {
    /// How strongly a colour stains the chip: `glass` tints the glass itself, `fill` is the translucent colour laid
    /// on it under the label. Enough to name the status, little enough that the photo shows through.
    struct Stain {
        let glass: Double
        let fill: Double
        static let standard = Stain(glass: 0.4, fill: 0.16)
        /// Orange is a light, low-contrast hue: over foliage the standard stain turns it khaki, so it gets a little
        /// more colour to stay recognisably orange.
        static let warm = Stain(glass: 0.5, fill: 0.22)
        /// Yellow is the lightest hue of all: stained any deeper, its own pale label stops reading on it (seen on
        /// real photos), so the glass only takes a hint of it and the star and label carry the colour.
        static let faint = Stain(glass: 0.26, fill: 0.08)
    }
    let text: String
    let symbol: String
    let tint: Color
    var stain: Stain = .standard
    @Environment(\.chipStyle) private var style

    /// The label colour: the system colour lifted toward white, so it stays legible on its own stained glass and
    /// reads softer than the raw system colour. Dark appearance is forced on the chip so the glass stays dark
    /// enough for it over bright skies.
    private var labelColor: Color {
        style == .solid && !Self.keepsColour(tint) ? .white : tint.softened
    }
    /// The grid's chips are monochrome; red keeps its colour because it means the photo goes to the Trash or failed.
    static func keepsColour(_ tint: Color) -> Bool { tint == .red }
    /// Only a chip that acts on click answers the pointer (the stack's count opens the stack); the others are labels.
    var interactive = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(text).lineLimit(1)
        }
        .fixedSize()        // one line, whatever room the tile leaves
        .foregroundStyle(labelColor)
        .font(.system(size: 11, weight: .semibold))
        .imageScale(style == .solid ? .medium : .small)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .chipBackground(in: Capsule(), tint: tint, stain: stain)
        // The lit edge glass has on screen, which the stain alone flattens.
        .overlay { if style == .glass { Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5) } }
        // Under the pointer a flat chip answers: a brighter rim and a hair larger (the tooltip follows).
        .overlay { if style == .solid, interactive, hovering { Capsule().strokeBorder(.white.opacity(0.7), lineWidth: 1) } }
        .scaleEffect(style == .solid && interactive && hovering ? 1.05 : 1)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
        .environment(\.colorScheme, .dark)
    }
}

struct SharpnessBadge: View {
    let hint: Sharpness.Hint
    var body: some View {
        GlassChip(text: hint == .sharpest ? "Sharpest" : "Soft?", symbol: hint == .sharpest ? "scope" : "questionmark.circle.fill",
                  tint: hint == .sharpest ? .green : .orange, stain: hint == .sharpest ? .standard : .warm)
            .help(hint == .sharpest ? "The sharpest frame of this burst (a guess from fine detail in the JPEG)"
                  : "Much less fine detail than the sharpest frame of this burst: maybe out of focus or shaken")
    }
}

struct MarkLabel: View {
    let mark: Mark
    let photo: Photo
    var body: some View {
        let (icon, color): (String, Color) = {
            switch mark {
            case .pick: return ("star.fill", .yellow)
            case .reject: return ("trash.fill", .red)
            case .jpegOnly: return ("photo.fill", .orange)
            case .rawOnly: return ("camera.aperture", .orange)
            }
        }()
        GlassChip(text: mark.label(for: photo), symbol: icon, tint: color, stain: mark == .pick ? .faint : .standard)
            .help(mark == .pick ? "Picked: a keeper. Nothing is deleted."
                  : mark == .reject ? "Goes to the Trash when you move the marked photos"
                  : mark == .jpegOnly ? "The JPEG stays, the RAW goes to the Trash"
                  : "The RAW stays, the JPEG goes to the Trash")
    }
}

/// How a tile belongs to a burst: the cover of a closed stack, or one frame of an open one.
enum TileStack: Equatable {
    case closed(count: Int, summary: Stacks.Summary)
    case frame(index: Int, count: Int)
}

/// The count on a closed stack's cover, as Photos labels a stack: a click opens it.
struct StackChip: View {
    let count: Int
    let summary: Stacks.Summary
    let action: () -> Void
    var body: some View {
        HStack(spacing: 4) {
            // A stack never hides that frames in it are marked: their marks are counted on the cover.
            if summary.removing > 0 {
                GlassChip(text: "\(summary.removing)", symbol: "trash.fill", tint: .red)
                    .help("\(summary.removing) other frame\(summary.removing == 1 ? " is" : "s are") marked for removal")
            }
            if summary.picks > 0 {
                GlassChip(text: "\(summary.picks)", symbol: "star.fill", tint: .yellow, stain: .faint)
                    .help("\(summary.picks) other frame\(summary.picks == 1 ? " is" : "s are") kept")
            }
            Button(action: action) {
                GlassChip(text: "\(count)", symbol: "square.stack.3d.down.right.fill", tint: .white, stain: .faint, interactive: true)
            }
            .buttonStyle(.plain)
            .help("A burst of \(count) frames, shown as one. Click or press S to see every frame.")
        }
    }
}

struct Tile: View, Equatable {
    let photo: Photo
    let mark: Mark?
    let selected: Bool
    let uploading: Bool
    var hint: Sharpness.Hint? = nil
    var cloud: CloudState? = nil
    var stack: TileStack? = nil
    /// To edit later: nil, false (waiting) or true (an edit file sits next to it).
    var edited: Bool? = nil
    var onStack: () -> Void = {}
    /// The blurred photo its chips show through, once made (see ChipBackdrop).
    @State private var backdrop: CGImage?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chipStyle) private var chipStyle

    /// What the tile shows; the stack action is left out (it follows the entry, which `stack` and `photo` cover).
    /// The grid redraws for every change of the model (a mark, the status line, a sharpness score): tiles whose
    /// own values didn't change are skipped instead of laid out again.
    nonisolated static func == (a: Tile, b: Tile) -> Bool {
        a.photo == b.photo && a.mark == b.mark && a.selected == b.selected && a.uploading == b.uploading
            && a.hint == b.hint && a.cloud == b.cloud && a.stack == b.stack && a.edited == b.edited
    }

    private var isClosedStack: Bool { if case .closed? = stack { return true }; return false }
    private var isOpenFrame: Bool { if case .frame? = stack { return true }; return false }

    /// What VoiceOver says for the tile, as one element: the name, the files, the mark and every badge in words.
    private var spoken: String {
        var parts = [photo.stem, photo.hasPair ? "JPEG and RAW" : (photo.jpeg != nil ? "JPEG only" : "RAW only")]
        if let mark { parts.append(mark.label(for: photo)) }
        if let edited { parts.append(edited ? "edited" : "to edit") }
        if case .closed(let n, let s)? = stack {
            parts.append("stack of \(n)")
            if s.removing > 0 { parts.append("\(s.removing) other\(s.removing == 1 ? "" : "s") to remove") }
            if s.picks > 0 { parts.append("\(s.picks) other\(s.picks == 1 ? "" : "s") kept") }
        }
        if hint == .sharpest { parts.append("sharpest of its burst") } else if hint == .soft { parts.append("maybe soft") }
        if case .error? = cloud { parts.append("upload failed") } else if uploading || cloud?.isPending == true { parts.append("still uploading") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        card
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint("Space or Return looks closer")
            // A closed stack shows the edges of the frames under its cover, as a pile of prints.
            .background {
                if isClosedStack {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6).fill(Palette.pileBack).offset(x: 6, y: -6)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.07), lineWidth: 1).offset(x: 6, y: -6))
                        RoundedRectangle(cornerRadius: 6).fill(Palette.pileMiddle).offset(x: 3, y: -3)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.09), lineWidth: 1).offset(x: 3, y: -3))
                    }
                }
            }
    }

    /// The blurred copy of the photo, once there is one: its shape is the photo's.
    private var shownBackdrop: CGImage? {
        backdrop ?? (photo.previewURL ?? photo.raw).flatMap { Previews.shared.cachedBackdrop($0) }
    }

    @ViewBuilder private var cloudChip: some View {
        if case .error(let m)? = cloud {
            Image(systemName: "exclamationmark.icloud.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.red.softened)
                .frame(width: 24, height: 24).chipBackground(in: Circle(), tint: .red)
                .environment(\.colorScheme, .dark)
                .help("The cloud drive couldn't upload it: \(m)")
        } else if uploading || cloud?.isPending == true {
            Image(systemName: "icloud.and.arrow.up")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24).chipBackground(in: Circle())
                .environment(\.colorScheme, .dark)
                .help("Still uploading to the cloud drive: it can't be moved to the Trash yet")
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.25)
                PreviewImage(url: photo.previewURL ?? photo.raw, maxPixels: 720, rawOnly: photo.jpeg == nil,
                             onBackdrop: { b in if b !== backdrop { backdrop = b } })
                    .opacity(mark == .reject ? 0.35 : 1)
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(3 / 2, contentMode: .fit)    // the X-T4's shape: landscape photos fill the tile exactly
            .clipped()
            .overlay(alignment: .topLeading) {
                HStack(spacing: 4) {
                    if let mark { MarkLabel(mark: mark, photo: photo) }
                    if let edited {
                        GlassChip(text: edited ? "Edited" : "To Edit", symbol: edited ? "checkmark" : "slider.horizontal.3",
                                  tint: edited ? .green : .blue, stain: .faint)
                    }
                }
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                // Not on a closed stack: its cover is already the sharpest frame, and the stack's own chips fill that corner.
                if let hint, !isClosedStack { SharpnessBadge(hint: hint).padding(6) }
            }
            .overlay(alignment: .bottomTrailing) {
                if case .closed(let n, let summary)? = stack {
                    StackChip(count: n, summary: summary, action: onStack).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) { cloudChip.padding(6) }
            // The chips' backdrop: what lies under them, in the photo area's own coordinates. The card colour is
            // resolved here, as the chips draw themselves in the dark appearance whatever the window's.
            .environment(\.chipBackdrop, ChipBackdrop(
                image: shownBackdrop,
                card: Palette.card(open: isOpenFrame, dark: scheme == .dark),
                opacity: mark == .reject ? 0.35 : 1))
            .coordinateSpace(name: ChipBackdrop.space)
            HStack(spacing: 6) {
                if case .frame(let i, let n)? = stack {
                    Button(action: onStack) {
                        HStack(spacing: 3) {
                            Image(systemName: "square.stack.3d.down.right")
                            Text("\(i + 1)/\(n)").monospacedDigit()
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Frame \(i + 1) of a burst of \(n). Click or press S to stack the burst again.")
                }
                Text(photo.stem).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if !photo.others.isEmpty {
                    Image(systemName: "paperclip").font(.system(size: 10))
                        .help("Also here (never moved): " + photo.others.map(\.lastPathComponent).joined(separator: ", "))
                }
                HalvesBadges(photo: photo, mark: mark)
            }
            .foregroundStyle(Color.primary.opacity(0.85))
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
        // The frames of an open burst sit on a slightly lighter card, so the burst reads as one run in the grid.
        .background(isOpenFrame ? Palette.openTile : Palette.tile)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.07), lineWidth: selected ? 2.5 : 1))
    }
}

/// The timing of the grid's own motion.
enum Motion {
    /// Opening or closing a stack: the frames are dealt out of the pile (and gathered back), the rows below make room.
    /// None with Reduce Motion on (System Settings ▸ Accessibility ▸ Display): the grid changes at once.
    static var stack: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .smooth(duration: 0.4)
    }
}

/// With `gridChips` set to glass or baked (the old looks, kept to compare): baked while the grid scrolls and real glass when it stops. A modifier of its own, so the grid's body stays small enough for the compiler.
struct GridChips: ViewModifier {
    @State private var scrolling = false
    @State private var settle: Task<Void, Never>?
    func body(content: Content) -> some View {
        if ChipStyle.override == nil {
            content.environment(\.chipStyle, ChipStyle.standard)     // the same chips scrolling or still: nothing to swap
        } else if #available(macOS 15, *) {
            content
                .environment(\.chipStyle, ChipStyle.grid(scrolling: scrolling))
                .onScrollPhaseChange { _, phase in
                    // Baked the moment scrolling starts; real glass only once it has been still for a moment. A mouse
                    // wheel goes idle between every notch, which would otherwise swap the two looks back and forth.
                    if phase != .idle {
                        settle?.cancel(); settle = nil
                        if !scrolling { scrolling = true }
                    } else if scrolling, settle == nil {
                        settle = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            guard !Task.isCancelled else { return }
                            scrolling = false; settle = nil
                        }
                    }
                }
        } else {
            content.environment(\.chipStyle, ChipStyle.grid(scrolling: true))     // no scroll phase: baked chips
        }
    }
}

/// The label that rides beside the scroll bar thumb while the grid scrolls: where in the library you are. Its own
/// observable object, read by the label alone, so the grid doesn't redraw as the offset changes.
@MainActor @Observable
final class ScrubState {
    var label: String?
    var thumbY: CGFloat = 0
    var visible = false
    @ObservationIgnored var index: (stamp: Int, key: Int, value: ScrubIndex)?
    @ObservationIgnored private var hide: Task<Void, Never>?
    /// FUJI_CULL_SNAPSHOT_SCRUB=1 keeps it showing, for the self-drawn screenshot.
    @ObservationIgnored var lastOffset: CGFloat = 0
    @ObservationIgnored var lastContent: CGFloat = 0
    /// The grid's, for the self-snapshot's report.
    static weak var current: ScrubState?
    /// When the grid last moved, and whether it is moving now (it moved within the last 0.3 s): work that would redraw the
    /// grid waits for it to be still, as it does for a window being resized.
    nonisolated(unsafe) static var lastMoved: CFTimeInterval = 0
    nonisolated static var isScrolling: Bool { CACurrentMediaTime() - lastMoved < 0.3 }
    @ObservationIgnored let pinned = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT_SCRUB"] != nil

    /// Shown while the person scrolls (wheel, trackpad, scroll bar), not while the grid scrolls itself to follow the
    /// selection from the arrow keys: that would flash the label at every step. It goes a moment after the scrolling does.
    @available(macOS 15, *)
    func phase(_ p: ScrollPhase) {
        switch p {
        case .interacting, .decelerating:
            hide?.cancel(); hide = nil
            if !visible { withAnimation(.easeOut(duration: 0.15)) { visible = true } }
        case .idle:
            guard visible, hide == nil, !pinned else { return }
            hide = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { self.visible = false }
                self.hide = nil
            }
        default: break      // tracking (a touch that hasn't moved) and animating (the grid following the selection)
        }
    }

    func update(offset: CGFloat, content: CGFloat, view: CGFloat, stamp: Int, key: Int, index make: () -> ScrubIndex) {
        guard view > 0, content > 0 else { return }
        if abs(offset - lastOffset) > 0.5 { ScrubState.lastMoved = CACurrentMediaTime() }
        ScrubState.current = self; lastOffset = offset; lastContent = content
        if index?.stamp != stamp || index?.key != key { index = (stamp, key, make()) }
        // The row at the top edge. In points against the rows' own heights: the lazy grid's reported height is an
        // estimate that moves as rows are built (the scroll bar goes by it, so it is no measure of the dates).
        let total = index?.value.total ?? 0
        let top = total > 0 ? min(max(Double(offset) / total, 0), 1) : 0
        let text = index?.value.label(at: top)
        if text != label { label = text }
        let y = CGFloat(ScrollThumb.center(offset: Double(offset), content: Double(content), view: Double(view)))
        let clamped = min(max(y, 18), max(18, view - 18))
        if abs(clamped - thumbY) > 0.25 { thumbY = clamped }
    }
}

/// Makes the grid report its scroll position to `state`, and draws the label over it. Before macOS 15 there is no
/// scroll position to read, and the grid stays as it was.
struct GridScrubLabel: ViewModifier {
    let state: ScrubState
    let stamp: Int
    let key: Int
    let index: () -> ScrubIndex

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .onScrollGeometryChange(for: ScrubSample.self) { g in
                    ScrubSample(offset: g.contentOffset.y + g.contentInsets.top, content: g.contentSize.height, view: g.containerSize.height)
                } action: { _, s in
                    state.update(offset: s.offset, content: s.content, view: s.view, stamp: stamp, key: key, index: index)
                }
                .onScrollPhaseChange { _, phase in state.phase(phase) }
        } else {
            content
        }
    }
}

struct ScrubSample: Equatable { var offset: CGFloat, content: CGFloat, view: CGFloat }

/// The label itself: a small glass capsule on the thumb's level, left of the scroll bar. It takes no clicks, adds
/// no height or width to the grid (an overlay), and goes with Reduce Motion as a fade only, as it never moves in
/// any other way than the scroll bar does.
struct ScrubBadge: View {
    let state: ScrubState
    static let height: CGFloat = 26

    var body: some View {
        // Read here, in the body, where the change is tracked (a layout closure isn't).
        let y = state.thumbY
        if let text = state.label {
            Text(text)
                .font(.callout.weight(.medium)).monospacedDigit()
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: ScrubBadge.height)
                .scrubSurface()
                .padding(.trailing, 22)                              // clear of the scroll bar
                .offset(y: y - ScrubBadge.height / 2)       // centred on the thumb
                .opacity(state.visible || state.pinned ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)      // the grid's own headings say where you are to VoiceOver
        }
    }
}

extension View {
    /// Liquid Glass for a control floating over the grid; the thin material before macOS 26, and in a self-drawn
    /// snapshot, which can't render glass.
    @ViewBuilder func scrubSurface() -> some View {
        if #available(macOS 26, *), !SelfSnapshot.drawsItself {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

struct GridPane: View {
    @EnvironmentObject var model: CullModel
    /// Only the tiles of a burst take part (see PileMatch), by photo id: a stack's frames come out of (and go back
    /// into) its cover. A plain photo that moves to another row is just laid out there.
    @Namespace private var pile
    private let tile: CGFloat = 210, gap: CGFloat = 10
    /// The grid's width while the details panel is closed. As in the Finder, opening the panel doesn't reflow the
    /// grid: it keeps this width and the area scrolls sideways instead.
    /// Kept by the model, not here, so it survives the grid being taken out for full screen and put back (which
    /// would otherwise reflow it to the narrower width while the panel is open).
    private var settledWidth: CGFloat { get { model.gridSettledWidth } nonmutating set { model.gridSettledWidth = newValue } }
    /// Where the tiles on screen are, for a drag that selects what it covers.
    @State private var tileFrames = TileFrames()
    /// The selection rectangle being dragged, in the grid's own coordinates, and what was selected when it started.
    @State private var marquee: CGRect?
    @State private var marqueeBase: Set<String> = []
    /// True while the drag is under way; SwiftUI resets it when the drag ends or is cancelled (the window loses
    /// focus mid-drag), which onEnded alone doesn't see.
    @GestureState private var dragging = false
    /// Where the grid is scrolled to, for the label beside the scroll bar.
    @State private var scrub = ScrubState()
    /// Bumped when the settled width is set on purpose while the body isn't about to run again (it is no longer published,
    /// so writing it doesn't redraw the grid): Fit Photos to Window with the details panel open.
    @State private var settleStamp = 0

    var body: some View {
        GeometryReader { geo in
            let _ = settleStamp
            let width = (model.showInfo || model.panelClosing) ? max(geo.size.width, settledWidth) : geo.size.width
            let cols = max(1, Int((width - 2 * gap + gap) / (tile + gap)))
            let tileWidth = max(100, floor((width - 2 * gap - CGFloat(cols - 1) * gap) / CGFloat(cols)))
            let sections = model.sections(cols: cols)
            let leads = Self.leads(sections)
            ScrollViewReader { proxy in
                let sideways = !model.panelClosing && width > geo.size.width + 0.5
                ScrollView(sideways ? [.vertical, .horizontal] : .vertical) {
                    LazyVStack(alignment: .leading, spacing: gap) {
                        ForEach(sections) { section in
                            if leads.contains(section.id), let part = model.parts.first(where: { $0.part == section.part }) {
                                partHeader(part).id("part:" + section.id)
                            }
                            if let day = section.day {
                                DayHeader(day: day, count: section.count).id(section.id)
                            }
                            ForEach(section.items) { item in
                                switch item {
                                case .row(let entries):
                                    row(entries, tileWidth: tileWidth).id(item.id)
                                case .stack(let key, let rows):
                                    StackGroup(frames: rows.flatMap { $0 }.map(\.id), selection: model.selection, onClose: { toggle(key) }) {
                                        VStack(alignment: .leading, spacing: gap) {
                                            ForEach(rows, id: \.first?.id) { r in
                                                row(r, tileWidth: tileWidth).id("stackrow:" + (r.first?.id ?? ""))
                                            }
                                        }
                                    }
                                    .id(item.id)
                                    .transition(.opacity)
                                }
                            }
                        }
                    }
                    .padding(gap)
                    .frame(width: width, alignment: .leading)
                    .coordinateSpace(.named(TileFrames.space))
                    // The space between tiles takes a drag too, so a selection rectangle can start anywhere.
                    .contentShape(Rectangle())
                    .overlay(alignment: .topLeading) {
                        if let r = marquee {
                            // The Finder's selection rectangle: a light wash of the accent colour with a fine edge.
                            Rectangle().fill(Color.accentColor.opacity(0.14))
                                .overlay(Rectangle().strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1))
                                .frame(width: r.width, height: r.height)
                                .offset(x: r.minX, y: r.minY)
                                .allowsHitTesting(false)
                        }
                    }
                    .simultaneousGesture(marqueeDrag)
                    // Every tap on the grid reaches this (the grid's shape takes the gaps too); one that a tile took
                    // has counted itself in `tileTaps` by the end of the same event, so what is left is a tap on empty
                    // space. Needs no tile places, so it works wherever the grid scrolls and reflows. (A layer
                    // behind the tiles never got the tap: the grid's own shape claims it first.)
                    .simultaneousGesture(TapGesture().onEnded {
                        let taps = model.tileTaps
                        DispatchQueue.main.async {
                            DragLog.write("grid tap: tile took it \(model.tileTaps != taps)")
                            if model.tileTaps == taps { model.clickEmpty() }
                        }
                    })
                    .onChange(of: dragging) { _, now in if !now { endMarquee() } }
                }
                .modifier(GridChips())
                .modifier(GridScrubLabel(state: scrub, stamp: model.layoutStamp, key: Int(tileWidth) * 1000 + cols) {
                    scrubIndex(sections, leads: leads, tileWidth: tileWidth)
                })
                // A new scroll view when sideways scrolling comes or goes: changing the axes of the same one kept its
                // sideways offset, so after Fit Photos to Window the grid sat shifted right, half under the panel.
                .id(sideways)
                .onAppear {   // not again on each new scroll view
                    FileDragSource.shared.watch()
                    if settledWidth == 0 || (!model.showInfo && !model.panelClosing) { settledWidth = geo.size.width }
                }
                .onChange(of: geo.size.width) { _, w in if !model.showInfo && !model.panelClosing { settledWidth = w } }
                .onChange(of: model.panelClosing) { _, closing in
                    if !closing && !model.showInfo { settledWidth = geo.size.width }   // slid out: the width it ended at
                }
                .onChange(of: model.refit) { _, _ in settledWidth = geo.size.width; settleStamp &+= 1 }   // like the Finder's Clean Up
                // On the next turn, against the layout as it is then: a stack opened by the same change (revealSelection)
                // has no rows to scroll to yet.
                // Animated for a step to a nearby photo only: an animated scroll to a far row of the lazy grid stops short.
                .onChange(of: model.selection) { old, new in
                    guard !model.marqueeActive else { return }     // the drag is choosing; the grid stays put
                    DispatchQueue.main.async {
                        guard let a = anchor(in: model.sections(cols: cols)) else { return }
                        let ids = model.shownIDs
                        if !model.arrowRepeating, let o = old, let n = new, let i = ids.firstIndex(of: o), let j = ids.firstIndex(of: n), abs(i - j) <= 2 * cols {
                            withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(a) }
                        } else {
                            proxy.scrollTo(a)
                        }
                    }
                }
                // When the parts change under the selection (another New Photos style, Sorted Earlier folded), the
                // scroll offset is left where it was, often past the end: bring the selection back.
                .onChange(of: model.partsKey) { _, _ in
                    DispatchQueue.main.async {
                        if let a = anchor(in: model.sections(cols: cols)) { proxy.scrollTo(a, anchor: .center) }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: SelfSnapshot.scrub)) { n in
                    // Snapshots only: scroll to the row that share of the way down the rows.
                    guard let f = n.object as? Double else { return }
                    let ids = sections.flatMap { $0.items.map(\.id) }
                    if !ids.isEmpty { proxy.scrollTo(ids[min(ids.count - 1, Int(Double(ids.count) * f))], anchor: .top) }
                }
                .onAppear { model.columns = cols; if let a = anchor(in: sections) { proxy.scrollTo(a, anchor: .center) } }
                .onChange(of: cols) { _, c in model.columns = c }
            }
        }
        // Over the grid's own frame, so it is placed against the window's edge, whatever the scroll view lays out inside.
        .overlay(alignment: .topTrailing) { ScrubBadge(state: scrub) }
    }

    /// The grid's rows with about how tall each is and the date it shows, for the label that names where the scroll
    /// bar is. Heights are in points, as the grid lays them out (a tile, its caption line and the gap); a few points
    /// off per row only moves the label by a row or two over a day.
    private func scrubIndex(_ sections: [GridLayout.Section], leads: Set<String>, tileWidth: CGFloat) -> ScrubIndex {
        let row = Double(tileWidth * 2 / 3 + 28 + gap)
        func date(_ e: Stacks.Entry?) -> Date? {
            guard let id = e?.photos.first ?? e?.id, let d = model.photo(id)?.date, d != .distantPast else { return nil }
            return d
        }
        var rows: [(weight: Double, date: Date?)] = []
        for s in sections {
            if leads.contains(s.id) { rows.append((56, nil)) }
            if s.day != nil { rows.append((38, s.day)) }
            if s.items.isEmpty { rows.append((36, nil)) }       // a folded part
            for item in s.items {
                switch item {
                case .row(let e): rows.append((row, date(e.first)))
                case .stack(_, let r): rows.append((row * Double(r.count) + 36, date(r.first?.first)))
                }
            }
        }
        return ScrubIndex(rows)
    }

    /// The first section of each part of a split grid, where the part's heading goes.
    private static func leads(_ sections: [GridLayout.Section]) -> Set<String> {
        var out = Set<String>(), last: GridLayout.Part?
        for s in sections where s.part != nil {
            if s.part != last { out.insert(s.id); last = s.part }
        }
        return out
    }

    @ViewBuilder private func partHeader(_ part: GridPart) -> some View {
        switch (part.part, model.newStyle) {
        case (.new?, .divider) where model.sortOrder == .oldestFirst: NewLine(count: part.count)
        case (.new?, .divider): EmptyView()      // newest first: the line comes after the new photos
        case (.sorted?, .divider):      // newest first: the new photos are above, the line closes them off
            NewLine(count: model.parts.first { $0.part == .new }?.count ?? 0, above: true)
        case (.new?, _): NewHeader(count: part.count)
        case (.sorted?, .sections): SortedHeader(count: part.count, folded: part.folded)
        default: EmptyView()     // in the divider style the sorted photos come first, under no heading
        }
    }

    /// One row of tiles, left-aligned, each `tileWidth` wide, so rows in and out of a stack line up column for column.
    private func row(_ entries: [Stacks.Entry], tileWidth: CGFloat) -> some View {
        HStack(alignment: .top, spacing: gap) {
            ForEach(entries) { entry in tileView(entry).frame(width: tileWidth) }
        }
    }

    @ViewBuilder private func tileView(_ entry: Stacks.Entry) -> some View {
        if let p = model.photo(entry.id) {
            Tile(photo: p, mark: model.marks[p.id], selected: model.isSelected(p.id),
                 uploading: entry.photos.contains { id in model.photo(id).map(model.isUploading) ?? false },
                 hint: model.hints[p.id],
                 cloud: SyncSummary.worst(entry.photos.compactMap { model.cloud[$0] }),
                 stack: tileStack(entry),
                 edited: model.toEdit.contains(p.id) ? Review.isEdited(p) : nil,
                 onStack: { toggle(stackKey(entry)) })
                .equatable()
                // A closed stack holds its other frames' places under the cover: opening deals them out from here.
                .background {
                    if case .stack(let cover, let frames, _) = entry {
                        ZStack {
                            ForEach(frames.filter { $0 != cover }, id: \.self) { f in
                                Color.clear.matchedGeometryEffect(id: f, in: pile)
                            }
                        }
                    }
                }
                .modifier(PileMatch(id: p.id, entry: entry, pile: pile))
                .task { model.requestSharpness(p) }
                // Select on the first click at once, as the Finder does: a plain single-tap gesture
                // next to a double-tap one waits out the double-click interval before it fires.
                .onTapGesture(count: 2) { model.tileTaps &+= 1; model.deselectAll(); model.selection = p.id; model.loupe = true }
                .simultaneousGesture(TapGesture().onEnded { model.tileTaps &+= 1; model.click(p.id) })
                .simultaneousGesture(fileDrag(p.id))
                .contextMenu { TileMenu(id: p.id) }
                .modifier(ReportsFrame(id: p.id, store: tileFrames))
        }
    }

    /// A drag over the grid selects the tiles it covers, as in the Finder: with ⌘ or Shift held it adds them to the
    /// selection. Only tiles laid out on screen (and just around it) are hit: the grid doesn't scroll by itself.
    private var marqueeDrag: some Gesture {
        // Longer than the tiles' own file drag (8), so a drag that starts on a tile is theirs even when the tile's
        // place isn't known: by then the file drag is under way and this one stands down.
        DragGesture(minimumDistance: 10, coordinateSpace: .named(TileFrames.space))
            .updating($dragging) { _, state, _ in state = true }
            .onChanged { v in
                if marquee == nil {
                    // A drag that starts on a tile carries its file out (see fileDrag) instead.
                    guard !FileDragSource.shared.live, !fileDragStartsOnTile(v.startLocation) else { return }
                    let mods = NSEvent.modifierFlags
                    marqueeBase = mods.contains(.command) || mods.contains(.shift) ? model.selectionForMarquee : []
                    model.marqueeActive = true
                }
                let r = CGRect(x: min(v.startLocation.x, v.location.x), y: min(v.startLocation.y, v.location.y),
                               width: abs(v.location.x - v.startLocation.x), height: abs(v.location.y - v.startLocation.y))
                marquee = r
                model.selectByMarquee(base: marqueeBase, hit: tileFrames.hit(r))
            }
            .onEnded { _ in endMarquee() }
    }

    /// A drag that starts on a tile carries the photo's file (the selection's, when the tile is part of it) to other
    /// apps, as the Finder does for files. It is copy-only: nothing is moved. Needs the tiles' places (macOS 15+),
    /// without them a drag over a tile still draws the selection rectangle.
    private func fileDrag(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(TileFrames.space))
            .onChanged { _ in
                guard !FileDragSource.shared.live, !tileFrames.frames.isEmpty else {
                    DragLog.write("tile drag \(id): live \(FileDragSource.shared.live), frames \(tileFrames.frames.count)")
                    return
                }
                let urls = model.dragOutFiles(from: id, preferRaw: NSEvent.modifierFlags.contains(.option))
                FileDragSource.shared.begin(urls)
            }
    }

    /// Whether a drag began on a tile (its place is known, macOS 15 and later).
    private func fileDragStartsOnTile(_ p: CGPoint) -> Bool { !tileFrames.frames.isEmpty && tileFrames.contains(p) }

    /// The drag finished or was cancelled: the rectangle goes, and clicks count again.
    private func endMarquee() {
        marquee = nil
        // The tap that ends the drag comes in the same event: it must still see the drag.
        DispatchQueue.main.async { model.marqueeActive = false }
    }

    private func toggle(_ key: String) { withAnimation(Motion.stack) { model.toggleStack(key) } }

    /// The row the selection is on, for scrolling to it (rows are what the lazy stack can scroll to).
    private func anchor(in sections: [GridLayout.Section]) -> String? {
        guard let id = model.selectedEntry?.id ?? model.selection else { return nil }
        for s in sections {
            for item in s.items {
                switch item {
                case .row(let e): if e.contains(where: { $0.id == id }) { return item.id }
                case .stack(_, let rows):
                    if let r = rows.first(where: { $0.contains { $0.id == id } }) { return "stackrow:" + (r.first?.id ?? "") }
                }
            }
        }
        return nil
    }

    private func tileStack(_ e: Stacks.Entry) -> TileStack? {
        switch e {
        case .stack(let cover, let frames, _):
            return .closed(count: frames.count, summary: Stacks.summary(frames: frames, cover: cover, marks: model.marks))
        case .photo, .frame: return nil     // an open stack's frames are shown by the group around them
        }
    }

    private func stackKey(_ e: Stacks.Entry) -> String {
        switch e {
        case .photo: return ""
        case .stack(_, _, let k), .frame(_, _, _, let k): return k
        }
    }
}

/// Where each tile on screen is, in the grid's coordinates, for the selection rectangle. Not observed: tiles write
/// here as they are laid out (a lazy grid lays out what is on screen and a little around it), and leave as they go.
final class TileFrames {
    static let space = "cull.grid"
    var frames: [String: CGRect] = [:]
    private var owners: [String: UUID] = [:]

    /// A tile reports its place. `owner` is the one view instance: when a lazy grid replaces a tile's view (a stack
    /// opening, rows shifting), the new instance can report before the old one disappears, and the old one's exit must
    /// not erase the new one's place: that left whole tiles "not there", so a drag on them drew the selection rectangle.
    func set(_ id: String, _ r: CGRect, owner: UUID) { frames[id] = r; owners[id] = owner }
    func remove(_ id: String, owner: UUID) {
        guard owners[id] == owner else { return }
        frames[id] = nil; owners[id] = nil
    }

    func contains(_ p: CGPoint) -> Bool { frames.values.contains { $0.contains(p) } }

    /// The tiles the rectangle touches, top to bottom.
    func hit(_ r: CGRect) -> [String] {
        frames.filter { $0.value.intersects(r) }.sorted { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }.map(\.key)
    }
}

/// A few lines about drags and clicks in the grid, written only while `defaults write <app id> debugDrag -bool YES`
/// is set, to ~/Library/Application Support/FujiCull/drag-debug.log. For finding out why a gesture did nothing.
enum DragLog {
    static func write(_ s: @autoclosure () -> String) {
        guard UserDefaults.standard.bool(forKey: "debugDrag"),
              let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("FujiCull")
        else { return }
        let line = "\(Date().formatted(.iso8601)) \(s())\n"
        let url = dir.appendingPathComponent("drag-debug.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }
}

/// Starts the drag of files out of the grid, with AppKit: SwiftUI's own drag carries one item only. Copy only, so a
/// drop onto a folder of the same disk copies instead of moving. The files are the photos' own: never touched.
final class FileDragSource: NSObject, NSDraggingSource {
    static let shared = FileDragSource()
    private(set) var live = false
    /// The latest left-button event of the app: a drag session needs the mouse event that starts it. SwiftUI may
    /// call a gesture back after the event has been handled, when NSApp.currentEvent is already something else
    /// (the drag then silently never started), so the events are noted as they arrive.
    private var lastMouse: NSEvent?
    private var monitor: Any?

    /// Starts noting mouse events; called once when the grid appears.
    func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] e in
            self?.lastMouse = e
            return e
        }
    }

    func begin(_ urls: [URL]) {
        let current = NSApp.currentEvent.flatMap { $0.type == .leftMouseDragged ? $0 : nil }
        guard !urls.isEmpty, let event = current ?? lastMouse, NSEvent.pressedMouseButtons & 1 != 0,
              let view = event.window?.contentView else {
            DragLog.write("begin refused: urls \(urls.count), event \(String(describing: (NSApp.currentEvent ?? lastMouse)?.type.rawValue)), pressed \(NSEvent.pressedMouseButtons)")
            return
        }
        DragLog.write("begin: \(urls.count) files, from \(current == nil ? "noted" : "current") event")
        let at = view.convert(event.locationInWindow, from: nil)
        let items = urls.enumerated().map { i, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let side: CGFloat = 96
            let icon: NSImage
            if i < 3, let thumb = Self.thumbnail(url, side: side) { icon = thumb } else { icon = NSWorkspace.shared.icon(forFile: url.path) }
            let size = icon.size
            let o = CGFloat(min(i, 3)) * 6
            item.setDraggingFrame(NSRect(x: at.x - size.width / 2 + o, y: at.y - size.height / 2 - o, width: size.width, height: size.height), contents: icon)
            return item
        }
        live = true
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    /// A small picture of the photo for under the pointer; nil for a RAW or anything ImageIO can't scale quickly.
    private static func thumbnail(_ url: URL, side: CGFloat) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceThumbnailMaxPixelSize: side * 2,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let w = CGFloat(cg.width) / 2, h = CGFloat(cg.height) / 2
        return NSImage(cgImage: cg, size: NSSize(width: w, height: h))
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { live = false }
}

/// A tile tells TileFrames where it is (macOS 15 and later; without it the drag selects nothing, clicks still do).
struct ReportsFrame: ViewModifier {
    let id: String
    let store: TileFrames
    @State private var owner = UUID()
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TileFrames.space)) } action: { store.set(id, $0, owner: owner) }
                .onDisappear { store.remove(id, owner: owner) }
        } else {
            content
        }
    }
}

/// Only photos that are, or hold, a burst take part in the pile animation of opening and closing a stack: every
/// other tile in the namespace made each layout pass slower for no gain.
struct PileMatch: ViewModifier {
    let id: String
    let entry: Stacks.Entry
    let pile: Namespace.ID
    func body(content: Content) -> some View {
        switch entry {
        case .photo: content
        case .stack, .frame: content.matchedGeometryEffect(id: id, in: pile)
        }
    }
}

/// A tile's context menu, as the Finder's: for the whole selection when the tile is in it, else for that tile alone
/// (it is selected first). The same marks as the keys and the Photo menu.
struct TileMenu: View {
    @EnvironmentObject var model: CullModel
    let id: String

    private func run(_ action: @escaping () -> Void) -> () -> Void {
        { model.prepareContext(id); action() }
    }

    var body: some View {
        let many = model.bulk && model.isSelected(id)
        // No symbols beside the commands: macOS 27's menus (and its HIG) keep icons for the few items a symbol
        // makes clearer, and a column of them beside every mark only slowed reading. With several photos selected,
        // the menu says so in a section heading, as the Finder's does, rather than in a disabled item.
        if many {
            Section("\(model.selectedPhotoIDs.count.formatted()) Photos Selected") { marks }
        } else {
            marks
        }
        Divider()
        Button("Add to or Remove from To Edit", action: run { model.toggleEdit() })
        Divider()
        Button("Mark as Sorted", action: run { model.markSelection(sorted: true) })
        Button("Mark as New", action: run { model.markSelection(sorted: false) })
        Divider()
        Button("Show in Finder", action: run { model.showInFinder() })
        if many {
            Divider()
            Button("Deselect All") { model.deselectAll() }
        }
    }

    @ViewBuilder private var marks: some View {
        Button("Keep Both", action: run { model.mark(.pick) })
        Button("Delete JPEG and RAW", action: run { model.mark(.reject) })
        Button("Keep JPEG Only", action: run { model.mark(.jpegOnly) })
        Button("Keep RAW Only", action: run { model.mark(.rawOnly) })
        Button("Clear Mark", action: run { model.mark(nil) })
    }
}

/// A day's heading in the grid, as Photos heads its days: Today, Yesterday, else the date, and how many photos.
struct DayHeader: View {
    let day: Date
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
            Text("\(count.formatted()) photo\(count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.top, 8).padding(.bottom, 0).padding(.horizontal, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private var title: String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        let sameYear = cal.isDate(day, equalTo: Date(), toGranularity: .year)
        return sameYear ? day.formatted(.dateTime.weekday(.wide).day().month(.wide))
                        : day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

// MARK: New and sorted photos

/// A small progress ring with two lines beside it, as the toolbar shows how far the sorting has got: the count in the
/// primary line and what it counts under it, in the secondary style.
struct RingProgress: View {
    let done: Int
    let total: Int
    let caption: String

    private var fraction: Double { total > 0 ? min(1, Double(done) / Double(total)) : 0 }

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle().stroke(.quaternary, lineWidth: 3.5)
                Circle().trim(from: 0, to: max(0.001, fraction))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 24, height: 24)
            .animation(.easeInOut(duration: 0.3), value: fraction)
            VStack(alignment: .leading, spacing: 0) {
                Text(done == total ? "All \(total.formatted())" : "\(done.formatted()) of \(total.formatted())")
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done) of \(total) \(caption)")
    }
}

/// The progress in the window's toolbar, left of Sort and View: sorted new photos, or edited photos in To Edit. A click
/// opens a popover with the numbers behind it, as the Finder's and Safari's progress items open theirs.
struct ToolbarProgress: View {
    @EnvironmentObject var model: CullModel
    @State private var showing = false

    var body: some View {
        // The same place in the grid and in full screen.
        if model.filter == .toEdit {
            let e = model.editProgress
            button(RingProgress(done: e.done, total: e.total, caption: "edited"))
        } else {
            let p = model.sortProgress
            if p.total > 0 { button(RingProgress(done: p.done, total: p.total, caption: "new sorted")) }
        }
    }

    private func button(_ ring: RingProgress) -> some View {
        Button { showing.toggle() } label: { ring.padding(.horizontal, 4).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help("Show details")
            .accessibilityHint("Shows the details")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                ProgressPopover(dismiss: { showing = false }).environmentObject(model)
            }
    }
}

/// What the toolbar's ring counts, in full: a heading with the fraction, a bar, one line on what counts, then the
/// folder's marks, each a button that shows those photos. Laid out as a small inspector, 16 pt margins.
struct ProgressPopover: View {
    @EnvironmentObject var model: CullModel
    let dismiss: () -> Void

    var body: some View {
        let editing = model.filter == .toEdit
        let p = editing ? model.editProgress : model.sortProgress
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(editing ? "Editing" : "Sorting new photos").font(.headline)
                Text(editing ? "\(p.done.formatted()) of \(p.total.formatted()) edited"
                             : "\(p.done.formatted()) of \(p.total.formatted()) sorted, \((p.total - p.done).formatted()) to go")
                    .monospacedDigit().foregroundStyle(.secondary)
                ProgressView(value: Double(p.done), total: Double(max(1, p.total)))
                    .progressViewStyle(.linear)
            }
            Text(editing
                 ? "A photo counts as edited once an Affinity, TIFF or PSD file with its name sits next to it."
                 : "New photos are the ones imported since you last sorted. A photo is sorted once you mark it Keep, delete or To Edit. Looking at it isn't enough.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                Text("In this folder").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                ForEach([Filter.unmarked, .picks, .removing, .toEdit], id: \.self) { f in
                    row(f)
                }
            }
            if !editing, p.done < p.total {
                HStack {
                    Spacer()
                    Button("Mark All as Sorted") { model.markAllSorted(); dismiss() }
                        .help("Every photo here counts as sorted. Photos imported from now on show as new.")
                }
            }
        }
        .padding(16)
        .frame(width: 300)
    }

    private func row(_ f: Filter) -> some View {
        Button { model.filter = f; dismiss() } label: {
            HStack(spacing: 8) {
                Image(systemName: f.symbol).frame(width: 18).foregroundStyle(f == .removing ? Color.red : Color.secondary)
                Text(f.rawValue)
                Spacer(minLength: 8)
                Text(model.count(f).formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show \(f.phrase(model.count(f)))")
    }
}

/// The new photos' heading, first in the grid ("sections" style): a section header as Photos and Mail have them, a title
/// with its count and a plain text button at the trailing edge (Mail's "Mark All as Read"). The accent colour is the
/// one thing that sets it apart from the day headings below.
struct NewHeader: View {
    @EnvironmentObject var model: CullModel
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("New").font(.title2.weight(.bold)).foregroundStyle(Color.accentColor)
            Text("\(count.formatted()) photo\(count == 1 ? "" : "s") imported since you last sorted")
                .font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Button("Mark All as Sorted") { model.markAllSorted() }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor).font(.callout)
                .help("You're done with these: they join the sorted photos, and only the next card's photos show as new")
        }
        .padding(.horizontal, 2).padding(.top, 2)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel("New: \(count) photos imported since you last sorted")
    }
}

/// The sorted photos' heading under the new ones ("sections" style): folded by default, a click shows them.
struct SortedHeader: View {
    @EnvironmentObject var model: CullModel
    let count: Int
    let folded: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().padding(.top, 10)
            Button { withAnimation(Motion.stack) { model.showSorted.toggle() } } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(folded ? 0 : 90))
                        .accessibilityHidden(true)
                    Text("Sorted Earlier").font(.title3.weight(.semibold))
                    Text("\(count.formatted()) photo\(count == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Text(folded ? "Show" : "Hide").font(.callout).foregroundStyle(.tint)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 2)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The new photos' line ("divider" style): time order is kept, and a wavy accent line marks where the photos you
/// haven't sorted yet begin, as Messages marks where unread messages start.
struct NewLine: View {
    @EnvironmentObject var model: CullModel
    let count: Int
    /// The new photos are above the line (newest first) and not below it.
    var above = false

    var body: some View {
        HStack(spacing: 10) {
            Wave().stroke(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 1, lineCap: .round)).frame(width: 28, height: 3)
            // The arrow says what the line means: everything from here down is new.
            Label("New · \(count.formatted()) photo\(count == 1 ? "" : "s")", systemImage: above ? "arrow.up" : "arrow.down")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(Color.accentColor))
                .fixedSize()
            Wave().stroke(Color.accentColor.opacity(0.65), style: StrokeStyle(lineWidth: 1, lineCap: .round)).frame(height: 3)
            // A soft tint of the line's blue, the same height as the pill: part of the divider, not a grey control on it.
            Button { model.markAllSorted() } label: {
                HStack(spacing: 5) {
                    // A box of its own (not the text's metrics), measured on screen: the symbol draws its circle a
                    // little inside its box, so a 15 pt box gives a 14 pt circle. In the capsule's fixed 22 pt height
                    // and 4 pt in from its end, the circle is concentric with the capsule's round end, 4 pt from it
                    // on the left, top and bottom.
                    Image(systemName: "checkmark.circle").resizable().scaledToFit().frame(width: 15, height: 15)
                        .offset(y: -0.5)   // one pixel up: the gap below it was a little smaller than above
                    Text("Mark All as Sorted").offset(y: 0.5)   // measured: the text sat 0.5 pt above the circle
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.accentColor)
                .padding(.leading, 4).padding(.trailing, 10).frame(height: 22)
                .background(Capsule().fill(Color.accentColor.opacity(0.14)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).fixedSize()
            .help("You're done with these: they join the sorted photos, and only the next card's photos show as new")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("New photos start here: \(count)")
    }
}

/// A gentle wave across the rect, for the New line.
struct Wave: Shape {
    var wavelength: CGFloat = 12
    func path(in r: CGRect) -> Path {
        var p = Path()
        let a = r.height / 2, mid = r.midY
        p.move(to: CGPoint(x: r.minX, y: mid))
        var x = r.minX
        while x <= r.maxX {
            p.addLine(to: CGPoint(x: x, y: mid + a * sin((x - r.minX) / wavelength * 2 * .pi)))
            x += 1
        }
        return p
    }
}

/// An open stack: its frames on rows of their own, inside one shared, slightly lighter panel headed with what the
/// burst is, so they read as one burst and not as loose photos. The panel reaches into the grid's margins, so
/// the frames stay on the grid's columns.
struct StackGroup<Content: View>: View {
    @EnvironmentObject var model: CullModel
    let frames: [String]
    /// The selected photo: when it is one of the frames, the panel is outlined in the accent colour and its heading
    /// says which frame, so it is clear that the arrows are walking inside this burst.
    let selection: String?
    let onClose: () -> Void
    private var current: Int? { selection.flatMap { frames.firstIndex(of: $0) } }
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "square.stack.3d.down.right.fill")
                    .foregroundStyle(current == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                Text("Burst").fontWeight(.semibold)
                if let i = current {
                    Text("frame \(i + 1) of \(frames.count)").fontWeight(.medium).foregroundStyle(.tint).monospacedDigit()
                }
                Text(detail).foregroundStyle(.secondary).monospacedDigit()
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Label("Stack", systemImage: "rectangle.compress.vertical")
                }
                .buttonStyle(.accessoryBar)
                .help("Put the frames back into one stack (S)")
            }
            .font(.system(size: 12))
            .padding(.horizontal, 2)
            content
        }
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(current == nil ? AnyShapeStyle(Color.primary.opacity(0.05)) : AnyShapeStyle(Color.accentColor.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(current == nil ? Color.primary.opacity(0.1) : Color.accentColor.opacity(0.7),
                                  lineWidth: current == nil ? 1 : 1.5))
                .padding(.horizontal, -8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Burst of \(frames.count) photos")
    }

    /// "6 photos · 14:32:07 – 14:32:12 · 2 to remove · 1 kept"
    private var detail: String {
        var parts = ["\(frames.count) photos"]
        let dates = frames.compactMap { model.photo($0)?.date }
        if let a = dates.min(), let b = dates.max() {
            let t = Date.FormatStyle(date: .omitted, time: .standard)
            parts.append(a == b ? a.formatted(t) : "\(a.formatted(t)) – \(b.formatted(t))")
        }
        let s = Stacks.summary(frames: frames, cover: "", marks: model.marks)
        if s.removing > 0 { parts.append("\(s.removing) to remove") }
        if s.picks > 0 { parts.append("\(s.picks) kept") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Full resolution (loupe)

/// What the loupe shows: an image and the size of the full photo it stands for, so a quick preview and the full
/// image sit at the same scale and zoom doesn't jump when the full one arrives.
struct LoupeImage {
    let image: CGImage
    let fullSize: CGSize      // pixels, upright
    let isFull: Bool
    let isRAW: Bool
}

final class FullImages: @unchecked Sendable {
    static let shared = FullImages()
    private let cache = NSCache<NSString, CGImage>()
    // ~100 MB each at 26 MP: the photo on screen and its neighbours, and never more than ~600 MB in all.
    init() { cache.countLimit = 6; cache.totalCostLimit = 600 << 20 }

    static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let o = p[kCGImagePropertyOrientation] as? Int ?? 1
        return o >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// The whole JPEG, upright, at full resolution.
    func jpeg(_ url: URL) async -> CGImage? {
        let key = "jpeg:\(url.path)@\(EditGenerations.shared.generation(url))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let size = FullImages.pixelSize(url) else { return nil }
            // The thumbnail call at the full size is the simplest way to get the image with its orientation applied.
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(size.width, size.height)),
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value
        if let img { cache.setObject(img, forKey: key, cost: img.bytesPerRow * img.height) }
        return img
    }

    /// Where the camera focused, as its maker records it (FocusPoint.area: Fujifilm and Sony; nothing for others):
    /// from the JPEG, else from the RAW, but only if the RAW is already on this Mac: reading an online-only file
    /// would make Nextcloud download it. nil if not recorded.
    static func focusArea(jpeg: URL?, raw: URL?) -> FocusArea? {
        if let jpeg, let a = focusArea(in: jpeg) { return a }
        if let raw, isLocal(raw) { return focusArea(in: raw) }
        return nil
    }

    static func focusArea(in url: URL) -> FocusArea? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        return focusArea(url, properties: p)
    }

    /// The same, from properties already read (the details panel has them).
    static func focusArea(_ url: URL, properties p: [CFString: Any]) -> FocusArea? {
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        return FocusPoint.area(make: tiff[kCGImagePropertyTIFFMake] as? String,
                               model: tiff[kCGImagePropertyTIFFModel] as? String,
                               exifAux: p[kCGImagePropertyExifAuxDictionary] as? [String: Any],
                               makerFuji: p[kCGImagePropertyMakerFujiDictionary] as? [String: Any],
                               width: p[kCGImagePropertyPixelWidth] as? Int ?? 0,
                               height: p[kCGImagePropertyPixelHeight] as? Int ?? 0,
                               orientation: p[kCGImagePropertyOrientation] as? Int ?? 1) {
            guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? h.close() }
            return try? h.read(upToCount: SonyFocus.headBytes)
        }
    }

    /// False for a file whose content isn't on this Mac (SF_DATALESS: online only in Nextcloud), or that can't be read.
    static func isLocal(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0 else { return false }
        return st.st_flags & 0x4000_0000 == 0
    }

    /// Where the JPEG holds the most fine detail (normalised): F's fallback when no focus point was recorded.
    static func sharpestSpot(_ url: URL) -> CGPoint? {
        guard let g = gray1600(url) else { return nil }
        return Sharpness.sharpestSpot(gray: g.0, width: g.1, height: g.2, tile: 48)
    }

    /// The sharpness score of a JPEG, measured on a 1600-pixel version (fine enough to tell a missed focus).
    /// Where the subject is decides what is measured: the face nearest the camera's focus area, else a window
    /// around that area, else the whole frame (see Sharpness.region).
    /// Both scores: the whole frame's, and the subject's where a face or focus area was found. A burst is compared
    /// on one of them for every frame (Sharpness.effective), never a mix.
    static func sharpness(_ url: URL, raw: URL? = nil) -> (whole: Double, subject: Double?)? {
        guard let g = gray1600(url) else { return nil }
        let whole = Sharpness.score(gray: g.0, width: g.1, height: g.2, tile: 48)
        let focus = focusArea(jpeg: url, raw: raw)
        let faces = faceRects(gray: g.0, width: g.1, height: g.2)
        let subject = Sharpness.region(faces: faces, focus: focus).map { Sharpness.score(gray: g.0, width: g.1, height: g.2, region: $0) }
        return (whole, subject)
    }

    /// Faces Vision finds in the 8-bit luminance picture, normalised with a top-left origin.
    static func faceRects(gray: [UInt8], width w: Int, height h: Int) -> [CGRect] {
        guard let provider = CGDataProvider(data: Data(gray) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: img, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).map { f in
            let b = f.boundingBox          // Vision's origin is bottom-left
            return CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
        }
    }

    /// The JPEG, upright, at most 1600 pixels, as 8-bit luminance.
    static func gray1600(_ url: URL) -> ([UInt8], Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
              ] as CFDictionary) else { return nil }
        let w = img.width, h = img.height
        var gray = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = gray.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (gray, w, h) : nil
    }

    /// The RAW developed by macOS (neutral settings, not Fujifilm's film simulation). Reading it makes Nextcloud
    /// download the whole RAF, so it is only called when asked for.
    func raw(_ url: URL) async -> CGImage? {
        let key = "raw:\(url.path)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let filter = CIRAWFilter(imageURL: url), let out = filter.outputImage else { return nil }
            let ctx = CIContext(options: [.cacheIntermediates: false])
            return ctx.createCGImage(out, from: out.extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
        }.value
        if let img { cache.setObject(img, forKey: key, cost: img.bytesPerRow * img.height) }
        return img
    }
}

/// Draws a CGImage filling its bounds. Click toggles fit / 100% at the clicked point; drag pans.
final class ImageCanvas: NSView {
    var onClick: ((CGPoint) -> Void)?       // point normalised to 0...1 in the image
    private var downAt: NSPoint?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.magnificationFilter = .nearest   // past 100%, show pixels, not a blur
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }     // keys stay with the SwiftUI window

    func show(_ image: CGImage) { layer?.contents = image }

    /// The camera's focus point, drawn as a frame on the photo: the AF area's size if recorded, else a small square.
    var focus: FocusArea? { didSet { needsLayout = true } }
    /// Screen points per canvas point (the scroll view's magnification). The frame is drawn in screen points, so it
    /// keeps the same weight whatever the zoom: drawn in the photo's own units it was a 2 pt line shrunk to a fraction
    /// of a pixel in the fitted view of a 6240-pixel photo, nearly invisible on a large non-Retina display.
    var magnification: CGFloat = 1 { didSet { if magnification != oldValue { needsLayout = true } } }
    /// White frame between two dark hairlines, so it stands out on light and dark parts of a photo alike.
    private lazy var markers: (outer: CALayer, white: CALayer, inner: CALayer) = {
        func ring(_ color: NSColor) -> CALayer {
            let l = CALayer()
            l.borderColor = color.cgColor
            l.actions = ["bounds": NSNull(), "position": NSNull(), "borderWidth": NSNull()]
            layer?.addSublayer(l)
            return l
        }
        return (ring(NSColor.black.withAlphaComponent(0.55)), ring(.white), ring(NSColor.black.withAlphaComponent(0.55)))
    }()

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let rings = [markers.outer, markers.white, markers.inner]
        if let f = focus, bounds.width > 0 {
            let m = max(magnification, 0.01)
            let side = max(bounds.width, bounds.height) * 0.035
            // At least 26 screen points across, so a small AF point is still seen in the fitted view.
            let minSide = 26 / m
            let w = max(minSide, f.size.map { $0.width * bounds.width } ?? side)
            let h = max(minSide, f.size.map { $0.height * bounds.height } ?? side)
            // Whole screen points, so each line falls on whole pixels on a 1x display too.
            func snap(_ v: CGFloat) -> CGFloat { (v * m).rounded() / m }
            let frame = CGRect(x: snap(f.center.x * bounds.width - w / 2), y: snap(f.center.y * bounds.height - h / 2),
                               width: snap(w), height: snap(h))
            let dark: CGFloat = 1 / m, white: CGFloat = 2 / m
            markers.outer.frame = frame.insetBy(dx: -dark, dy: -dark); markers.outer.borderWidth = dark
            markers.white.frame = frame; markers.white.borderWidth = white
            markers.inner.frame = frame.insetBy(dx: white, dy: white); markers.inner.borderWidth = dark
            rings.forEach { $0.isHidden = false }
        } else {
            rings.forEach { $0.isHidden = true }
        }
        CATransaction.commit()
    }

    override func mouseDown(with e: NSEvent) { downAt = e.locationInWindow; dragged = false }
    override func mouseDragged(with e: NSEvent) {
        guard let clip = enclosingScrollView?.contentView else { return }
        dragged = true
        var o = clip.bounds.origin
        let m = enclosingScrollView?.magnification ?? 1
        o.x -= e.deltaX / m
        o.y -= e.deltaY / m
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: o, size: clip.bounds.size)).origin)
        enclosingScrollView?.reflectScrolledClipView(clip)
        NSCursor.closedHand.set()
    }
    override func mouseUp(with e: NSEvent) {
        defer { NSCursor.arrow.set() }
        guard !dragged, bounds.width > 0, bounds.height > 0 else { return }
        let p = convert(e.locationInWindow, from: nil)
        onClick?(CGPoint(x: p.x / bounds.width, y: p.y / bounds.height))
    }
}

/// Keeps the image centred when it is smaller than the window.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposed)
        guard let doc = documentView else { return r }
        if r.width > doc.frame.width { r.origin.x = (doc.frame.width - r.width) / 2 }
        if r.height > doc.frame.height { r.origin.y = (doc.frame.height - r.height) / 2 }
        return r
    }
}

struct ZoomView: NSViewRepresentable {
    let image: LoupeImage?
    let actualSize: Bool
    let center: CGPoint                         // where to look at 100%, normalised
    var recenter = 0
    var focus: FocusArea? = nil
    let onClick: (CGPoint) -> Void
    let onCenterChange: (CGPoint) -> Void

    final class Coordinator: NSObject {
        var parent: ZoomView
        var shown: CGImage?
        var size: CGSize = .zero
        var actual: Bool?
        var recenter = 0
        var applying = false
        init(_ p: ZoomView) { parent = p }

        @objc func boundsChanged(_ n: Notification) {
            guard !applying, let clip = n.object as? NSClipView, let doc = clip.documentView,
                  doc.frame.width > 0, parent.actualSize else { return }
            let c = CGPoint(x: clip.bounds.midX / doc.frame.width, y: clip.bounds.midY / doc.frame.height)
            let cb = parent.onCenterChange
            DispatchQueue.main.async { cb(c) }
        }
        @objc func frameChanged(_ n: Notification) {
            guard let sv = n.object as? NSScrollView, actual == false, let doc = sv.documentView else { return }
            sv.magnify(toFit: doc.frame)
            (doc as? ImageCanvas)?.magnification = sv.magnification
        }
        @objc func magnified(_ n: Notification) {
            guard let sv = n.object as? NSScrollView else { return }
            (sv.documentView as? ImageCanvas)?.magnification = sv.magnification
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        sv.contentView = CenteringClipView()
        sv.drawsBackground = true
        sv.backgroundColor = .black
        sv.hasHorizontalScroller = false
        sv.hasVerticalScroller = false
        sv.allowsMagnification = true
        sv.minMagnification = 0.02
        sv.maxMagnification = 8
        sv.documentView = ImageCanvas(frame: .zero)
        sv.contentView.postsBoundsChangedNotifications = true
        sv.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.boundsChanged(_:)),
                                               name: NSView.boundsDidChangeNotification, object: sv.contentView)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.frameChanged(_:)),
                                               name: NSView.frameDidChangeNotification, object: sv)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.magnified(_:)),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: sv)
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        guard let canvas = sv.documentView as? ImageCanvas else { return }
        canvas.onClick = onClick
        canvas.focus = focus
        guard let image else { canvas.layer?.contents = nil; c.shown = nil; return }
        c.applying = true
        defer { c.applying = false }
        // 100% means one image pixel per screen pixel, so the canvas is sized in points for this screen.
        let scale = sv.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = CGSize(width: image.fullSize.width / scale, height: image.fullSize.height / scale)
        let newPhoto = size != c.size
        if c.shown !== image.image {
            canvas.show(image.image)
            c.shown = image.image
        }
        if newPhoto { canvas.frame = NSRect(origin: .zero, size: size); c.size = size }
        if newPhoto || c.actual != actualSize || c.recenter != recenter {
            c.actual = actualSize
            c.recenter = recenter
            if actualSize {
                sv.magnification = 1
                let clip = sv.contentView
                let target = NSPoint(x: center.x * size.width - clip.bounds.width / 2,
                                     y: center.y * size.height - clip.bounds.height / 2)
                clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin)
                sv.reflectScrolledClipView(clip)
            } else {
                sv.magnify(toFit: canvas.frame)
            }
        }
        canvas.magnification = sv.magnification
    }
}

struct LoupePane: View {
    @EnvironmentObject var model: CullModel
    @State private var shown: LoupeImage?
    /// The photo `shown` belongs to: the focus frame is drawn only on its own photo, never ahead of it.
    @State private var loading = false
    /// Loading for long enough that a spinner is worth showing.
    @State private var slowLoad = false
    /// The photo whose grid thumbnail stands in until its own preview is decoded (it is shown at once, so a step
    /// with the arrow keys never leaves the previous photo, or a black pane, on screen).
    @State private var stand: String?
    /// Snapshot runs only: keeps the spinner on, so it can be drawn.
    private static let holdSpinner = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT_LOUPE"] == "loading"

    // A photo is judged on a dark surround whatever the system appearance, as in a darkroom or Lightroom's loupe:
    // a light surround makes a photo look darker than it is. The grid and the window follow the system.
    var body: some View { pane.environment(\.colorScheme, .dark) }

    @ViewBuilder private var pane: some View {
        if let p = model.selected {
            VStack(spacing: 0) {
                ZoomView(image: model.loupeShownID == p.id || stand == p.id || !slowLoad ? shown : nil, actualSize: model.actualSize, center: model.zoomCenter,
                         recenter: model.recenter, focus: model.showFocus && model.loupeShownID == p.id ? model.focusPoint : nil,
                         onClick: { pt in model.toggleZoom(at: pt) },
                         onCenterChange: { pt in model.zoomCenter = pt })
                .overlay(alignment: .topLeading) {
                    // With the details panel open, the mark, To Edit and what is shown are in the panel.
                    HStack(spacing: 4) {
                      if !model.infoOpen {
                        if let m = model.marks[p.id] { MarkLabel(mark: m, photo: p) }
                        if model.toEdit.contains(p.id) {
                            let done = Review.isEdited(p)
                            GlassChip(text: done ? "Edited" : "To Edit", symbol: done ? "checkmark" : "slider.horizontal.3",
                                      tint: done ? .green : .blue, stain: .faint)
                        }
                      }
                    }
                    .scaleEffect(1.2, anchor: .topLeading).padding(14)
                }
                .overlay(alignment: .topTrailing) { if !model.infoOpen { modeLabel(p).padding(12) } }
                // A load that outlasts a short grace (so quick ones never flash it) shows it is working: the system's
                // small indeterminate spinner on a glass disc, in the middle of the photo. It never takes input.
                .overlay {
                    if (slowLoad && (model.loupeShownID != p.id || model.showRAW || p.jpeg == nil)) || Self.holdSpinner {
                        ProgressView().controlSize(.small)
                            .frame(width: 16, height: 16)
                            .padding(10).glassChip(in: Circle())
                            .allowsHitTesting(false)
                            .accessibilityLabel("Loading")
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: slowLoad)
                if let frames = model.burstFrames(of: p.id) {
                    BurstStrip(frames: frames, current: p.id)
                }
                HStack(spacing: 10) {
                    Text(p.stem).font(.system(size: 12, design: .monospaced))
                    HalvesBadges(photo: p, mark: model.marks[p.id])
                    if model.isUploading(p) { Label("Uploading", systemImage: "icloud.and.arrow.up").font(.caption) }
                    if let r = model.relativeSharpness(p) {
                        // Words first; the measured share (this frame's detail against the burst's best) is the tooltip.
                        Label(r >= 98 ? "Sharpest in the burst" : r < 55 ? "Much softer than the sharpest frame" : "Softer than the sharpest frame",
                              systemImage: "scope").font(.caption)
                            .foregroundStyle(r < 55 ? Color.orange : Color.secondary)
                            .help("Fine detail in this frame: \(r)% of the burst's sharpest frame")
                    }
                    if !p.others.isEmpty {
                        Text("Also here: " + p.others.map(\.lastPathComponent).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let pos = model.position {
                        Text("\(pos.index.formatted()) of \(pos.total.formatted())").font(.caption).monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Text(p.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(.white.opacity(0.85))
                .background(Color(white: 0.1))
            }
            .task(id: "\(p.id)#\(model.showRAW)#\(model.editRevision)") { await load(p) }
            .task(id: "\(p.id)#\(model.editRevision)") {
                model.requestSharpness(p)
                let (jpeg, raw) = (p.jpeg, p.raw)
                model.focusPoint = nil
                model.focusPoint = await Task.detached { FullImages.focusArea(jpeg: jpeg, raw: raw) }.value
            }
        } else {
            Color.black
        }
    }

    private func modeLabel(_ p: Photo) -> some View {
        let source = model.showRAW && p.raw != nil ? "RAW" : (p.jpeg != nil ? "JPEG" : "RAW")
        let zoom = model.actualSize ? "100%" : "Fit"
        // The spinner for a slow load is the one in the middle of the photo, not a second one here.
        return Text(loading && (model.showRAW || p.jpeg == nil) ? "Loading RAW…" : "\(source) · \(zoom)")
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .glassChip(in: Capsule())
    }

    /// The quick preview at once, then the full image. The RAW only when asked for (Tab), or for a RAW-only photo
    /// once you zoom in.
    private func load(_ p: Photo) async {
        loading = true
        defer { loading = false; slowLoad = false }
        // The grid's thumbnail, if there is one, at once: the photo you stepped to is on screen in the first frame,
        // soft until its preview arrives, and nothing to wait in front of.
        if model.loupeShownID != p.id, let u = p.previewURL ?? p.raw,
           Previews.shared.cached(u, maxPixels: 2048) == nil,
           let t = Previews.shared.cached(u, maxPixels: 720) {
            let size = CGSize(width: t.width, height: t.height)
            shown = LoupeImage(image: t, fullSize: size, isFull: false, isRAW: false)
            stand = p.id
        }
        Task { try? await Task.sleep(nanoseconds: 200_000_000); if loading { slowLoad = true } }
        await loadImage(p)
        // Nothing could be shown (a RAW macOS can't develop, say): the pane is black for this photo, and it counts as
        // looked at, so it can still be marked.
        if !Task.isCancelled, model.loupeShownID != p.id { shown = nil; model.loupeShownID = p.id }
        if model.status.hasSuffix("is still loading. Mark it once you can see it.") { model.status = "" }
    }

    private func loadImage(_ p: Photo) async {
        let wantRAW = loupeWantsRAW(showRAW: model.showRAW, hasJPEG: p.jpeg != nil, hasRAW: p.raw != nil)
        // A RAW-only photo: its embedded preview at once if the file is on this Mac, while the RAW is developed.
        if p.jpeg == nil, let r = p.raw, let quick = await Previews.shared.image(r, maxPixels: 2048, rawOnly: true) {
            let size = FullImages.pixelSize(r) ?? CGSize(width: quick.width, height: quick.height)
            if !Task.isCancelled { shown = LoupeImage(image: quick, fullSize: size, isFull: false, isRAW: true); model.loupeShownID = p.id }
        }
        if let j = p.jpeg {
            let size = FullImages.pixelSize(j) ?? .zero
            if !wantRAW, let quick = await Previews.shared.image(j, maxPixels: 2048), size != .zero {
                shown = LoupeImage(image: quick, fullSize: size, isFull: false, isRAW: false); model.loupeShownID = p.id
            }
            if !wantRAW, let full = await FullImages.shared.jpeg(j) {
                guard !Task.isCancelled else { return }
                shown = LoupeImage(image: full, fullSize: CGSize(width: full.width, height: full.height), isFull: true, isRAW: false); model.loupeShownID = p.id
                model.prefetchNeighbours()
                return
            }
        }
        if let r = p.raw, wantRAW || p.jpeg == nil {
            if let img = await FullImages.shared.raw(r), !Task.isCancelled {
                shown = LoupeImage(image: img, fullSize: CGSize(width: img.width, height: img.height), isFull: true, isRAW: true); model.loupeShownID = p.id
            } else if !Task.isCancelled {
                model.status = "\(r.lastPathComponent) couldn't be developed by macOS."
            }
        }
    }
}

/// The loupe's strip for a burst: every frame of it side by side under the photo, the one shown outlined, with its
/// mark, so frames can be compared at a glance and stepped through with ← → (or clicked), while the photo above
/// stays at the same zoom and spot. It also says plainly that you're inside a burst, and where.
struct BurstStrip: View {
    @EnvironmentObject var model: CullModel
    let frames: [String]
    let current: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("Burst", systemImage: "square.stack.3d.down.right.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text("frame \((frames.firstIndex(of: current) ?? 0) + 1) of \(frames.count)")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                Text("← → compare").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .frame(width: 104, alignment: .leading)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(frames, id: \.self) { id in
                            if let p = model.photo(id) { thumb(p).id(id) }
                        }
                    }
                    .padding(.vertical, 8).padding(.horizontal, 2)
                }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
                .onChange(of: current) { _, c in withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(c, anchor: .center) } }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 84)
        .foregroundStyle(.white.opacity(0.9))
        .background(Color(white: 0.07))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
    }

    private func thumb(_ p: Photo) -> some View {
        let selected = p.id == current
        let mark = model.marks[p.id]
        let sharpest = model.hints[p.id] == .sharpest
        return PreviewImage(url: p.previewURL ?? p.raw, maxPixels: 256, rawOnly: p.jpeg == nil)
            .frame(width: 90, height: 60)
            .background(Color.black)
            // A soft shade, as Apple lays under text on photos of any brightness: a gentle one along the bottom edge
            // and a deeper one from the bottom left corner, where the mark sits. The white mark reads on a bright
            // frame without a badge behind it. Inside the clip, so it follows the rounded corner.
            .overlay {
                if mark != nil || sharpest {
                    ZStack {
                        LinearGradient(stops: [.init(color: .black.opacity(0.3), location: 0),
                                               .init(color: .black.opacity(0.12), location: 0.45),
                                               .init(color: .clear, location: 1)],
                                       startPoint: .bottom, endPoint: UnitPoint(x: 0.5, y: 0.4))
                        RadialGradient(stops: [.init(color: .black.opacity(0.65), location: 0),
                                               .init(color: .black.opacity(0.32), location: 0.5),
                                               .init(color: .clear, location: 1)],
                                       center: .bottomLeading, startRadius: 0, endRadius: 52)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Self.thumbRadius, style: .continuous))
            .opacity(mark?.removes == true ? 0.45 : 1)
            // The marks, and the sharpest frame's note, in one row on the shade: same white, same size, same baseline.
            // A mark and the note together are wider than the thumbnail (82 pt inside the insets; even a star and
            // "Sharpest" need 82.3 pt), so then the note goes on its own line above the mark, which stays in its row.
            .overlay(alignment: .bottomLeading) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        if let mark { markDot(mark) }
                        if sharpest { sharpestNote }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        if sharpest { sharpestNote }
                        if let mark { markDot(mark) }
                    }
                }
                .padding(Self.badgeInset)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Self.thumbRadius, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .white.opacity(0.15), lineWidth: selected ? 2.5 : 1)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.selection = p.id }
            .help(p.stem + (mark.map { " · " + $0.label(for: p) } ?? ""))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Frame \((frames.firstIndex(of: p.id) ?? 0) + 1) of \(frames.count), \(p.stem)" + (mark.map { ", " + $0.label(for: p) } ?? ""))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// The thumbnail's corner, and how far a badge sits in from it.
    private static let thumbRadius: CGFloat = 9
    private static let badgeInset: CGFloat = 4

    /// "Sharpest" with a sparkle: the frame with the most fine detail in the burst. Same white as the marks.
    private var sharpestNote: some View {
        // A symbol next to a word is set like text: SF Symbols share the text's baseline and cap height, so
        // aligning on the first baseline puts its optical centre on the word's. No hand-made nudge.
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: "sparkle").font(.system(size: 9, weight: .semibold)).frame(width: 11)
            Text("Sharpest").font(.system(size: 9, weight: .semibold)).fixedSize()
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.4), radius: 1.5)
        .help("The sharpest frame of the burst: the most fine detail in the JPEG")
    }

    /// A monochrome white outline symbol (star, trash, ...); the shade under it is the thumbnail's own.
    /// Each symbol is fitted into the same 10 pt square, so they look the same size whatever their shape. A symbol's
    /// image sits a little low in its own bounds, so each is nudged by what was measured on screen (half a point
    /// is one pixel on a Retina display) to land optically centred in the 16 pt box.
    private func markDot(_ m: Mark) -> some View {
        let (icon, nudge): (String, CGSize) = {
            switch m {
            case .pick: return ("star", CGSize(width: 0, height: -0.5))
            case .reject: return ("trash", CGSize(width: 0, height: -1))
            case .jpegOnly: return ("photo", CGSize(width: 0, height: -0.5))
            case .rawOnly: return ("camera.aperture", CGSize(width: 0, height: -1))
            }
        }()
        // The star and the trash say what they are; the two "keep one half" marks don't, so they carry a short word.
        let word: String? = m == .jpegOnly ? "Keep JPEG" : m == .rawOnly ? "Keep RAW" : nil
        if let word {
            return AnyView(HStack(alignment: .firstTextBaseline, spacing: 3) {
                Image(systemName: icon).font(.system(size: 9, weight: .semibold)).frame(width: 11)
                Text(word).font(.system(size: 9, weight: .semibold)).fixedSize()
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 1.5))
        }
        return AnyView(Image(systemName: icon)
            .resizable().scaledToFit()
            .fontWeight(.semibold)
            .frame(width: 10, height: 10)
            .offset(nudge)
            .frame(width: 16, height: 16)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.4), radius: 1.5))
    }
}

// MARK: - Details panel

struct DetailRow: Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

struct DetailSection: Identifiable {
    let title: String
    let rows: [DetailRow]
    var id: String { title }
}

enum Details {
    /// Shooting details from the JPEG (or a RAF already on this Mac, for a RAW-only photo), and the files' sizes
    /// and cloud state. File sizes come from the file system: nothing is downloaded for them.
    static func load(_ p: Photo, cloud: [URL: CloudState]) -> [DetailSection] {
        var out: [DetailSection] = []
        let source = p.jpeg ?? p.raw.flatMap { FullImages.isLocal($0) ? $0 : nil }
        if let url = source, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let aux = props[kCGImagePropertyExifAuxDictionary] as? [String: Any] ?? [:]
            func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }
            // The properties that can be edited are read and drawn by PropertyEditor; these are the ones that can't.
            if let fl = num(exif[kCGImagePropertyExifFlash]) {
                out.append(.init(title: "Exposure", rows: [.init(label: "Flash", value: Int(fl) & 1 == 1 ? "Fired" : "Off")]))
            }

            var pic: [DetailRow] = []
            if let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
                let o = props[kCGImagePropertyOrientation] as? Int ?? 1
                let (W, H) = o >= 5 ? (h, w) : (w, h)
                pic.append(.init(label: "Size", value: "\(W) × \(H) (\(String(format: "%.1f", Double(W * H) / 1e6)) MP)"))
            }
            let o = props[kCGImagePropertyOrientation] as? Int ?? 1
            if let r = Orientation.label(o) { pic.append(.init(label: "Orientation", value: r)) }
            if let a = FullImages.focusArea(url, properties: props) {
                pic.append(.init(label: "Focus point", value: String(format: "%.0f%% across, %.0f%% down", a.center.x * 100, a.center.y * 100)))
            } else {
                pic.append(.init(label: "Focus point", value: "Not recorded (F shows the sharpest area)"))
            }
            if !pic.isEmpty { out.append(.init(title: "Photo", rows: pic)) }
        } else if p.jpeg == nil {
            out.append(.init(title: "Photo", rows: [.init(label: "Details", value: "In the RAW, which isn't on this Mac (not downloaded for this)")]))
        }

        var files: [DetailRow] = []
        for url in p.members + p.others {
            var st = stat()
            let size = stat(url.path, &st) == 0 ? ExifFormat.bytes(Int64(st.st_size)) : "?"
            let where_: String = {
                switch cloud[url] {
                case .uploaded?:
                    let drive = CloudDrive.name(url.path) ?? "the cloud drive"
                    return FullImages.isLocal(url) ? "on \(drive) and this Mac" : "on \(drive), online only"
                case .uploading?: return "uploading"
                case .waiting?: return "waiting to upload"
                case .error(let m)?: return "upload error: \(m)"
                case .local?: return "on this Mac only"
                default: return ""
                }
            }()
            files.append(.init(label: url.lastPathComponent, value: where_.isEmpty ? size : "\(size), \(where_)"))
        }
        out.append(.init(title: "Files", rows: files))
        return out
    }
}

/// One thing to do with the selected photo: its icon, what it does and the key that does it. The details panel lists
/// them, so each key is explained next to the photo it acts on. The row sits in an inset pill, as a menu item or a
/// sidebar row does: the pill reaches past the panel's text column by its own padding, so the icon lines up with the
/// section title above it. A row that is `checked` (the photo's mark, being on To Edit) is filled with the accent
/// colour and drawn in white, as the selected row of a sidebar is. Symbols are monochrome; only an app's own icon has
/// colour, with a hairline rim so it stands out from the panel.
struct ActionRow: View {
    enum Icon { case symbol(String), app(NSImage) }
    static let inset: CGFloat = 8
    let icon: Icon
    let title: String
    var detail: String?
    let key: String
    var checked = false
    /// A destructive choice (Delete JPEG and RAW): its checked fill is the system red, not the accent colour, as
    /// destructive buttons and menu items are red.
    var destructive = false
    var tip = ""
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                iconView.frame(width: 20, height: 20)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).lineLimit(1)
                    if let detail {
                        Text(detail).font(.caption).lineLimit(1)
                            .foregroundStyle(checked ? Color.white.opacity(0.8) : Color.secondary)
                    }
                }
                Spacer(minLength: 8)
                if !key.isEmpty { KeyCap(key: key, title: nil, onAccent: checked) }
            }
            .font(.subheadline)
            .foregroundStyle(checked ? Color.white : Color.primary)
            .padding(.horizontal, Self.inset).padding(.vertical, 3)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(checked ? (destructive ? Color.red : Color.accentColor) : (hover && enabled ? Color.primary.opacity(0.08) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)        // a click must leave the arrow keys with the grid
        .onHover { hover = $0 }
        .opacity(enabled ? 1 : 0.4)
        .help(tip)
        .accessibilityLabel("\(title), key \(KeyCap.spoken(key))")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case .symbol(let name):
            Image(systemName: name).symbolRenderingMode(.monochrome).font(.system(size: 14))
        case .app(let image):
            // An app icon's picture has a margin of about a tenth around the artwork: drawn a little larger, so the
            // artwork itself is 20 pt wide and starts at the frame's edge, with a rim hugging the artwork.
            ZStack {
                Image(nsImage: image).resizable().interpolation(.high).frame(width: 24.4, height: 24.4)
                RoundedRectangle(cornerRadius: 4.6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5)
                    .frame(width: 20, height: 20)
            }
            .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
            .frame(width: 20, height: 20)
        }
    }
}

/// The app that opens a photo's file for editing, found once per photo, with its icon.
struct EditorApp {
    let name: String
    let icon: NSImage
    @MainActor static func find(for url: URL) -> EditorApp? {
        guard let app = CullModel.affinity(for: url) else { return nil }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        return EditorApp(name: name, icon: NSWorkspace.shared.icon(forFile: app.path))
    }
}

struct InfoPanel: View {
    @EnvironmentObject var model: CullModel
    @ObservedObject var drafts: DetailDrafts
    @State private var sections: [DetailSection] = []
    @State private var details = EditableDetails()
    @State private var editor: EditorApp?
    private static let finderIcon = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")

    private func heading(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func style(_ m: Mark) -> (symbol: String, tip: String) {
        switch m {
        case .pick: return ("star", "Keeps both files and counts the photo as sorted. Kept (⌘3) lists them. Pressing it again clears the mark.")
        case .reject: return ("trash", "Marks both files for the Trash. Nothing moves until ⌘⌫.")
        case .jpegOnly: return ("photo", "Keeps the JPEG and marks the RAW for the Trash. Nothing moves until ⌘⌫.")
        case .rawOnly: return ("camera.aperture", "Keeps the RAW (and adds it to To Edit) and marks the JPEG for the Trash. Nothing moves until ⌘⌫.")
        }
    }

    /// The marks and what each key does to this photo, the current one filled with the accent colour.
    @ViewBuilder private func markRows(_ p: Photo) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            heading("Mark").padding(.bottom, 3)
            if let sel = model.selectionLine {
                // The keys mark every selected photo, but a row shows one photo's mark: say so rather than mislead.
                Text("\(sel). Use the keys to mark them together.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 3)
            }
            // The rows reach past the text column by their own padding, so their icons line up with the heading.
            VStack(alignment: .leading, spacing: 2) {
            ForEach(Mark.allCases, id: \.self) { m in
                let st = Self.style(m)
                ActionRow(icon: .symbol(st.symbol), title: m.label(for: p).replacingOccurrences(of: "Delete both", with: "Delete JPEG and RAW"),
                          key: m == .reject ? "X" : m == model.keepKind.mark(for: p) ? "K" : m == .pick ? "" : m == .jpegOnly ? "J" : "R",
                          checked: !model.bulk && model.marks[p.id] == m, destructive: m == .reject, tip: st.tip) { model.mark(m) }
                    .disabled(model.bulk || !Session.valid(m, for: p))
            }
            if let frames = model.burstFrames(of: p.id) {
                ActionRow(icon: .symbol("rectangle.stack"), title: "Keep Only This Frame",
                          detail: "Marks the other \(frames.count - 1) Delete both", key: "⇧K",
                          tip: "Keeps this frame and marks every other frame of the burst Delete both. One ⌘Z undoes it.") {
                    model.keepOnlyThisFrame()
                }
                .disabled(model.bulk)
            }
            }
            .padding(.horizontal, -ActionRow.inset)
        }
    }

    /// Full screen only, at the top of the panel: what the photo is drawn from and how, with the keys that change it. It
    /// replaces the chip that floated over the photo's corner.
    @ViewBuilder private func viewRows(_ p: Photo) -> some View {
        let hasBoth = p.jpeg != nil && p.raw != nil
        let source = model.showRAW && p.raw != nil ? "RAW" : (p.jpeg != nil ? "JPEG" : "RAW")
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                heading("View")
                Text("\(source) · \(model.actualSize ? "100%" : "Fit")").font(.subheadline).foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.bottom, 3)
            VStack(alignment: .leading, spacing: 2) {
                ActionRow(icon: .symbol("camera.aperture"), title: "Developed RAW", key: "Tab", checked: model.showRAW && p.raw != nil,
                          tip: "Shows the RAW, developed by macOS (neutral colours, no film simulation), instead of the JPEG.") { model.toggleRAW() }
                    .disabled(!hasBoth)
                ActionRow(icon: .symbol("plus.magnifyingglass"), title: "Actual Size", key: "Z", checked: model.actualSize,
                          tip: "One photo pixel per screen pixel. Click the photo to switch too.") { model.toggleZoom() }
                ActionRow(icon: .symbol("scope"), title: "Focus Frame", key: "G", checked: model.showFocus,
                          tip: "Shows or hides the frame where the camera focused.") { model.showFocus.toggle() }
            }
            .padding(.horizontal, -ActionRow.inset)
        }
    }

    @ViewBuilder private func actionRows(_ p: Photo) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            heading("Actions").padding(.bottom, 3)
            VStack(alignment: .leading, spacing: 2) {
            let file = p.raw ?? p.jpeg
            let editorIcon: ActionRow.Icon = editor.map { ActionRow.Icon.app($0.icon) } ?? ActionRow.Icon.symbol("arrow.up.forward.app")
            ActionRow(icon: editorIcon,
                      title: "Open in \(editor?.name ?? "Affinity")", detail: file?.lastPathComponent, key: "A",
                      tip: "Opens the RAW, or the JPEG when there is no RAW.") { model.openInAffinity() }
                .disabled(model.bulk)
            ActionRow(icon: .app(Self.finderIcon), title: "Show in Finder", key: "⇧⌘R") { model.showInFinder() }
            ActionRow(icon: .symbol("rotate.right"), title: "Turn Right", key: "⌘]",
                      tip: "Writes the turn into the JPEG's EXIF tag. The picture isn't re-encoded, the RAW isn't touched. ⌘Z undoes it.") { model.turn(clockwise: 1) }
                .disabled(model.editBusy || p.jpeg == nil)
            ActionRow(icon: .symbol("rotate.left"), title: "Turn Left", key: "⌘[",
                      tip: "Writes the turn into the JPEG's EXIF tag. The picture isn't re-encoded, the RAW isn't touched. ⌘Z undoes it.") { model.turn(clockwise: -1) }
                .disabled(model.editBusy || p.jpeg == nil)
            ActionRow(icon: .symbol("slider.horizontal.3"),
                      title: "To Edit", key: "E", checked: !model.bulk && model.toEdit.contains(p.id),
                      tip: "Keeps the photo and sets it aside to edit later (⌘5 lists them).") { model.toggleEdit() }
                .disabled(model.bulk || model.marks[p.id] == .reject)
            }
            .padding(.horizontal, -ActionRow.inset)
        }
    }

    private func fileRows(_ s: DetailSection) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            heading(s.title)
            ForEach(s.rows) { r in
                // A file name is too long to share a line with its state: one under the other.
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.label).font(.subheadline.monospaced())
                    Text(r.value).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// At the foot of the panel, only while something typed isn't saved.
    @ViewBuilder private var saveBar: some View {
        let draft = drafts[details.folder, details.ids]
        let changes = draft.changes(from: details.recorded).count
        let key = DetailDrafts.key(folder: details.folder, ids: details.ids)
        if details.editable, changes > 0 || drafts.isEditing(details) {
            SaveBar(changes: changes, photos: draft.ids.count,
                    problem: drafts.problem?.key == key ? drafts.problem?.text : nil,
                    saving: drafts.saving == key, canSave: changes > 0 && draft.edit(from: details.recorded) != nil && !model.editBusy) {
                model.endEditing &+= 1
                // After the field has let go, or its text would be put back.
                DispatchQueue.main.async {
                    // ⌘Z brings back what was typed.
                    if changes > 0 { drafts.remember(draft); model.draftUndo = true }
                    drafts.discard(details)
                }
            } onSave: {
                model.endEditing &+= 1
                DispatchQueue.main.async { model.saveDetails(drafts[details.folder, details.ids], recorded: details.recorded) }
            }
        } else if let other = drafts.others(than: details.folder, ids: details.ids).first(where: { d in d.ids.contains { model.photo($0) != nil } }) {
            UnsavedElsewhereBar(line: "Unsaved changes in \(other.ids.count == 1 ? model.photo(other.ids[0])?.stem ?? "a photo" : "\(other.ids.count.formatted()) photos")") {
                model.show(other)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let p = model.selected {
                    Text(model.bulk ? "\(model.selectedPhotoIDs.count.formatted()) Photos" : p.stem)
                        .font(model.bulk ? .title3.weight(.semibold) : .title3.weight(.semibold).monospaced())
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Full screen: what you do with the photo comes first (mark it, how it is drawn, open it), the facts
                    // after. In the grid the facts come first and the same rows follow them.
                    if model.loupe {
                        markRows(p)
                        Divider().opacity(0.5)
                        viewRows(p)
                        Divider().opacity(0.5)
                        actionRows(p)
                        if !sections.isEmpty { Divider().opacity(0.5) }
                    }
                    PropertyEditor(drafts: drafts, details: details, readOnly: model.bulk ? [] : sections)
                    // One photo's files say nothing about the rest of a selection.
                    if !model.bulk, let files = sections.first(where: { $0.title == "Files" }) { fileRows(files) }
                    if !model.loupe {
                        // What can be done with the photo comes after what is known about it.
                        if !model.bulk, !sections.isEmpty { Divider().opacity(0.5) }
                        markRows(p)
                        Divider().opacity(0.5)
                        actionRows(p)
                    }
                } else {
                    ContentUnavailableView("No Photo Selected", systemImage: "photo",
                                           description: Text("Select a photo to see how it was taken and where its files are."))
                        .padding(.top, 40)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            saveBar.transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.smooth(duration: 0.2), value: drafts.isEditing(details))
        }
        .background(ClickOutside(active: model.textEditing) { model.endEditing &+= 1 })
        .task(id: "\(model.selection ?? "")#\(model.cloudRevision)#\(model.editRevision)#\(model.bulk ? model.multi.hashValue : 0)") {
            guard let p = model.selected else { sections = []; details = EditableDetails(); return }
            // Holding an arrow key changes the photo thirty times a second: read a photo's details once it stays.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let cloud = model.fileCloud
            if let url = p.raw ?? p.jpeg { editor = EditorApp.find(for: url) }
            let targets = model.adjustTargets.compactMap(model.photo), folder = model.folder?.path ?? ""
            let (rows, tags) = await Task.detached { (Details.load(p, cloud: cloud), EditableDetails.load(targets, folder: folder)) }.value
            guard !Task.isCancelled else { return }
            sections = rows
            details = tags
            drafts.shown(folder: tags.folder, ids: tags.ids)
        }
    }
}

/// The folder's name with its Nextcloud state under it, as a symbol and a few words, as the Finder and iCloud Drive
/// show a file's cloud state. On macOS 26 and later this replaces the window's own title in the toolbar (the window
/// keeps its title for the Window menu and Mission Control); before that, the state is the plain-text subtitle.
struct TitleWithSyncState: ViewModifier {
    let folder: URL?
    let fallback: String

    func body(content: Content) -> some View {
        if #available(macOS 26, *), folder != nil {
            // The title itself is drawn by SyncTitleItem, inside the customisable toolbar: a second, plain
            // .toolbar here would turn customisation off for the whole window.
            content
                .navigationTitle(folder?.lastPathComponent ?? "Fuji Keep")
                .toolbar(removing: .title)
        } else {
            content
                .navigationTitle(folder?.lastPathComponent ?? "Fuji Keep")
                .navigationSubtitle(folder == nil ? "" : fallback)
        }
    }
}

/// The folder name with its Nextcloud state underneath, as iCloud Drive shows it in the Finder: a symbol and a
/// few words, the full story in the tooltip. macOS 26 only; earlier systems keep the plain title and subtitle.
/// Pushes the actions that follow it to the trailing edge, as in the Finder, whether or not a centre item is shown.
struct TrailingSpacer: CustomizableToolbarContent {
    var body: some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible)
        } else {
            ToolbarItem(id: "spacer", placement: .automatic) { Spacer() }
                .customizationBehavior(.disabled)
        }
    }
}

/// The progress sits on the bare title bar, right-aligned on the title's line, and apart from the glass group that
/// holds Move to Trash and Details: no background of its own, and a gap before that group.
struct ProgressToolbarItem: CustomizableToolbarContent {
    let model: CullModel

    var body: some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(id: "progress", placement: .automatic) { ToolbarProgress().environmentObject(model) }
                .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed)
        } else {
            ToolbarItem(id: "progress", placement: .automatic) { ToolbarProgress().environmentObject(model) }
        }
    }
}

/// Move to Trash, the one action that applies the marks: it says what it does and how many, in words, rather than an
/// icon only, and turns red once something is marked for removal, as a destructive default action is.
struct TrashToolbarButton: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        let n = model.count(.removing)
        let title = n == 0 ? "Move to Trash" : "Move \(n.formatted()) to Trash"
        let tip = n == 0 ? "Mark photos with X, J or R, then move them to the Trash here (⌘⌫)"
                         : "Move the \(n) photo\(n == 1 ? "" : "s") marked for removal to the Trash (⌘⌫)"
        let tint: Color = n == 0 ? .secondary : Color.red.opacity(0.72)     // red, but not shouting from the title bar
        Button { model.prepareTrash() } label: {
            Label {
                // The toolbar sizes an item once; a label that grows from "Move to Trash" to "Move 1 to Trash" was then
                // cut short. So the label always takes the width of the widest count up to 999, drawn hidden under
                // the real one: no truncation, and the buttons beside it don't shift as photos are marked.
                ZStack {
                    Text("Move \(Self.widest(n)) to Trash").hidden()
                    Text(title)
                }
            } icon: {
                Image(systemName: "trash")
            }
            .labelStyle(.titleAndIcon)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)    // room left of the icon and right of the text, inside the capsule
        }
        .buttonStyle(.borderedProminent)
        .tint(tint)
        .disabled(n == 0)
        .fixedSize()
        .help(tip)
    }

    /// The widest number of as many digits as `n`, at least three ("888"), in tabular digits all the same width.
    static func widest(_ n: Int) -> String {
        (Int(String(repeating: "8", count: max(3, String(n).count))) ?? 888).formatted()
    }
}

/// The details panel's button: a toggle, so it shows pressed while the panel is open, as the Finder's and Mail's
/// inspector buttons do.
struct DetailsToolbarToggle: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        let open = Binding<Bool>(get: { model.infoOpen }, set: { v in if v != model.infoOpen { model.toggleDetails() } })
        Toggle(isOn: open) { Label("Details", systemImage: "info.circle") }
            .toggleStyle(.button)
            .help("Shooting details and file state (I)")
    }
}

/// Sort and View, side by side in one group, then a gap before the action.
struct ViewToolbarItems: CustomizableToolbarContent {
    let model: CullModel

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "sort", placement: .automatic) {
            SortMenu().environmentObject(model).disabled(model.folder == nil)
        }
        ToolbarItem(id: "view", placement: .automatic) {
            ViewOptionsMenu().environmentObject(model).disabled(model.folder == nil)
        }
        GroupGap(id: "gap.view")
    }
}

/// A gap between two groups of toolbar items, so each group gets its own glass capsule on macOS 26 and later.
struct GroupGap: CustomizableToolbarContent {
    let id: String

    var body: some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed)
        } else {
            ToolbarItem(id: id, placement: .automatic) { Color.clear.frame(width: 4, height: 1) }
                .customizationBehavior(.disabled)
        }
    }
}

/// The window's status bar, as the Finder's: one quiet line about what the window holds. On the leading side what the
/// grid shows ("1,500 photos over 5 days · 46 stacks"), or how many are selected; on the trailing side what the last
/// action did, or what went wrong, which a long message truncates rather than wrapping. No key hints: they are in
/// Help ▸ Keyboard Shortcuts (⌘/) and the welcome, and the status bar is about the photos.
struct StatusBar: View {
    @EnvironmentObject var model: CullModel
    let shownLine: String?
    /// The older "counts in the footer" layout (defaults filterStyle footer): the filters' counts lead the line.
    var showsCounts = false

    var body: some View {
        HStack(spacing: 16) {
            if showsCounts { FilterCounts().fixedSize() }
            if let sel = model.selectionLine {
                // Several photos selected, as the Finder's "3 of 24 selected": in the accent colour, as it is a mode
                // (marks now go on all of them).
                Label(sel, systemImage: "checkmark.circle.fill")
                    .labelStyle(StatusLabelStyle())
                    .fontWeight(.medium)
                    .foregroundStyle(.tint)
                    .fixedSize()
                    .help("Marks, E and the context menu act on every selected photo. Esc selects one photo again.")
            } else if !showsCounts, let shownLine {
                Text(shownLine).foregroundStyle(.secondary).fixedSize()
            }
            Text(model.status)
                .foregroundStyle(.primary)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(model.status)
        }
        .font(.subheadline.monospacedDigit())
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(Palette.footer)
        .overlay(alignment: .top) { Divider() }
    }
}

/// An icon and text a little closer than Label's default, as status text sets them.
struct StatusLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

struct SyncTitleItem: CustomizableToolbarContent {
    let folder: URL?
    let summary: SyncSummary

    var body: some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(id: "title", placement: .navigation) { label }
                .customizationBehavior(.disabled)
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(id: "title", placement: .navigation) { EmptyView() }
                .customizationBehavior(.disabled)
        }
    }

    @ViewBuilder private var label: some View {
        if let folder {
            VStack(alignment: .leading, spacing: 1) {
                Text(folder.lastPathComponent)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                if let symbol = summary.symbol {
                    HStack(spacing: 4) {
                        if let progress = summary.progress {
                            // While uploads run: a thin determinate ring, as the Finder's sidebar draws beside iCloud
                            // Drive, so the line visibly moves instead of reading as a static count.
                            UploadRing(progress: progress)
                        } else {
                            // Monochrome, in the label's own style: every stroke of the symbol (the check or arrow
                            // inside the cloud too) then has the weight of the 11 pt text beside it. Hierarchical
                            // rendering drew the inner mark at a fraction of the label's contrast, so it vanished.
                            Image(systemName: symbol)
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(summary.errors > 0 ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                        }
                        Text(summary.short).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                }
            }
            .fixedSize()
            .padding(.horizontal, 4)
            .help(summary.detail)
            .accessibilityElement(children: .combine)
        }
    }
}

/// The upload progress ring, drawn with the `circle` SF Symbol itself so its stroke is the symbol's own stroke at the
/// current font, the same weight as the text beside it and as the cloud symbols the other states show (a ring stroked
/// by hand at a fraction of the point size came out thinner than the text, nearly invisible at 11 pt). The track is
/// the symbol in a quieter style; the done part is the same symbol in the label's style, revealed by a wedge that
/// sweeps clockwise from 12 o'clock.
struct UploadRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Image(systemName: "circle").foregroundStyle(.tertiary)
            Image(systemName: "circle").foregroundStyle(.secondary)
                .mask(Wedge(fraction: max(0.02, min(1, progress))))
        }
        .symbolRenderingMode(.monochrome)
        .animation(.easeInOut(duration: 0.35), value: progress)
        .accessibilityLabel("Upload progress")
        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }
}

/// A pie slice from 12 o'clock, clockwise, `fraction` of a full turn; animatable, so the ring grows smoothly.
struct Wedge: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = max(rect.width, rect.height)     // well past the symbol's edge
        var p = Path()
        p.move(to: c)
        p.addArc(center: c, radius: r, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * fraction), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// One set of measures for every sheet, so the Trash flow, the permission help and the welcome line up when one
/// replaces another: the 20 pt margin of macOS's own alerts and sheets, the symbol column, and one text inset.
enum SheetMetrics {
    static let padding: CGFloat = 20
    static let width: CGFloat = 460
    static let spacing: CGFloat = 16
    static let symbolWidth: CGFloat = 36
    static let gutter: CGFloat = 12
    /// Where the title's text starts, for what sits under it (a progress bar).
    static let textInset: CGFloat = symbolWidth + gutter
    /// A well inside the sheet: the sheet's corner less its margin would be too tight a radius at this size, so a
    /// fixed 10 pt, as Apple's sheets round their inset lists.
    static let wellRadius: CGFloat = 10
}

/// A sheet's heading as macOS lays out an alert's: a symbol on the leading side, the question or what is happening
/// in the title style, and one line of detail under it. Text styles, not point sizes, so it follows the system's.
struct SheetHeader: View {
    let symbol: String
    var multicolor = false
    let title: Text
    let detail: Text

    var body: some View {
        HStack(alignment: .top, spacing: SheetMetrics.gutter) {
            Image(systemName: symbol)
                .font(.largeTitle.weight(.regular))
                .symbolRenderingMode(multicolor ? .multicolor : .monochrome)
                .foregroundStyle(multicolor ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: SheetMetrics.symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                title.font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                detail.font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    /// An inset well (a list of thumbnails, a command to copy): the system's own quiet fill and separator line, which
    /// follow light and dark and grow stronger with Increase Contrast, rather than fixed shades of grey.
    func wellBackground(cornerRadius: CGFloat) -> some View {
        background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

/// The Trash flow's one sheet: checking, then the confirmation, then the move's progress, or what to do about a
/// refusal. Checking and moving can't be dismissed (they end by themselves; moving has Stop).
struct TrashFlowSheet: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        Group {
            switch model.trashStep {
            case .checking(let n)?:
                TrashProgress(title: "Checking \(n.formatted()) marked photo\(n == 1 ? "" : "s")…",
                              detail: model.folder.map(FolderAccess.isCloud) == true
                                ? "Listing the folder and asking \(model.folder.flatMap { CloudDrive.name($0.path) } ?? "the cloud drive") which files it has."
                                : "Listing the folder.",
                              fraction: nil)
            case .confirm(let plan)?:
                TrashSheet(plan: plan)
            case .moving(let done, let total, let stopping)?:
                TrashProgress(title: stopping ? "Stopping after this photo…"
                                : "Moving \(total.formatted()) file\(total == 1 ? "" : "s") to the Trash",
                              detail: "\(done.formatted()) of \(total.formatted()) · marks stay on anything not moved",
                              fraction: total > 0 ? Double(done) / Double(total) : 0,
                              stop: { model.stopMoving() }, stopping: stopping)
            case .denied(let d)?:
                TrashPermissionSheet(denial: d)
            case nil:
                EmptyView()
            }
        }
        .interactiveDismissDisabled(model.trashBusy)
    }
}

/// Checking or moving: what is happening and how far it is, in the confirmation's own layout, so the dialog changes
/// in place. A determinate bar while moving (files are counted), an indeterminate one while checking.
struct TrashProgress: View {
    let title: String
    let detail: String
    let fraction: Double?
    var stop: (() -> Void)? = nil
    var stopping = false

    var body: some View {
        VStack(alignment: .leading, spacing: SheetMetrics.spacing) {
            SheetHeader(symbol: "trash", title: Text(title), detail: Text(detail).monospacedDigit())
            Group {
                if let fraction {
                    ProgressView(value: fraction).animation(.linear(duration: 0.1), value: fraction)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            .padding(.leading, SheetMetrics.textInset)
            HStack {
                Spacer()
                if let stop {
                    Button("Stop", action: stop)
                        .keyboardShortcut(.cancelAction)
                        .disabled(stopping)
                        .help("Finish the photo being moved and stop. Everything not moved keeps its mark.")
                }
            }
            .controlSize(.large)
            .frame(minHeight: 28)
        }
        .padding(SheetMetrics.padding)
        .frame(width: SheetMetrics.width)
        .accessibilityElement(children: .contain)
    }
}

/// The confirmation before anything goes to the Trash: which photos, as thumbnails with what goes from each, the
/// totals, and what stays and why. Escape cancels; Return (or ⌘⌫) moves, and the button is the solid red primary of the sheet.
struct TrashSheet: View {
    @EnvironmentObject var model: CullModel
    @Environment(\.dismiss) private var dismiss
    let plan: Plan

    private func count(_ m: Mark) -> Int { plan.items.filter { $0.mark == m }.count }

    /// To Edit photos this move would take the RAW of, named, with what to do to keep them.
    private var editingNote: String? {
        let editing = model.editingInPlan(plan)
        guard !editing.isEmpty else { return nil }
        let n = editing.count, one = n == 1
        let names = editing.prefix(3).compactMap { model.photo($0.photoID)?.stem }.joined(separator: ", ")
        let more = n > 3 ? ", …" : ""
        return "\(n) of these \(one ? "is" : "are") on your To Edit list and would lose \(one ? "its" : "their") RAW: "
            + "\(names)\(more). To keep \(one ? "it" : "them"), cancel and change the mark."
    }
    private var bytes: Int64 {
        plan.items.reduce(0) { sum, item in
            let p = model.photo(item.photoID)
            return sum + item.files.reduce(0) { s, url in
                s + (Int64(p?.stamps[url.lastPathComponent]?.split(separator: ":").first ?? "") ?? 0)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SheetMetrics.spacing) {
            SheetHeader(symbol: "trash",
                        title: Text("Move \(plan.fileCount) file\(plan.fileCount == 1 ? "" : "s") to the Trash?"),
                        detail: Text("From \(plan.items.count) photo\(plan.items.count == 1 ? "" : "s") · "
                                     + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)).monospacedDigit())

            VStack(alignment: .leading, spacing: 6) {
                row(plan.items.filter { $0.mark == .reject && $0.files.count > 1 }.count, "photo", "JPEG and RAW", symbol: "trash", tint: .red)
                row(plan.items.filter { $0.mark == .reject && $0.files.count == 1 }.count, "photo", "its only file", symbol: "trash", tint: .red)
                row(count(.jpegOnly), "RAW file", "keeping the JPEG", symbol: "camera.aperture", tint: .orange)
                row(count(.rawOnly), "JPEG", "keeping the RAW", symbol: "photo", tint: .orange)
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 8)], spacing: 8) {
                    ForEach(plan.items.sorted { $0.photoID < $1.photoID }, id: \.photoID) { item in
                        thumb(item)
                    }
                }
                .padding(8)
            }
            .frame(height: plan.items.count > 4 ? 226 : 120)   // one or two full rows of 120 pt thumbnails with names
            .wellBackground(cornerRadius: SheetMetrics.wellRadius)

            VStack(alignment: .leading, spacing: 6) {
                if model.needsFolderGrant, let f = model.folder {
                    Label("The first time in \(f.lastPathComponent), macOS asks you to confirm the folder: click Allow.",
                          systemImage: "folder.badge.person.crop")
                        .foregroundStyle(.primary)
                }
                if let d = model.lastDenial {
                    Label("Last time, macOS didn't let Fuji Keep move files here (\(d.detail)). Unless you've changed its access, this will stop again.",
                          systemImage: "lock")
                        .foregroundStyle(.orange)
                }
                if let note = editingNote {
                    Label(note, systemImage: "pencil.slash").foregroundStyle(.orange)
                }
                if !plan.blocked.isEmpty {
                    let n = plan.blocked.count
                    Label("\(n) marked photo\(n == 1 ? " stays" : "s stay") for now: \(plan.blocked[0].reason).",
                          systemImage: "exclamationmark.icloud")
                        .foregroundStyle(.orange)
                }
                Label("⌘Z puts them back until you quit. After that, they're in Fuji Keep's trash log"
                      + (model.folder.flatMap { CloudDrive.name($0.path) }.map { ", and in \($0)'s own trash." } ?? "."),
                      systemImage: "arrow.uturn.backward")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // The primary action of a confirmation: solid, the default (Return), and the same softened red as the
                // toolbar's button. Cancel stays on Escape; ⌘⌫ still confirms, as it opened the sheet.
                Button(model.needsFolderGrant ? "Move to Trash…" : "Move to Trash", role: .destructive) {
                    model.confirmTrash(plan)      // the plan shown here, handed over: the sheet turns into the progress
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.red.opacity(0.72))
                .keyboardShortcut(.defaultAction)
                .background {
                    Button("") { model.confirmTrash(plan) }
                        .keyboardShortcut(.delete, modifiers: .command)
                        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                }
            }
            .controlSize(.large)
        }
        .padding(SheetMetrics.padding)
        .frame(width: SheetMetrics.width)
    }

    @ViewBuilder private func row(_ n: Int, _ noun: String, _ what: String, symbol: String, tint: Color) -> some View {
        if n > 0 {
            Label {
                Text("\(n) \(noun)\(n == 1 ? "" : "s")").fontWeight(.medium) + Text("  \(what)").foregroundStyle(.secondary)
            } icon: {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 18)
            }
            .font(.callout)
        }
    }

    private func thumb(_ item: PlanItem) -> some View {
        let p = model.photo(item.photoID)
        return VStack(spacing: 4) {
            ZStack {
                Color.black.opacity(0.3)
                PreviewImage(url: p.flatMap { $0.previewURL ?? $0.raw }, maxPixels: 240, rawOnly: p?.jpeg == nil)
                    .opacity(item.mark == .reject ? 0.45 : 1)
            }
            .aspectRatio(3 / 2, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(alignment: .bottomTrailing) {
                if let p { HalvesBadges(photo: p, mark: item.mark).environment(\.colorScheme, .dark).padding(3) }
            }
            Text(p?.stem ?? item.photoID)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .help(item.files.map(\.lastPathComponent).sorted().joined(separator: ", "))
    }
}

/// Access to the photo folder that survives relaunches and rebuilds. A folder the user picks in the Open dialog
/// counts, for macOS, as the user's own choice, which is what moving files in a cloud (File Provider) folder such as
/// Nextcloud or iCloud Drive can need; the bookmark keeps that choice. Folders outside a cloud drive need nothing.
enum FolderAccess {
    private static func key(_ url: URL) -> String { "folderBookmark:" + url.standardizedFileURL.path }
    private static var active: URL?

    static func isCloud(_ url: URL) -> Bool { CloudDrive.contains(url.standardizedFileURL.path) }

    static func needsGrant(_ url: URL) -> Bool {
        if Demo.isDemo(url) { return Demo.state.askAccess }     // the demo pretends, when asked to
        guard isCloud(url), ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] == nil else { return false }
        return UserDefaults.standard.data(forKey: key(url)) == nil
    }

    /// Saves the user's choice of `picked` (just made in an NSOpenPanel) as access to `url` (the same folder or one
    /// inside it), and starts using it.
    static func remember(_ picked: URL, as url: URL? = nil) {
        let data = (try? picked.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? picked.bookmarkData())
        if let data { UserDefaults.standard.set(data, forKey: key(url ?? picked)) }
        begin(url ?? picked)
    }

    /// Resolves the saved choice for `url`, if any, and keeps it in use while the folder is open.
    static func begin(_ url: URL) {
        active?.stopAccessingSecurityScopedResource(); active = nil
        guard let data = UserDefaults.standard.data(forKey: key(url)) else { return }
        var stale = false
        guard let resolved = (try? URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)) else {
            UserDefaults.standard.removeObject(forKey: key(url)); return
        }
        if resolved.startAccessingSecurityScopedResource() { active = resolved }
        if stale, let fresh = try? resolved.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: key(url))
        }
    }

    /// Asks the person to confirm the folder in the Open dialog, opened inside it so one click on Allow is all it
    /// takes (nothing to find or select), as a sheet on `window` when there is one. Picking the folder or one that
    /// holds it counts. `done(true)` once allowed.
    @MainActor static func ask(for url: URL, attachedTo window: NSWindow?, done: @escaping (Bool) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = url
        panel.message = "Click Allow so Fuji Keep can move photos in “\(url.lastPathComponent)” to the Trash."
        panel.prompt = "Allow"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let picked = panel.url else { done(false); return }
            let p = picked.standardizedFileURL.path, u = url.standardizedFileURL.path
            guard p == u || u.hasPrefix(p.hasSuffix("/") ? p : p + "/") else { done(false); return }
            remember(picked, as: url)
            if Demo.isDemo(url) { Demo.state.askAccess = false }
            done(true)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    static func forget(_ url: URL) { UserDefaults.standard.removeObject(forKey: key(url)) }
}

/// Shown when macOS refused to move a file for lack of permission. Fuji Keep is signed on this Mac only (ad-hoc),
/// so macOS treats each new build as a new app: an earlier approval for the cloud folder may not cover this one.
/// Nothing was moved past the refusal and every mark is kept; this says how to give access back.
struct TrashPermissionSheet: View {
    @EnvironmentObject var model: CullModel
    @Environment(\.dismiss) private var dismiss
    let denial: TrashDenial
    @State private var copied = false

    private var bundleID: String { Bundle.main.bundleIdentifier ?? "local.fuji-cull" }
    private var resetCommand: String { "tccutil reset All \(bundleID)" }

    var body: some View {
        VStack(alignment: .leading, spacing: SheetMetrics.spacing) {
            SheetHeader(symbol: "lock.trianglebadge.exclamationmark", multicolor: true,
                        title: Text("macOS didn’t let Fuji Keep move files to the Trash"),
                        detail: Text("Nothing else was tried. Your photos are where they were, and every mark is kept."))

            VStack(alignment: .leading, spacing: 10) {
                step(1, "Open Privacy & Security, then Files & Folders, and turn on Fuji Keep’s access to \(model.folder.flatMap { CloudDrive.name($0.path) } ?? "your cloud drive").")
                step(2, (model.folder.map(FolderAccess.isCloud) ?? false)
                     ? "Still refused? Click Allow Folder Again… below and select the photo folder. If that doesn’t help, clear the old approval: copy the command below, paste it in Terminal and press Return."
                     : "If Fuji Keep isn’t listed, or its access is already on, clear its old approval: copy the command below, paste it in Terminal and press Return.")
                HStack(spacing: 8) {
                    Text(resetCommand)
                        .font(.subheadline.monospaced())
                        .textSelection(.enabled)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .wellBackground(cornerRadius: 6)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(resetCommand, forType: .string)
                        copied = true
                    }
                }
                .padding(.leading, 26)
                step(3, "Quit and reopen Fuji Keep, allow access to \(model.folder.flatMap { CloudDrive.name($0.path) } ?? "your cloud drive") when macOS asks, then press ⌘⌫ again.")
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)

            Text("\(denial.file): \(denial.message) (\(denial.detail))")
                .font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Quit Fuji Keep") { NSApp.terminate(nil) }
                if let f = model.folder, FolderAccess.isCloud(f) {
                    Button("Allow Folder Again…") {
                        FolderAccess.forget(f)
                        FolderAccess.ask(for: f, attachedTo: NSApp.keyWindow) { allowed in if allowed { dismiss() } }
                    }
                    .help("Select the photo folder once more in the Open dialog, so macOS records it as your choice.")
                }
                Spacer()
                Button("Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open Privacy Settings") {
                    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(u)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(SheetMetrics.padding)
        .frame(width: SheetMetrics.width)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)")
                .font(.subheadline.weight(.semibold)).fontDesign(.rounded).monospacedDigit()
                .frame(width: 18, height: 18)
                .background(Color(nsColor: .quaternarySystemFill), in: Circle())
                .accessibilityHidden(true)
            Text(text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(n): \(text)")
    }
}

/// Every key, in the groups a photographer thinks in. Shown from the footer's keyboard button and Help ▸ Keyboard
/// Shortcuts (⌘/), so the footer itself only needs the few keys used all the time.
enum KeyList {
    static let groups: [(title: String, keys: [(String, String)])] = [
        ("Mark", [("K  .", "Keep both files"), ("X  ⌫", "Delete JPEG and RAW"), ("J", "Keep the JPEG only"), ("R", "Keep the RAW only"), ("U", "Clear the mark"),
                  ("⇧K", "Keep this frame, delete the rest of its burst"),
                  ("⇧J / ⇧R", "The same, keeping only this frame's JPEG / RAW"),
                  ("E", "Keep it and add to To Edit, or take it off")]),
        ("Select", [("⌘A", "Select all"), ("⇧ ←  →  ↑  ↓", "Select more"), ("⌘-click, ⇧-click", "Add a photo, or a run"),
                    ("Drag", "Select what the rectangle covers"), ("Esc", "Select one photo again")]),
        ("Look", [("Space", "Look closer"), ("S", "Open or close a stack"), ("I  ⌘I", "Details"), ("←  →  ↑  ↓", "Move"),
                  ("Home  End", "First, last photo"),
                  ("Z", "Actual size (in full screen)"), ("⌘=  ⌘−  ⌘0", "Zoom in, out, to fit (full screen)"), ("F", "Focus point (in full screen)"), ("Tab", "Developed RAW (in full screen)"),
                  ("Esc", "Back to the grid")]),
        ("Files", [("⌘]  ⌘[", "Turn right, left (written into the JPEG)"), ("⌘S", "Save edited details"), ("A", "Open in Affinity"), ("⇧⌘R", "Show in Finder"), ("⌘⌫", "Move marked photos to the Trash"), ("⌘Z", "Undo")]),
        ("Filters", [("⌘1 – ⌘5", "All, Unmarked, Kept, To Remove, To Edit")]),
    ]
}

/// The first thing a new user sees, and Help ▸ Welcome to Fuji Keep: what the app is for, in four steps, then the
/// keys that matter. Written for someone who has never culled a card, not as a list of shortcuts.
struct WelcomeSheet: View {
    @EnvironmentObject var model: CullModel
    @Environment(\.dismiss) private var dismiss

    private struct Step: Identifiable {
        let symbol: String, title: String, text: String, keys: [String]
        var id: String { title }
    }
    private let steps: [Step] = [
        .init(symbol: "photo.on.rectangle", title: "Look through your photos",
              text: "Move with the arrow keys, and press Space to look closer (Space or Esc comes back). Shots taken in a burst fold into one stack: S opens it.",
              keys: ["← →", "Space", "S"]),
        .init(symbol: "star", title: "Decide on each photo",
              text: "A photo counts as sorted once you decide on it. K keeps both files, X deletes both, J keeps only the JPEG and R only the RAW. U clears the mark. Moving on without a mark leaves it undecided. Select several (⌘-click, Shift-click, drag or ⌘A) to mark them at once.",
              keys: ["K", "X", "J", "R", "U"]),
        .init(symbol: "slider.horizontal.3", title: "Set aside the ones to edit",
              text: "E keeps a photo and sets it aside in To Edit, so you can find it again later. A opens it in Affinity. Keeping only the RAW puts it in To Edit for you.",
              keys: ["E", "A"]),
        .init(symbol: "trash", title: "Clean up when you're done",
              text: "Nothing is deleted while you mark. When you are finished, Move to Trash (top right, or ⌘⌫) shows you exactly what will go, and ⌘Z brings it back.",
              keys: ["⌘⌫", "⌘Z"]),
    ]

    var body: some View {
        // As Apple's own welcome sheets (TV, Music, Freeform) are laid out: everything on one leading edge, the app's
        // icon, a large title and a short introduction, then the steps, and the one way on centred at the bottom.
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 88, height: 88)
                .padding(.leading, -6)          // the icon's artwork sits inside a transparent margin: line it up
                .accessibilityHidden(true)
            Text("Welcome to Fuji Keep")
                .font(.largeTitle.weight(.bold))
                .padding(.top, 12)
                .accessibilityAddTraits(.isHeader)
            Text("Go through a card’s photos quickly, keep the good ones, and move the rest to the Trash.")
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

            VStack(alignment: .leading, spacing: 24) {
                ForEach(steps) { step in
                    HStack(alignment: .top, spacing: 14) {
                        Image(systemName: step.symbol)
                            .font(.title2.weight(.regular))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.tint)
                            .frame(width: 28, alignment: .leading)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(step.title).font(.headline)
                            Text(step.text).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                ForEach(step.keys, id: \.self) { k in KeyCap(key: k, title: nil, small: false) }
                            }
                            .padding(.top, 4)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Keys: " + step.keys.map(KeyCap.spoken).joined(separator: ", "))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 36)          // room between the introduction and the steps

            Text("You can open this again from the Help menu.")
                .font(.callout).foregroundStyle(.secondary)
                .padding(.top, 28)

            // One row on the trailing side, as Apple's own sheets end: the secondary link, then the solid primary
            // button (Return).
            HStack(alignment: .center, spacing: 20) {
                Spacer(minLength: 0)
                Button("Show All Keyboard Shortcuts") {
                    dismiss()
                    // After the welcome has gone: a window shows one sheet at a time.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.showKeys = true }
                }
                    .buttonStyle(.link)
                    .font(.callout)
                Button { dismiss() } label: { Text("Get Started").frame(minWidth: 140) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.extraLarge)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 32)
        }
        .padding(.horizontal, 48).padding(.top, 32).padding(.bottom, 32)
        .frame(width: 560, alignment: .leading)
    }
}

/// A key as a small keycap and what it does.
/// VoiceOver reads the key's name ("Command Delete"), not its symbols, which it would skip or spell out.
struct KeyCap: View {
    let key: String
    let title: String?
    var small = true
    /// On an accent-filled row: white text on a see-through white cap.
    var onAccent = false
    var body: some View {
        HStack(spacing: 4) {
            Text(key).font((small ? Font.caption : Font.subheadline).weight(.semibold)).fontDesign(.rounded)
                .foregroundStyle(onAccent ? Color.white : Color.primary)
                .padding(.horizontal, small ? 4 : 5).padding(.vertical, small ? 1 : 1.5)
                .background(onAccent ? Color.white.opacity(0.22) : Color(nsColor: .quaternarySystemFill),
                            in: RoundedRectangle(cornerRadius: small ? 3 : 4, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: small ? 3 : 4, style: .continuous)
                    .strokeBorder(onAccent ? Color.white.opacity(0.4) : Color(nsColor: .separatorColor), lineWidth: 0.5))
            if let title { Text(title).font(small ? .caption : .callout) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.map { "\(Self.spoken(key)): \($0)" } ?? Self.spoken(key))
    }

    /// A key's name as said aloud.
    static func spoken(_ key: String) -> String {
        let names: [(String, String)] = [("⌘", "Command "), ("⇧", "Shift "), ("⌥", "Option "), ("⌃", "Control "),
                                         ("⌫", "Delete"), ("←", "Left "), ("→", "Right "), ("↑", "Up "), ("↓", "Down "),
                                         ("–", " to ")]
        var s = key
        for (symbol, name) in names { s = s.replacingOccurrences(of: symbol, with: name) }
        return s.split(separator: " ").joined(separator: " ")
    }
}

/// Help ▸ Keyboard Shortcuts (⌘/): every key, in two columns so the sheet fits a laptop's window, with Done to close
/// it as Apple's own sheets do. The status bar no longer lists keys: what it says is about the photos.
struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: SheetMetrics.spacing) {
            Text("Keyboard Shortcuts").font(.title3.weight(.semibold))
            HStack(alignment: .top, spacing: 32) {
                column(KeyList.groups.prefix(2))
                column(KeyList.groups.dropFirst(2))
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(SheetMetrics.padding)
        .fixedSize()
    }

    private func column(_ groups: ArraySlice<(title: String, keys: [(String, String)])>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Array(groups), id: \.title) { g in
                VStack(alignment: .leading, spacing: 6) {
                    Text(g.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(g.keys, id: \.0) { k, v in KeyCap(key: k, title: v, small: false) }
                }
            }
        }
    }
}

/// Where the filters and their counts are. "bar" is the default: a filter bar over the grid. The earlier designs are
/// kept switchable (defaults write local.fuji-cull filterStyle footer|segments|sidebar): "footer" and "segments" put
/// a segmented control in the toolbar, with the counts in the footer or in the segments; "sidebar" lists the filters
/// in a source list with grey counts, as Mail and Notes count a mailbox's or folder's items.
enum CountStyle: String { case bar, footer, segments, sidebar }

/// The scope bar under the toolbar, as the Finder's search scope bar and Mail's mailbox bar: which photos the grid
/// shows, and nothing else. One row of the system's accessory-bar buttons, one per filter, each with its count; the one
/// being shown is drawn pressed in, as the system draws a chosen scope. How the grid is sorted and grouped is set from
/// the toolbar's Sort and View menus, where the Finder keeps its own view options.
struct FilterBar: View {
    var body: some View {
        HStack(spacing: 0) {
            FilterTabs()
            Spacer(minLength: 0)
        }
        .controlSize(.regular)
        .lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// How the grid is sorted, in the toolbar: a pull-down with the orders as a checked list, as the Finder's sort button.
struct SortMenu: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        Menu {
            Picker("Sort By", selection: Binding(get: { model.sortOrder }, set: { v in withAnimation(Motion.stack) { model.sortOrder = v } })) {
                ForEach(SortOrder.allCases) { o in Text(o.title).tag(o) }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort By: \(model.sortOrder.title)")
    }
}

/// How the grid is laid out, in the toolbar: set once rather than switched while sorting, so one pull-down holds them
/// all, as the Finder's View and Group items.
struct ViewOptionsMenu: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        Menu {
            Toggle("Group by Day", isOn: Binding(get: { model.groupByDay }, set: { v in withAnimation(Motion.stack) { model.groupByDay = v } }))
            Toggle("Stack Bursts", isOn: Binding(get: { model.stackBursts }, set: { v in withAnimation(Motion.stack) { model.stackBursts = v } }))
            Divider()
            Picker("New Photos", selection: $model.newStyle) {
                ForEach(NewStyle.allCases) { s in Text(s.title).tag(s) }
            }
            .pickerStyle(.inline)
            Toggle("Show Sorted Earlier", isOn: Binding(get: { model.showSorted }, set: { v in withAnimation(Motion.stack) { model.showSorted = v } }))
                .disabled(model.newStyle != .sections)
        } label: {
            Label("View", systemImage: "square.grid.2x2")
        }
        .help("Group by day, stack bursts, and how new photos are set apart")
    }
}

/// The counts, as the Finder's status bar gives "6 items": plain text in the window's footer, the filter being shown
/// in the primary colour and the others secondary. Numbers use tabular digits so they don't jiggle as they change.
struct FilterCounts: View {
    @EnvironmentObject var model: CullModel
    var onlyShown = false     // just the filter being shown, when the window is too narrow for all four
    var body: some View {
        (onlyShown ? [model.filter] : Filter.allCases).enumerated().reduce(Text("")) { text, e in
            let (i, f) = e
            let part = Text(f.phrase(model.count(f)))
                .foregroundStyle(model.filter == f ? Color.primary : Color.secondary)
            return i == 0 ? part : text + Text("  ·  ").foregroundStyle(Color(nsColor: .tertiaryLabelColor)) + part
        }
        .font(.subheadline.monospacedDigit())
        .lineLimit(1)
        .accessibilityLabel(Filter.allCases.map { f in f.phrase(model.count(f)) }.joined(separator: ", "))
    }
}

/// The filters as scope buttons: the system's accessory-bar style, which draws the chosen one pressed in and the rest
/// as plain text that lights up under the pointer, the look of the Finder's and Mail's scope bars. Each says its
/// name and its count; the count is quieter, in tabular digits so the row doesn't shift as photos are marked.
struct FilterTabs: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(Filter.allCases.enumerated()), id: \.element) { i, f in
                Toggle(isOn: Binding(get: { model.filter == f }, set: { if $0 { model.filter = f } })) {
                    HStack(spacing: 5) {
                        Text(f.short)
                        Text(model.count(f).formatted()).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .toggleStyle(.button)
                .help("Show \(f.phrase(model.count(f))) (⌘\(i + 1))")
                .accessibilityLabel("\(f.rawValue), \(model.count(f))")
            }
        }
        .buttonStyle(.accessoryBar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
    }
}

struct FilterSegments: NSViewRepresentable {
    @Binding var selection: Filter
    let titles: [String]
    let tips: [String]
    static let inset: CGFloat = 14

    func makeNSView(context: Context) -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: titles, trackingMode: .selectOne,
                                   target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        c.segmentStyle = .automatic
        c.setContentHuggingPriority(.required, for: .horizontal)
        return c
    }

    func updateNSView(_ c: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        let size = c.font?.pointSize ?? NSFont.systemFontSize
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let widest = titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let width = ceil(widest) + 2 * Self.inset
        for (i, t) in titles.enumerated() where i < c.segmentCount {
            if c.label(forSegment: i) != t { c.setLabel(t, forSegment: i) }
            c.setToolTip(tips[i], forSegment: i)
            c.setWidth(width, forSegment: i)
        }
        c.selectedSegment = Filter.allCases.firstIndex(of: selection) ?? 0
        c.invalidateIntrinsicContentSize()
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Filter>
        init(selection: Binding<Filter>) { self.selection = selection }
        @objc func changed(_ sender: NSSegmentedControl) {
            let i = sender.selectedSegment
            if Filter.allCases.indices.contains(i) { selection.wrappedValue = Filter.allCases[i] }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: CullModel
    @FocusState private var focused: Bool
    @AppStorage("filterStyle") private var countStyleRaw = CountStyle.bar.rawValue
    private var countStyle: CountStyle { CountStyle(rawValue: countStyleRaw) ?? .bar }

    var body: some View {
        Group {
            if countStyle == .sidebar {
                NavigationSplitView {
                    sidebar.navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 260)
                } detail: {
                    detail
                }
            } else {
                detail
            }
        }
        .onChange(of: model.filter) { _, _ in focused = true }    // keys go back to the photos after a filter click
    }

    /// The filters as a source list, each with its count as the list's own grey count (`.badge` in a sidebar List
    /// draws plain secondary text at the trailing edge, as Mail's unread counts or Notes' note counts).
    private var sidebar: some View {
        List(selection: Binding<Filter?>(get: { model.filter }, set: { if let f = $0 { model.filter = f } })) {
            Section("Photos") {
                ForEach(Filter.allCases) { f in
                    Label(f.rawValue, systemImage: f.symbol)
                        .badge(model.count(f))
                        .help("\(f.rawValue): \(f.phrase(model.count(f))) (⌘\((Filter.allCases.firstIndex(of: f) ?? 0) + 1))")
                        .tag(f)
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// The photo in full screen, with the details panel beside it when that is on. The panel is part of this view, not
    /// the window's inspector: the inspector (and so the grid's width) is the same before, during and after full screen.
    private var loupeLayout: some View {
        HStack(spacing: 0) {
            LoupePane()
            if model.loupePanelEmbedded {
                Divider()
                InfoPanel(drafts: model.drafts).frame(width: 290)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .transaction { $0.animation = nil }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            if countStyle == .bar, model.folder != nil, !model.loupe { FilterBar() }
            if model.folder == nil, let p = model.demoProgress {
                ProgressView(value: p) {
                    Text("Making the demo library…")
                } currentValueLabel: {
                    Text("\(Int(p * Double(Demo.photoCount))) of \(Demo.photoCount.formatted()) photos").monospacedDigit()
                }
                .frame(width: 300)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.folder == nil {
                // The system's empty state, as Photos or Mail show one: a symbol, a title, a line of help and the
                // actions, centred, rather than a bare sentence and buttons.
                ContentUnavailableView {
                    Label("No Photo Folder", systemImage: "photo.on.rectangle.angled")
                } description: {
                    Text("Choose the folder Fuji Import puts your photos in, or any folder of JPEG and RAW files.")
                } actions: {
                    Button("Choose Folder…") { model.chooseFolder() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                    Button("Try the Demo Library") { model.openDemo() }
                        .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.visible.isEmpty {
                // The grid stays in the tree, hidden, while a photo is open: taken out and put back it would start at the
                // top and scroll to the selection a frame later, which showed as a flash of the wrong rows on the way back.
                ZStack {
                    GridPane()
                        .opacity(model.loupe ? 0 : 1)
                        .allowsHitTesting(!model.loupe)
                        .accessibilityHidden(model.loupe)
                    if model.loupe { loupeLayout }
                }
                .transaction(value: model.loupe) { $0.animation = nil }
            } else if model.loupe {
                loupeLayout
            } else {
                ContentUnavailableView(emptyTitle, systemImage: model.filter.symbol, description: Text(emptyHint))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            StatusBar(shownLine: shownLine, showsCounts: countStyle == .footer)
        }
        .background(Palette.grid)
        .frame(minWidth: 360)   // the grid column's own minimum; with the details panel open it scrolls rather than reflows
        .inspector(isPresented: $model.showInfo) {
            InfoPanel(drafts: model.drafts).inspectorColumnWidth(min: 240, ideal: 290, max: 380)
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in model.refreshCloud() }
        // The demo's pretend uploads move along every couple of seconds, so the title's progress can be watched.
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if model.isDemo, model.demoUpload == .uploading { model.refreshCloud() }
        }
        // A customisable toolbar: right-click it for Icon and Text / Icon Only / Text Only, as in the Finder or Mail.
        // Icon Only is the default, as in Apple's own apps on macOS 26; the person's choice is kept after that.
        // The id names where macOS keeps the toolbar's saved layout. The progress item was added after the first layout was
        // saved, and a saved layout leaves later items out (they sit in the overflow or hidden): a new id starts clean.
        // The id names where macOS keeps the toolbar's saved layout; a saved layout leaves out items added later (Sort
        // and View moved here from the filter bar), so a new id starts clean.
        .toolbar(id: "cull.3") {
            // Folder button first, then the title, as the Finder puts its navigation buttons before the title.
            ToolbarItem(id: "folder", placement: .navigation) {
                Button { model.chooseFolder() } label: { Label("Open Folder", systemImage: "folder") }
                    .help("Choose the folder to cull (⌘O)")
            }
            SyncTitleItem(folder: model.folder, summary: model.syncSummary)
            ToolbarItem(id: "filter", placement: .principal) {
                // In the default style the filters are the bar over the grid; the sidebar is the control in that one.
                if countStyle == .footer || countStyle == .segments { filterControl }
            }
            TrailingSpacer()
            // .automatic, not .primaryAction: on macOS the primary action sits at the leading edge, right after the title.
            // Trailing, in the order the HIG gives a document window: what the window is doing (the progress), how the
            // content is shown (Sort, View), the action on it (Move to Trash), then the inspector toggle at the edge.
            ProgressToolbarItem(model: model)
            ViewToolbarItems(model: model)
            // The one action that applies the marks, so it says what it does and how many, in words, rather than an
            // icon only: red once something is marked for removal, as a destructive default action is.
            ToolbarItem(id: "trash", placement: .automatic) { TrashToolbarButton().environmentObject(model) }
            GroupGap(id: "gap.trash")
            // A toggle, so it shows pressed while the panel is open, as the Finder's and Mail's inspector buttons do.
            ToolbarItem(id: "details", placement: .automatic) { DetailsToolbarToggle().environmentObject(model) }
        }
        .background(ToolbarDefaults())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        // Keys (Space, the arrows, the marks) all go through this view, so it takes the focus back if a click on a
        // control inside the grid (a stack's count) moved it away, as the loupe once stopped opening after one.
        .onChange(of: focused) { _, now in
            // Unless a text field took it: the properties in the details panel are typed there.
            if !now, model.trashStep == nil { DispatchQueue.main.async { if !TextEditing.active { focused = true } } }
        }
        .onChange(of: model.focusPhotos) { _, _ in focused = true }
        .onChange(of: model.selection) { _, _ in if !focused { focused = true } }
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
        .onReceive(NotificationCenter.default.publisher(for: SelfSnapshot.trashDialog)) { _ in
            model.snapshotTrashDialog()
        }
        .onReceive(NotificationCenter.default.publisher(for: SelfSnapshot.details)) { _ in
            model.showInfo = true
        }
        .onReceive(NotificationCenter.default.publisher(for: SelfSnapshot.stacks)) { n in
            model.snapshotStacks(open: (n.object as? String) == "open")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        // One sheet for the whole Trash flow: it changes from checking to the confirmation to the progress in place.
        .sheet(isPresented: Binding(get: { model.trashStep != nil },
                                    set: { if !$0, !model.trashBusy { model.trashStep = nil } })) {
            TrashFlowSheet().environmentObject(model)
        }
        .sheet(isPresented: $model.showWelcome) { WelcomeSheet().environmentObject(model) }
        .sheet(isPresented: $model.showKeys) { ShortcutsSheet() }
        .onAppear {
            if !SelfSnapshot.drawsItself, !UserDefaults.standard.bool(forKey: "welcomeSeen") {
                UserDefaults.standard.set(true, forKey: "welcomeSeen")
                model.showWelcome = true
            }
        }
        .modifier(TitleWithSyncState(folder: model.folder, fallback: subtitle))
    }

    /// The filters as one segmented control, as Photos switches Years / Months / Days / All Photos: one choice
    /// out of four, so one control with a selected segment rather than four separate buttons. Text segments
    /// (the HIG asks for text or symbols, not both); the whole segment is the click target.
    private var filterControl: some View {
        FilterSegments(
            selection: $model.filter,
            titles: Filter.allCases.map { f in countStyle == .segments ? "\(f.short)  \(model.count(f))" : f.short },
            tips: Filter.allCases.enumerated().map { i, f in "\(f.rawValue): \(f.phrase(model.count(f))) (⌘\(i + 1))" })
        .fixedSize()
        .accessibilityLabel("Show")
    }

    /// "24 photos in 3 days · 2 stacks", for the footer: what the grid shows, as the Finder's status bar counts items.
    private var shownLine: String? {
        let n = model.visible.count
        guard n > 0 else { return nil }
        var parts = [model.filter == .all ? "\(n.formatted()) photo\(n == 1 ? "" : "s")" : "\(n.formatted()) of \(model.count(.all).formatted())"]
        let days = model.daysShown
        if days > 1 { parts[0] += " over \(days) days" }
        let stacks = model.stacksShown
        if stacks > 0 { parts.append("\(stacks) stack\(stacks == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    /// Under the folder's name: the Nextcloud state (the counts are in the footer), as Mail puts a mailbox's state
    /// under its name. Kept short: the title area shares the toolbar with the filters.
    private var subtitle: String {
        if countStyle != .segments { return model.syncSummary.text }   // counts are in the footer or the sidebar
        let n = model.visible.count
        let shown = model.filter == .all ? "\(n) photo\(n == 1 ? "" : "s")" : "\(n) of \(model.count(.all)) photos"
        return "\(shown) · \(model.syncSummary.text)"
    }

    private var emptyTitle: String {
        switch model.filter {
        case .all: return "No Photos"
        case .unmarked: return "Everything Is Marked"
        case .picks: return "Nothing Kept Yet"
        case .removing: return "Nothing to Remove"
        case .toEdit: return "Nothing to Edit"
        }
    }

    private var emptyHint: String {
        switch model.filter {
        case .all: return "This folder has no JPEG or RAW files."
        case .unmarked: return "Every photo has a mark."
        case .picks: return "Press K on a photo you want to keep."
        case .removing: return "Press X, J or R on a photo to mark what to remove."
        case .toEdit: return "Press E on a photo you want to edit. It keeps the photo, and counts as edited once an Affinity file with its name sits next to it."
        }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        // Holding an arrow key keeps moving, at the system's key repeat rate, as in the Finder. Every other key acts
        // once per press: a held P would mark and clear the same photo again and again, a held ⌘⌫ would ask twice.
        if TextEditing.active || model.textEditing { return .ignored }     // letters typed in a property are text, never marks
        if model.trashStep != nil { return .handled }       // the Trash sheet is up: no key marks or moves under it
        let isRepeat = press.phase.contains(.repeat)
        model.arrowRepeating = isRepeat
        if isRepeat, ![KeyEquivalent.leftArrow, .rightArrow, .upArrow, .downArrow].contains(press.key) { return .handled }
        if press.modifiers.contains(.command) {
            if press.key == .delete || press.key == .deleteForward { model.prepareTrash(); return .handled }
            return .ignored
        }
        // Shift-arrows grow the selection from where it started, as in the Finder.
        let extend = press.modifiers.contains(.shift)
        switch press.key {
        // As in Photos: Delete marks the photo for deletion (here only a mark, undone by ⌘Z; ⌘⌫ moves it), and Home and
        // End go to the first and last photo, as in any scrolling list.
        case .delete, .deleteForward:
            // Not a toggle, unlike X: a second press on a photo already marked must not clear the mark.
            if model.selection.flatMap({ model.marks[$0] }) != .reject || model.bulk { model.mark(.reject) }
        case .home: model.jump(toStart: true)
        case .end: model.jump(toStart: false)
        case .leftArrow: if extend { model.extend(-1, rows: false) } else { model.move(-1) }
        case .rightArrow: if extend { model.extend(1, rows: false) } else { model.move(1) }
        case .upArrow: if extend { model.extend(-1, rows: true) } else { model.moveRow(-1) }
        case .downArrow: if extend { model.extend(1, rows: true) } else { model.moveRow(1) }
        case .space, .return: model.loupe.toggle()
        case .escape:
            if model.bulk { model.deselectAll() }
            else if model.actualSize { model.actualSize = false } else { model.loupe = false }
        case .tab where model.loupe: model.toggleRAW()
        default:
            switch press.characters.lowercased() {
            case "k", "p", ".":      // P, the key's old name (Pick), still works; "." is Photos' Favorite
                switch KeepKey.action(characters: press.characters, shift: press.modifiers.contains(.shift)) {
                case .keepOnlyThisFrame?: model.keepOnlyThisFrame()
                default: model.keep()
                }
            case "j" where press.modifiers.contains(.shift): model.keepOnlyThisFrame(as: .jpegOnly)
            case "r" where press.modifiers.contains(.shift): model.keepOnlyThisFrame(as: .rawOnly)
            case "x": model.mark(.reject)
            case "j": model.mark(.jpegOnly)
            case "r": model.mark(.rawOnly)
            case "u", "0": model.mark(nil)
            case "a": model.openInAffinity()
            case "e": model.toggleEdit()
            case "f": if model.loupe { model.zoomToFocus() } else { model.loupe = true; model.zoomToFocus() }
            case "g": model.showFocus.toggle()
            case "i": model.toggleDetails()
            case "z": if model.loupe { model.toggleZoom() } else { model.loupe = true; model.actualSize = true }
            case "s": withAnimation(Motion.stack) { model.toggleStack() }
            default: return .ignored
            }
        }
        return .handled
    }
}

@main
struct FujiCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = CullModel()

    var body: some Scene {
        Window("Fuji Keep", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minHeight: 520)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            // Fuji Keep ▸ About: what the app is, its licence, and that it has nothing to do with Fujifilm itself.
            CommandGroup(replacing: .appInfo) {
                Button("About Fuji Keep") { AboutPanel.show() }
            }
            CommandGroup(replacing: .undoRedo) {
                // In a text field the Edit menu is the text's own.
                Button("Undo") { model.undoCommand() }
                    .keyboardShortcut("z").disabled(!model.canUndo && !model.textEditing && !model.draftUndo)
            }
            // Photos aren't cut, copied or pasted, but the text of a property is.
            CommandGroup(replacing: .pasteboard) {
                Button("Cut") { TextEditing.send("cut:") }.keyboardShortcut("x").disabled(!model.textEditing)
                Button("Copy") { TextEditing.send("copy:") }.keyboardShortcut("c")
                Button("Paste") { TextEditing.send("paste:") }.keyboardShortcut("v").disabled(!model.textEditing)
                Divider()
                Button("Select All") { if model.textEditing { TextEditing.send("selectAll:") } else { model.selectAll() } }.keyboardShortcut("a")
                    .disabled((model.folder == nil || model.loupe) && !model.textEditing)
                Button("Deselect All") { model.deselectAll() }.keyboardShortcut("a", modifiers: [.command, .option])
                    .disabled(!model.bulk)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("Reload") { model.reload() }.keyboardShortcut("r")
            }
            InspectorCommands()
            CommandGroup(after: .toolbar) {
                ForEach(Array(Filter.allCases.enumerated()), id: \.element) { i, f in
                    Button("Show \(f.rawValue)") { model.filter = f }
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
                Divider()
                Button("Fit Photos to Window") { model.refit += 1 }.keyboardShortcut("k", modifiers: [.command, .option])
                Button("Zoom In") { if !model.actualSize { model.toggleZoom() } }.keyboardShortcut("=").disabled(!model.loupe)
                Button("Zoom Out") { if model.actualSize { model.toggleZoom() } }.keyboardShortcut("-").disabled(!model.loupe)
                Button("Zoom to Fit") { if model.actualSize { model.toggleZoom() } }.keyboardShortcut("0").disabled(!model.loupe)
                Divider()
                Picker("Sort", selection: Binding(get: { model.sortOrder }, set: { model.sortOrder = $0 })) {
                    ForEach(SortOrder.allCases) { o in Text(o.title).tag(o) }
                }
                Toggle("Group by Day", isOn: Binding(get: { model.groupByDay }, set: { model.groupByDay = $0 }))
                Toggle("Stack Bursts", isOn: Binding(get: { model.stackBursts }, set: { model.stackBursts = $0 }))
                Picker("New Photos", selection: Binding(get: { model.newStyle }, set: { model.newStyle = $0 })) {
                    ForEach(NewStyle.allCases) { s in Text(s.title).tag(s) }
                }
                Toggle("Show Sorted Earlier", isOn: Binding(get: { model.showSorted }, set: { model.showSorted = $0 }))
                    .disabled(model.newStyle != .sections)
                Button("Expand All Stacks") { withAnimation(Motion.stack) { model.openAllStacks(true) } }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option]).disabled(!model.stackBursts)
                Button("Collapse All Stacks") { withAnimation(Motion.stack) { model.openAllStacks(false) } }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option]).disabled(!model.stackBursts)
            }
            CommandMenu("Photo") {
                Button("Keep Both") { model.mark(.pick) }
                Button("Delete JPEG and RAW") { model.mark(.reject) }
                Button("Keep JPEG Only") { model.mark(.jpegOnly) }
                Button("Keep RAW Only") { model.mark(.rawOnly) }
                Button("Clear Mark") { model.mark(nil) }
                Button("Keep Only This Frame of the Burst") { model.keepOnlyThisFrame() }
                Button("Keep Only This Frame, JPEG Only") { model.keepOnlyThisFrame(as: .jpegOnly) }
                Button("Keep Only This Frame, RAW Only") { model.keepOnlyThisFrame(as: .rawOnly) }
                Divider()
                Button("Open or Close Stack") { withAnimation(Motion.stack) { model.toggleStack() } }.disabled(!model.stackBursts || model.loupe)
                Divider()
                Button("Add to or Remove from To Edit") { model.toggleEdit() }
                Button("Open in Affinity") { model.openInAffinity() }
                Divider()
                Button("Turn Right") { model.turn(clockwise: 1) }.keyboardShortcut("]").disabled(model.editBusy)
                Button("Turn Left") { model.turn(clockwise: -1) }.keyboardShortcut("[").disabled(model.editBusy)
                Divider()
                Button(model.infoOpen ? "Hide Details" : "Show Details") { model.toggleDetails() }.keyboardShortcut("i")
                Button("Show in Finder") { model.showInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Mark All as Sorted") { model.markAllSorted() }.disabled(model.folder == nil)
                Button("Mark All as New") { model.markAllNew() }.disabled(model.folder == nil)
                Divider()
                // ⌘⌫ in a text field deletes back to the start of the line, as everywhere on the Mac.
                Button("Move Marked to Trash…") { if model.textEditing { TextEditing.send("deleteToBeginningOfLine:") } else { model.prepareTrash() } }
                    .keyboardShortcut(.delete, modifiers: .command)
            }
        }
        .commands {
            // Replaces the stock "Fuji Keep Help" item, which only says help isn't available: it opens the guide.
            CommandGroup(replacing: .help) {
                Button("Fuji Keep Help") { NSWorkspace.shared.open(AboutPanel.guide) }
                Divider()
                Button("Welcome to Fuji Keep") { model.showWelcome = true }
                Button("Keyboard Shortcuts") { model.showKeys = true }.keyboardShortcut("/", modifiers: .command)
                Divider()
                if model.isDemo {
                    Button("Leave Demo Library") { model.leaveDemo() }
                } else {
                    Button("Open Demo Library") { model.openDemo() }
                }
                Menu("Demo") {
                    Picker("Upload State", selection: Binding(get: { model.demoUpload }, set: { model.setDemoUpload($0) })) {
                        ForEach(Demo.Upload.allCases) { u in Text(u.rawValue).tag(u) }
                    }
                    Divider()
                    Toggle("Ask for Folder Access on Next Move",
                           isOn: Binding(get: { model.demoAskAccess }, set: { model.setDemoAskAccess($0) }))
                    Toggle("macOS Refuses Moves", isOn: Binding(get: { model.demoRefuses }, set: { model.setDemoRefuses($0) }))
                    Button("Show Permission Problem") { model.showDemoDenial() }
                    Divider()
                    Button("Mark Some Photos at Random") { model.demoMarkRandom(0.3) }
                    Button("Clear All Marks") { model.demoClearMarks() }
                    Divider()
                    Button("Make the Demo Library Again") { model.openDemo(fresh: true) }
                }
                .disabled(!model.isDemo)
            }
        }
        Settings {
            SettingsView().environmentObject(model)
        }
    }
}

/// The standard About panel, with a line on what the app is and where its guide and licence are.
@MainActor
enum AboutPanel {
    static let guide = URL(string: "https://github.com/BSoDium/Fuji-import/blob/main/cull/README.md")!

    static func show() {
        let body = NSMutableAttributedString(
            string: "Go through a card’s RAW and JPEG photos, keep the good ones, and move the rest to the Trash.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor])
        body.append(NSAttributedString(string: "Fuji Keep Guide", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .link: guide]))
        body.append(NSAttributedString(
            string: "\n\nOpen source under the MIT License. Not made by or affiliated with Fujifilm.",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]))
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        body.addAttribute(.paragraphStyle, value: centred, range: NSRange(location: 0, length: body.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: body])
        NSApp.activate()
    }
}

/// Fuji Keep ▸ Settings (⌘,): how the grid is laid out (the View menu's choices, found here too, as Apple's apps
/// keep them in both) and how bursts are grouped.
struct SettingsView: View {
    @EnvironmentObject var model: CullModel
    var body: some View {
        Form {
            Section("Grid") {
                Picker("Sort", selection: $model.sortOrder) {
                    ForEach(SortOrder.allCases) { o in Text(o.title).tag(o) }
                }
                Toggle("Group by day", isOn: $model.groupByDay)
                Picker("New photos", selection: $model.newStyle) {
                    ForEach(NewStyle.allCases) { s in Text(s.title).tag(s) }
                }
                Toggle("Show photos sorted earlier", isOn: $model.showSorted)
                    .disabled(model.newStyle != .sections)
            }
            Section {
                Picker("K keeps", selection: $model.keepKind) {
                    ForEach(KeepKind.allCases) { k in Text(k.title).tag(k) }
                }
            } header: {
                Text("Keeping")
            } footer: {
                Text("What K and ⇧K keep of a photo with both a JPEG and a RAW. The other file is marked for the Trash, "
                     + "and nothing moves until you confirm with ⌘⌫. J and R always keep only the JPEG or only the RAW, "
                     + "and the Photo menu's Keep Both keeps both. A photo with one file is simply kept.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Toggle("Stack bursts", isOn: $model.stackBursts)
                Picker("Longest pause in a burst", selection: $model.burstGap) {
                    ForEach(Array(stride(from: Stacks.gapRange.lowerBound, through: Stacks.gapRange.upperBound, by: 1)), id: \.self) { s in
                        Text(s == Stacks.defaultGap ? "\(Int(s)) seconds (default)" : "\(Int(s)) second\(s == 1 ? "" : "s")").tag(s)
                    }
                }
                .disabled(!model.stackBursts)
            } header: {
                Text("Bursts")
            } footer: {
                Text("Photos form one burst as long as each follows the one before within this time, however long the "
                     + "burst lasts. Camera file times are in 2-second steps, so keep it at 3 seconds or more. "
                     + "Stacks only change how the grid shows photos: every mark stays on the frame it was given to.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Sets the toolbar to Icon Only the first time the app runs (labels under every symbol is what made the toolbar
/// look like an iPad's); after that, whatever the person picks in the toolbar's menu is kept.
struct ToolbarDefaults: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            let key = "toolbarDisplayModeSetIconOnly.cull2"
            guard !UserDefaults.standard.bool(forKey: key), let toolbar = v.window?.toolbar else { return }
            toolbar.displayMode = .iconOnly
            UserDefaults.standard.set(true, forKey: key)
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // A folder passed on the command line is read by CullModel. Without this, AppKit treats it as a file to open
    // and SwiftUI then skips opening the main window at launch.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// `open -a "Fuji Keep" FOLDER`, as Fuji Import's Review Photos button does: opens FOLDER as Open Folder… would
    /// (ignored while files move to the Trash). At launch, after the folder the app would have opened by itself.
    func application(_ sender: NSApplication, open urls: [URL]) {
        // fujicull://photo/ID, from a click on a photo in the Next Up widget; fujicull://open only brings the app up.
        if let link = urls.first(where: { $0.scheme == "fujicull" }) {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                if link.host == "photo" { CullModel.current?.openFromWidget(String(link.path.dropFirst())) }
            }
            return
        }
        guard let folder = urls.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        else { return }
        MainActor.assumeIsolated {
            if let model = CullModel.current { model.open(folder) } else { CullModel.pendingFolder = folder }
        }
    }
    /// Quitting while files move to the Trash waits for the photo in hand, so no RAW is left without its JPEG and the
    /// trash log is complete.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { CullModel.current?.shouldQuit() ?? .terminateNow }
    }
    /// Marks are written on a queue of their own: the last change is on disk before the app goes.
    func applicationWillTerminate(_ notification: Notification) { MarkSaver.shared.flush(); ReviewSaver.shared.flush() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let path = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] {
            // FUJI_CULL_SNAPSHOT_APPEARANCE=light|dark draws the snapshot in that appearance, whatever the system's.
            switch ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT_APPEARANCE"] {
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            default: break
            }
            SelfSnapshot.schedule(to: path)
        }
    }
}

/// For development: FUJI_CULL_ROUNDTRIP=1. Opens full screen, leaves it again, and samples the grid's scroll view (its
/// frame, its document's size, the column count) every 30 ms from before to a second after leaving. The grid is
/// identical throughout, or the report says FAIL with what it saw.
@MainActor
enum RoundTrip {
    static func run(window: NSWindow, model: CullModel, done: @escaping (String) -> Void) {
        func scrollViews(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
        func probe() -> String {
            guard let content = window.contentView,
                  let sv = scrollViews(content).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
            else { return "no grid" }
            let d = sv.documentView?.frame.size ?? .zero
            // The content's height is left out: a lazy grid's is an estimate that moves as rows are realised, whether or
            // not anything was resized. Width and columns fix the size of every tile.
            // And where it is scrolled to: a grid rebuilt on the way back starts at the top for a frame or two.
            return String(format: "scroll view %.0fx%.0f, content %.0f wide, %d columns, scrolled to %.0f", sv.frame.width, sv.frame.height, d.width, model.columns, sv.contentView.bounds.origin.y)
        }
        final class Seen: @unchecked Sendable { var list: [String] = []; var pre: [String] = []; var stable = 0; var waited = 0.0; var last = "" }
        let seen = Seen()
        let panel = model.showInfo ? "panel open in the grid" : "panel closed in the grid"
        // First let the grid settle (photos measured, stacks formed, a panel opened by the run slid out): the baseline
        // is the first state that stays the same for a second.
        func settle(_ next: @escaping @MainActor () -> Void) {
            let timer = Timer(timeInterval: 0.2, repeats: true) { t in
                MainActor.assumeIsolated {
                    let p = probe()
                    if p != seen.last { seen.pre.append(p) }
                    seen.stable = p == seen.last ? seen.stable + 1 : 0
                    seen.last = p
                    seen.waited += 0.2
                    guard seen.stable >= 10 || seen.waited >= 14 else { return }
                    t.invalidate()
                    next()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        // Start from a photo well down the grid, so a grid that comes back at the top is seen.
        let ids = model.shownIDs
        if ids.count > 40 { model.selection = ids[ids.count * 2 / 3] }
        settle {
            seen.list = [probe()]
            model.loupe = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                model.loupe = false
                let start = CACurrentMediaTime()
                let timer = Timer(timeInterval: 0.03, repeats: true) { t in
                    MainActor.assumeIsolated {
                        let p = probe()
                        if p != seen.list.last { seen.list.append(p) }
                        guard CACurrentMediaTime() - start >= 1.5 else { return }
                        t.invalidate()
                        let same = Set(seen.list).count == 1
                        done("roundtrip (\(panel)): \(same ? "PASS, grid identical before, during and after: " : "FAIL, the grid changed: ")"
                             + seen.list.joined(separator: " -> ") + "\n  settling beforehand: " + seen.pre.joined(separator: " -> ") + "\n")
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }
}

/// For development: FUJI_CULL_SCROLL_BENCH=8 (with FUJI_CULL_SNAPSHOT) scrolls the grid down and back up at
/// FUJI_CULL_SCROLL_SPEED points a second (a fast fling, 12000 unless asked) for that many seconds, stepping it from
/// a 120 Hz timer, and reports how late the main thread let the steps run: what a fast scroll feels like as hitches.
@MainActor
enum ScrollBench {
    static func run(window: NSWindow, seconds: Double, speed: Double, done: @escaping (String) -> Void) {
        func scrollViews(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
        guard let content = window.contentView,
              let sv = scrollViews(content).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        else { done("bench: no scroll view\n"); return }
        final class Run: @unchecked Sendable {   // touched only on the main thread, from the timer
            var gaps: [Double] = []
            var last = CACurrentMediaTime()
            var start = CACurrentMediaTime()
            var direction = 1.0
            var y = 0.0
            var done: ((String) -> Void)?
        }
        let r = Run()
        r.y = sv.contentView.bounds.origin.y
        r.done = done
        nonisolated(unsafe) let scroll = sv
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { t in
            MainActor.assumeIsolated {
                let sv = scroll
                let now = CACurrentMediaTime()
                let dt = now - r.last
                r.gaps.append(dt)
                r.last = now
                let maxY = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
                r.y += r.direction * speed * dt
                if r.y >= maxY { r.y = maxY; r.direction = -1 } else if r.y <= 0 { r.y = 0; r.direction = 1 }
                sv.contentView.scroll(to: NSPoint(x: sv.contentView.bounds.origin.x, y: r.y))
                sv.reflectScrolledClipView(sv.contentView)
                guard now - r.start >= seconds else { return }
                t.invalidate()
                let sorted = r.gaps.dropFirst().sorted()
                func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000 }
                let hitches = sorted.filter { $0 > 1.0 / 30 }.count
                let worst = (sorted.last ?? 0) * 1000
                r.done?(String(format: "bench: %.1f s, %d steps, step gap p50 %.1f ms p95 %.1f ms p99 %.1f ms worst %.0f ms, %d hitches over 33 ms, document height %.0f pt\n",
                               now - r.start, sorted.count, pct(0.5), pct(0.95), pct(0.99), worst, hitches, sv.documentView?.frame.height ?? 0))
                r.done = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}

/// A stack of frames to measure, safe to use from the measuring threads.
final class ScoreStack: @unchecked Sendable {
    struct Job { let id: String; let url: URL; let raw: URL? }
    private let lock = NSLock()
    private var jobs: [Job] = []
    func push(_ id: String, _ url: URL, _ raw: URL?) { lock.lock(); jobs.append(Job(id: id, url: url, raw: raw)); lock.unlock() }
    func pop() -> Job? { lock.lock(); defer { lock.unlock() }; return jobs.popLast() }
}

/// For development: FUJI_CULL_SCORE_CHECK=1 (with FUJI_CULL_SNAPSHOT, on the demo) starts three flings in a row one second
/// after launch, while the first scores are still being worked out, then waits for the scoring to finish and says how
/// many frames of bursts got a score. Scores are held back while the grid scrolls, so this shows none went missing.
@MainActor enum ScoreCheck {
    static func run(window: NSWindow, model: CullModel, done: @escaping (String) -> Void) {
        var log = ""
        func fling(_ n: Int) {
            guard n > 0 else { wait(Date()); return }
            let c = model.scoreCounts()
            log += "before fling: \(c.scored) of \(c.requested) asked for are scored, \(c.measuring) measuring, \(c.unflushed) waiting\n"
            ScrollBench.run(window: window, seconds: 2.5, speed: 4000) { _ in fling(n - 1) }
        }
        func wait(_ since: Date) {
            let c = model.scoreCounts()
            if !model.isMeasuring || Date().timeIntervalSince(since) > 90 {
                // Every frame asked for is scored, or could not be measured: none was dropped on the way.
                let ok = !model.isMeasuring && c.requested > 0 && c.scored + c.unmeasurable == c.requested
                log += String(format: "score check: %d frames asked for, %d scored, %d could not be measured, %d measuring, %d waiting, %.1f s after the last fling: %@\n",
                              c.requested, c.scored, c.unmeasurable, c.measuring, c.unflushed, Date().timeIntervalSince(since), ok ? "ok" : "FAIL")
                done(log); return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { wait(since) }
        }
        fling(3)
    }
}

/// For development: FUJI_CULL_REFIT_CHECK=1 (with FUJI_CULL_SNAPSHOT, on the demo): opens the details panel, narrows the
/// window, and says how many columns the grid had before, with the panel open and the window narrowed, and after Fit
/// Photos to Window. After it the grid must have fewer columns than just before it.
@MainActor
enum RefitCheck {
    static func run(window: NSWindow, model: CullModel, done: @escaping (String) -> Void) {
        func width(_ w: Double) { var f = window.frame; f.size.width = w; window.setFrame(f, display: true) }
        func later(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }
        width(1700)
        later(2) {
            NotificationCenter.default.post(name: SelfSnapshot.details, object: nil)
            later(2.5) {
                let wide = model.columns
                width(1000)
                later(2) {
                    let narrowed = model.columns
                    model.refit += 1
                    later(2) {
                        let refitted = model.columns
                        done("refit check: \(wide) columns wide, \(narrowed) narrowed with the panel open, \(refitted) after Fit Photos to Window: \(refitted < narrowed ? "ok" : "FAIL, the grid kept its columns")\n")
                    }
                }
            }
        }
    }
}

/// For development: FUJI_CULL_RESIZE_BENCH=1 (with FUJI_CULL_SNAPSHOT, on the demo) first scrolls the grid through every
/// row (so they are all laid out, as after a while of looking through a big folder), then drags the window's width
/// back and forth between 900 and 1700 pt in 6 pt steps, and reports how long each step took until the window was
/// laid out and drawn: what resizing, or the window opening at its saved size, feels like.
@MainActor
enum ResizeBench {
    static func run(window: NSWindow, done: @escaping (String) -> Void) {
        func scrollViews(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
        // The library may still be loading: look for the grid for up to 30 s.
        func find() -> NSScrollView? {
            guard let content = window.contentView else { return nil }
            return scrollViews(content).filter { ($0.documentView?.frame.height ?? 0) > 500 }
                .max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) })
        }
        func attempt(_ n: Int) {
            if let sv = find() { start(sv) }
            else if n < 60 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { attempt(n + 1) } }
            else {
                let names = window.contentView.map { scrollViews($0).map { "\(Int($0.documentView?.frame.height ?? -1))" } } ?? []
                done("resize bench: no scroll view (found \(names))\n")
            }
        }
        func start(_ sv: NSScrollView) {
        run2(sv)
        }
        func run2(_ sv: NSScrollView) {
        let height = sv.documentView?.frame.height ?? 0
        let page = max(200, sv.contentView.bounds.height * 0.8)
        // Down through everything, a page every few turns, so the lazy grid lays out each row once.
        func scrollStep(_ y: Double) {
            if y > height {
                sv.contentView.scroll(to: .zero); sv.reflectScrolledClipView(sv.contentView)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { sweepAll() }
                return
            }
            sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { scrollStep(y + page) }
        }
        var report = ""
        func sweep(_ label: String, then next: @escaping () -> Void) {
            var times: [Double] = []
            let lo = 900.0, hi = 1700.0, stepW = 6.0
            var widths: [Double] = []
            var w = hi
            while w > lo { w -= stepW; widths.append(w) }
            while w < hi { w += stepW; widths.append(w) }
            widths += widths.prefix(66)   // down again a little
            let before = window.frame
            func go(_ i: Int) {
                guard i < widths.count else {
                    var f = before; f.size.width = hi; window.setFrame(f, display: true)
                    let s = times.sorted()
                    func pct(_ p: Double) -> Double { s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] * 1000 }
                    let over = s.filter { $0 > 1.0 / 30 }.count, over60 = s.filter { $0 > 1.0 / 55 }.count
                    let mean = s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count) * 1000
                    report += String(format: "resize bench %@: %d steps, document %.0f pt, step p50 %.1f ms p95 %.1f ms worst %.0f ms mean %.1f ms (%.0f fps), %d over 18 ms, %d over 33 ms\n",
                                     label, s.count, height, pct(0.5), pct(0.95), (s.last ?? 0) * 1000, mean, mean > 0 ? 1000 / mean : 0, over60, over)
                    next()
                    return
                }
                let t0 = CACurrentMediaTime()
                var f = before; f.size.width = widths[i]
                window.setFrame(f, display: true)
                window.displayIfNeeded()
                // One more turn of the run loop: SwiftUI's own update after the resize.
                DispatchQueue.main.async { times.append(CACurrentMediaTime() - t0); go(i + 1) }
            }
            go(0)
        }
        // First while scores and thumbnails are still being made (as when a folder has just been opened), then
        // once they are all done (as when looking through it).
        func settle(_ n: Int, then next: @escaping () -> Void) {
            if (CullModel.current?.isMeasuring ?? false) && n < 120 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { settle(n + 1, then: next) } }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: next) }
        }
        func sweepAll() {
            sweep("busy") { settle(0) { sweep("idle") { done(report) } } }
        }
        scrollStep(0)
        }
        attempt(0)
    }
}

/// For development: FUJI_CULL_SELECT_BENCH=60 (with FUJI_CULL_SNAPSHOT and the demo) clicks that many photos on screen
/// in turn, as fast as the app takes them, and reports how long each took until the window had been updated.
@MainActor
enum SelectBench {
    static func run(model: CullModel, count: Int, done: @escaping (String) -> Void) {
        final class Run: @unchecked Sendable { var total: [Double] = []; var call: [Double] = [] }
        let r = Run()
        let ids = Array(model.shownIDs.prefix(60))
        guard !ids.isEmpty else { done("select bench: no photos\n"); return }

        func step(_ i: Int) {
            guard i < count else {
                func pct(_ p: Double) -> Double { let s = r.total.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] * 1000 }
                let calls = r.call.sorted()
                done(String(format: "select bench: %d clicks, until drawn p50 %.1f ms p95 %.1f ms worst %.1f ms; click() itself p50 %.2f ms\n",
                            count, pct(0.5), pct(0.95), (r.total.max() ?? 0) * 1000, (calls.isEmpty ? 0 : calls[calls.count / 2]) * 1000))
                return
            }
            let t0 = CACurrentMediaTime()
            model.click(ids[(i * 7) % ids.count])
            r.call.append(CACurrentMediaTime() - t0)
            DispatchQueue.main.async { DispatchQueue.main.async { r.total.append(CACurrentMediaTime() - t0); step(i + 1) } }
        }
        step(0)
    }
}

/// For development: FUJI_CULL_ARROW_BENCH=N (with FUJI_CULL_SNAPSHOT, on the demo) holds the right arrow key down for N steps, one
/// every 33 ms as the key repeats, and FUJI_CULL_MARQUEE_BENCH=N drags a selection rectangle down the grid in N steps of a
/// few photos; each reports the time from the step until the window was updated, and the steps that took over 33 ms.
@MainActor
enum HoldBench {
    static func run(model: CullModel, count: Int, marquee: Bool, done: @escaping (String) -> Void) {
        final class Run: @unchecked Sendable { var total: [Double] = [] }
        let r = Run()
        let ids = model.shownIDs
        guard ids.count > 10 else { done("hold bench: no photos\n"); return }
        if marquee { model.marqueeActive = true } else { model.arrowRepeating = true }
        func step(_ i: Int) {
            guard i < count else {
                if marquee { model.marqueeActive = false } else { model.arrowRepeating = false }
                let s = r.total.sorted()
                func pct(_ p: Double) -> Double { s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] * 1000 }
                done(String(format: "%@ bench: %d steps, until drawn p50 %.1f ms p95 %.1f ms worst %.1f ms, %d over 33 ms\n",
                            marquee ? "marquee" : "arrow", count, pct(0.5), pct(0.95), (s.last ?? 0) * 1000, s.filter { $0 > 1.0 / 30 }.count))
                return
            }
            let t0 = CACurrentMediaTime()
            if marquee { model.selectByMarquee(base: [], hit: Array(ids.prefix(min(ids.count, 3 + i * 4)))) } else { model.move(1) }
            DispatchQueue.main.async { DispatchQueue.main.async {
                r.total.append(CACurrentMediaTime() - t0)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { step(i + 1) }
            } }
        }
        step(0)
    }
}

/// For development: FUJI_CULL_MARK_BENCH=40 (with FUJI_CULL_SNAPSHOT, and FUJI_CULL_HOME or the demo) presses mark
/// keys that many times, as fast as the app takes them, and reports how long each took until the window had been
/// updated: what marking through a card feels like.
@MainActor
enum MarkBench {
    static func run(model: CullModel, count: Int, done: @escaping (String) -> Void) {
        final class Run: @unchecked Sendable { var total: [Double] = []; var call: [Double] = [] }
        let r = Run()
        let keys: [Mark?] = [.reject, .pick, .reject, nil]
        func step(_ i: Int) {
            guard i < count else {
                func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count) * p))] * 1000 }
                done(String(format: "mark bench: %d presses, until drawn p50 %.1f ms p95 %.1f ms worst %.1f ms; mark() itself p50 %.1f ms p95 %.1f ms\n",
                            count, pct(r.total, 0.5), pct(r.total, 0.95), (r.total.max() ?? 0) * 1000, pct(r.call, 0.5), pct(r.call, 0.95)))
                return
            }
            let t0 = CACurrentMediaTime()
            if keys[i % keys.count] == nil { model.move(1) } else { model.mark(keys[i % keys.count]) }
            r.call.append(CACurrentMediaTime() - t0)
            // Two turns of the run loop: SwiftUI lays out and draws in between.
            DispatchQueue.main.async { DispatchQueue.main.async { r.total.append(CACurrentMediaTime() - t0); step(i + 1) } }
        }
        step(0)
    }
}

/// For development: `FUJI_CULL_SNAPSHOT=/tmp/shot` makes the app draw its own window, toolbar included, into
/// /tmp/shot-<mode>.png for each toolbar display mode (what the toolbar's right-click menu offers), and describe the
/// toolbar in /tmp/shot.txt. An app may always draw its own views, so this needs no Screen Recording or
/// accessibility permission, and no one at the Mac. FUJI_CULL_SNAPSHOT_QUIT=1 quits afterwards.
@MainActor
enum SelfSnapshot {
    static func schedule(to base: String) {
        let env = ProcessInfo.processInfo.environment
        let delay = Double(env["FUJI_CULL_SNAPSHOT_DELAY"] ?? "") ?? 4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            // In front, as a window being used is: the key window's controls (the default button) draw in colour.
            NSApp.activate()
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.toolbar != nil })
                ?? NSApp.windows.first(where: \.isVisible) else {
                try? "no window\n".write(toFile: base + ".txt", atomically: true, encoding: .utf8)
                return
            }
            // FUJI_CULL_SNAPSHOT_WIDTH=900 sizes the window first; FUJI_CULL_SNAPSHOT_INFO=1 opens the details panel.
            // Always sized (1360 x 900 unless asked): a run would otherwise get the size the last one left behind.
            window.makeKeyAndOrderFront(nil)     // before sizing: ordering front would fit the window to a small screen
            var f = window.frame
            f.size.width = Double(env["FUJI_CULL_SNAPSHOT_WIDTH"] ?? "") ?? 1360
            let h = Double(env["FUJI_CULL_SNAPSHOT_HEIGHT"] ?? "") ?? 900
            f.origin.y += f.size.height - h; f.size.height = h
            window.setFrame(f, display: true)
            if env["FUJI_CULL_SNAPSHOT_INFO"] == "1" { NotificationCenter.default.post(name: details, object: nil) }
            // FUJI_CULL_SNAPSHOT_ADJUST=1 (demo only): the selected photo turned right and given a camera name.
            if env["FUJI_CULL_SNAPSHOT_ADJUST"] == "1" { CullModel.current?.snapshotEdit() }
            // FUJI_CULL_SNAPSHOT_EDIT=add|focus|invalid|pending|save|remove (demo only, with _INFO=1): the property editor in that state.
            if let how = env["FUJI_CULL_SNAPSHOT_EDIT"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NotificationCenter.default.post(name: editor, object: how) }
            }
            if let st = env["FUJI_CULL_SNAPSHOT_STACK"] { NotificationCenter.default.post(name: stacks, object: st) }
            // FUJI_CULL_SNAPSHOT_NEW=sections|divider (demo only): that style, a third of the new photos looked at.
            // FUJI_CULL_SNAPSHOT_LOUPE=burst (demo only): the loupe on a frame of a burst, with its strip.
            if let ns = env["FUJI_CULL_SNAPSHOT_NEW"] {
                CullModel.current?.snapshotNew(ns)
                // "-end": the grid scrolled to its end, where the folded Sorted Earlier heading is.
                if ns.hasSuffix("-end") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        func scrollViews(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrollViews) }
                        guard let content = window.contentView, let sv = scrollViews(content).max(by: {
                            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }), let doc = sv.documentView else { return }
                        let y = doc.isFlipped ? max(0, doc.frame.height - sv.contentView.bounds.height) : 0
                        sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView)
                    }
                }
            }
            if env["FUJI_CULL_SNAPSHOT_LOUPE"] == "burst" { CullModel.current?.snapshotLoupeBurst() }
            // "loading" (demo only): the loupe with its spinner held on, over the photo's grid thumbnail.
            if env["FUJI_CULL_SNAPSHOT_LOUPE"] == "loading" { CullModel.current?.loupe = true }
            if let b = env["FUJI_CULL_SNAPSHOT_BULK"] { CullModel.current?.snapshotBulk(b) }
            var report = "window: \(Int(window.frame.width))x\(Int(window.frame.height)) title: \(window.title) subtitle: \(window.subtitle)"
                + " screen: \(NSScreen.main.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "none")\n"
            let original = window.toolbar?.displayMode
            if let tb = window.toolbar {
                report += "toolbar display mode at launch: \(name(tb.displayMode)), customisable: \(tb.allowsUserCustomization)\n"
                for item in tb.items {
                    var badge = "n/a before macOS 26"
                    if #available(macOS 26, *) { badge = item.badge.map { "\($0)" } ?? "none" }
                    report += "item \(item.itemIdentifier.rawValue) label=\"\(item.label)\" palette=\"\(item.paletteLabel)\" badge=\(badge)\n"
                }
            }
            let originalStyle = UserDefaults.standard.string(forKey: "filterStyle")
            let shots: [(NSToolbar.DisplayMode, CountStyle)] = env["FUJI_CULL_SNAPSHOT_ALL_STYLES"] == "1"
                ? [(.iconOnly, .bar), (.iconOnly, .footer), (.iconOnly, .segments), (.iconOnly, .sidebar), (.iconAndLabel, .bar)]
                : [(.iconOnly, .bar)]
            @MainActor func shoot(_ i: Int) {
                guard i < shots.count, let tb = window.toolbar else { finish(); return }
                tb.displayMode = shots[i].0
                UserDefaults.standard.set(shots[i].1.rawValue, forKey: "filterStyle")
                DispatchQueue.main.asyncAfter(deadline: .now() + (env["FUJI_CULL_SNAPSHOT_EDIT"] ?? env["FUJI_CULL_SNAPSHOT_ADJUST"] == nil ? 1 : 4)) {
                    let file = "\(base)-counts-in-\(shots[i].1.rawValue)-\(name(shots[i].0)).png"
                    report += write(window, to: file) ? "wrote \(file) (\(lastMethod))\n" : "could not draw \(file)\n"
                    shoot(i + 1)
                }
            }
            @MainActor func finish() {
                if let original { window.toolbar?.displayMode = original }
                UserDefaults.standard.set(originalStyle, forKey: "filterStyle")
                if window.toolbar == nil { report += write(window, to: base + ".png") ? "wrote \(base).png\n" : "" }
                // FUJI_CULL_SNAPSHOT_SETTINGS=1: the Settings window, drawn by itself.
                if env["FUJI_CULL_SNAPSHOT_SETTINGS"] == "1" {
                    // As if Fuji Keep ▸ Settings… were chosen (SwiftUI refuses the old showSettingsWindow: action).
                    if let menu = NSApp.mainMenu?.items.first?.submenu,
                       let i = menu.items.firstIndex(where: { $0.title.hasPrefix("Settings") }) {
                        menu.performActionForItem(at: i)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        let file = "\(base)-settings.png"
                        if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== window }) {
                            report += write(w, to: file) ? "wrote \(file) (\(lastMethod))\n" : "could not draw \(file)\n"
                        } else {
                            report += "no settings window\n"
                        }
                        done()
                    }
                    return
                }
                // FUJI_CULL_SNAPSHOT_WELCOME=1: the welcome sheet over the window.
                // FUJI_CULL_SNAPSHOT_KEYS=1: the keyboard shortcuts sheet, the same way.
                let keys = env["FUJI_CULL_SNAPSHOT_KEYS"] == "1"
                if env["FUJI_CULL_SNAPSHOT_WELCOME"] == "1" || keys {
                    if keys { CullModel.current?.showKeys = true } else { CullModel.current?.showWelcome = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        // The sheet on its own: on a small screen (a CI runner's) the window shrinks under a tall sheet.
                        let file = "\(base)-\(keys ? "keys" : "welcome").png"
                        if let sheet = window.attachedSheet {
                            report += write(sheet, to: file) ? "wrote \(file) (\(lastMethod))\n" : "could not draw \(file)\n"
                        } else {
                            report += "no welcome sheet\n"
                        }
                        done()
                    }
                    return
                }
                // The Add Property list is a window of its own: drawn beside the main one, with where it sits.
                if env["FUJI_CULL_SNAPSHOT_EDIT"] == "add" {
                    if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== window && $0.parent === window }) {
                        let file = "\(base)-popover.png"
                        report += write(w, to: file) ? "wrote \(file) (\(lastMethod))\n" : "could not draw \(file)\n"
                        report += "popover at \(Int(w.frame.minX - window.frame.minX)),\(Int(window.frame.maxY - w.frame.maxY)) \(Int(w.frame.width))x\(Int(w.frame.height))\n"
                    } else {
                        report += "no popover\n"
                    }
                }
                guard ["1", "denied", "moving", "checking"].contains(env["FUJI_CULL_SNAPSHOT_TRASH"] ?? "") else { done(); return }
                NotificationCenter.default.post(name: trashDialog, object: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    // The alert is its own window over this one: ask the window server for this window and the app's
                    // windows above it, over the window's own area.
                    let file = "\(base)-trash-dialog.png"
                    report += writeWithSheets(window, to: file) ? "wrote \(file) (\(lastMethod))\n" : "could not draw \(file)\n"
                    let others = NSApp.windows.filter { $0 !== window && $0.isVisible }
                    report += "other windows: " + others.map { "\(type(of: $0)) \(Int($0.frame.width))x\(Int($0.frame.height))" }
                        .joined(separator: ", ") + "\n"
                    done()
                }
            }
            @MainActor func done() {
                try? report.write(toFile: base + ".txt", atomically: true, encoding: .utf8)
                guard env["FUJI_CULL_SNAPSHOT_QUIT"] == "1" else { return }
                // A modal alert holds back terminate(_:); with the dialog still open, leave without it (nothing
                // was moved, and marks are already saved).
                if ["1", "denied", "moving", "checking"].contains(env["FUJI_CULL_SNAPSHOT_TRASH"] ?? "")
                    || env["FUJI_CULL_SNAPSHOT_WELCOME"] == "1" || env["FUJI_CULL_SNAPSHOT_KEYS"] == "1" { UserDefaults.standard.synchronize(); exit(0) }
                NSApp.terminate(nil)
            }
            // FUJI_CULL_BENCH_MARKS=0.4 marks that share of the photos first (FUJI_CULL_HOME or the demo only).
            if let f = Double(env["FUJI_CULL_BENCH_MARKS"] ?? ""), let model = CullModel.current {
                model.demoMarkRandom(f)
                report += "marked \(model.count(.removing)) to remove, \(model.count(.picks)) picks; grid chips \(ChipStyle.grid(scrolling: false).rawValue)\n"
            }
            if let n = Int(env["FUJI_CULL_SELECT_BENCH"] ?? ""), let model = CullModel.current {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    SelectBench.run(model: model, count: n) { r in report += r; done() }
                }
                return
            }
            for (key, isMarquee) in [("FUJI_CULL_ARROW_BENCH", false), ("FUJI_CULL_MARQUEE_BENCH", true)] {
                if let n = Int(env[key] ?? ""), let model = CullModel.current {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        HoldBench.run(model: model, count: n, marquee: isMarquee) { r in report += r; done() }
                    }
                    return
                }
            }
            if let n = Int(env["FUJI_CULL_MARK_BENCH"] ?? ""), let model = CullModel.current {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    MarkBench.run(model: model, count: n) { r in report += r; done() }
                }
                return
            }
            // FUJI_CULL_ROUNDTRIP=1 (demo, with FUJI_CULL_SNAPSHOT): into full screen and back, sampling the grid's size
            // every 30 ms, to show it is the same before, during and after (the panel must not resize it).
            if env["FUJI_CULL_ROUNDTRIP"] == "1", let model = CullModel.current {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    RoundTrip.run(window: window, model: model) { r in report += r; done() }
                }
                return
            }
            if env["FUJI_CULL_REFIT_CHECK"] == "1", let model = CullModel.current {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    RefitCheck.run(window: window, model: model) { r in report += r; done() }
                }
                return
            }
            if env["FUJI_CULL_RESIZE_BENCH"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    ResizeBench.run(window: window) { r in report += r; done() }
                }
                return
            }
            if env["FUJI_CULL_SCORE_CHECK"] == "1", let model = CullModel.current {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    ScoreCheck.run(window: window, model: model) { r in report += r; done() }
                }
                return
            }
            if let secs = Double(env["FUJI_CULL_SCROLL_BENCH"] ?? "") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    ScrollBench.run(window: window, seconds: secs, speed: Double(env["FUJI_CULL_SCROLL_SPEED"] ?? "") ?? 12000) { r in
                        report += r
                        done()
                    }
                }
                return
            }
            // FUJI_CULL_SNAPSHOT_SCRUB=0.4 (demo only): the grid scrolled that share of the way down, with the scroll label showing.
            if let f = Double(env["FUJI_CULL_SNAPSHOT_SCRUB"] ?? "") {
                // By the grid's own scroll view (a jump made behind SwiftUI's back isn't seen by what reads its position).
                NotificationCenter.default.post(name: scrub, object: f)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NotificationCenter.default.post(name: scrub, object: f) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    // What the label saw, to tell a label that didn't update from one that did.
                    if let s = ScrubState.current {
                        try? "scroll label: \(s.label ?? "none") offset=\(Int(s.lastOffset)) content=\(Int(s.lastContent)) thumbY=\(Int(s.thumbY))\n"
                            .write(toFile: base + "-scrub.txt", atomically: true, encoding: .utf8)
                    }
                    shoot(0)
                }
                return
            }
            shoot(0)
        }
    }

    static let scrub = Notification.Name("FujiCullSnapshotScrub")
    static let trashDialog = Notification.Name("FujiCullSnapshotTrashDialog")
    static let details = Notification.Name("FujiCullSnapshotDetails")
    static let editor = Notification.Name("FujiCullSnapshotEditor")
    /// A snapshot run: nobody is there to answer a question.
    static let running = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] != nil
    static let stacks = Notification.Name("FujiCullSnapshotStacks")
    /// FUJI_CULL_SNAPSHOT_SYNC=794/1205 or 1205/1205 or 790/1205/4 or local (snapshot runs only): draw the title as if that many of that many files were
    /// up and the rest still uploading, to show the upload progress without a real Nextcloud folder.
    nonisolated static var syncOverride: SyncSummary? {
        let env = ProcessInfo.processInfo.environment
        guard env["FUJI_CULL_SNAPSHOT"] != nil, let v = env["FUJI_CULL_SNAPSHOT_SYNC"] else { return nil }
        // "up/total" as above; "up/total/errors" makes that many of the rest fail; "local" is a folder outside Nextcloud.
        if v == "local" { return SyncSummary([CloudState.local, .local]) }
        let parts = v.split(separator: "/").compactMap { Int($0) }
        guard parts.count >= 2, parts[0] <= parts[1] else { return nil }
        let errors = parts.count > 2 ? min(parts[2], parts[1] - parts[0]) : 0
        return SyncSummary(Array(repeating: CloudState.uploaded, count: parts[0])
                           + Array(repeating: CloudState.error("snapshot"), count: errors)
                           + Array(repeating: CloudState.uploading, count: parts[1] - parts[0] - errors))
    }
    private static var lastMethod = ""

    private static func name(_ m: NSToolbar.DisplayMode) -> String {
        switch m {
        case .iconAndLabel: return "icon-and-text"
        case .iconOnly: return "icon-only"
        case .labelOnly: return "text-only"
        default: return "default"
        }
    }

    /// Asks the window server for the window as it is on screen, vibrancy and Liquid Glass included. An app may
    /// capture its own windows without Screen Recording permission. CGWindowListCreateImage is hidden from Swift in
    /// recent SDKs, so it is looked up at run time; when it's gone, the window draws itself instead (`cacheDisplay`),
    /// which can miss what the window server composites, such as the label of a selected segment.
    /// The window and the app's windows above it (an alert), over the window's area. Other apps' windows are left
    /// out by the window server, since the app has no Screen Recording permission.
    /// When the window server can't be asked (locked screen, FUJI_CULL_SNAPSHOT_SELFDRAW=1, or no picture back), the
    /// window and its sheet draw themselves and the sheet is laid over the window where it sits.
    private static func writeWithSheets(_ window: NSWindow, to path: String) -> Bool {
        // Each window on its own from the window server (Liquid Glass included, and whole even where it runs past a
        // small screen), else drawn by itself; the sheet is then laid over the window where it hangs.
        let fromServer = !screenLocked
        lastMethod = fromServer ? "window server" : "self-drawn"
        guard let frame = window.contentView?.superview ?? window.contentView,
              let base = (fromServer ? serverImage(window) : nil) ?? draw(frame) else { return false }
        let size = frame.bounds.size
        guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: out) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: 2, y: 2)        // the context counts pixels: draw in points, at 2x
        out.size = size
        base.draw(in: NSRect(origin: .zero, size: size))
        if let sheet = window.attachedSheet, let view = sheet.contentView?.superview ?? sheet.contentView,
           let img = (fromServer ? serverImage(sheet) : nil) ?? draw(view) {
            // A sheet hangs from the window's top, centred: place it as it is on screen, relative to the window.
            let r = NSRect(x: sheet.frame.minX - window.frame.minX, y: sheet.frame.minY - window.frame.minY,
                           width: sheet.frame.width, height: sheet.frame.height)
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -6)
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16).addClip()
            img.draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = out.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }

    /// A view drawn by itself at 2x, as an image.
    private static func draw(_ view: NSView) -> NSImage? {
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                         pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// One window as the window server shows it, without its shadow, at full resolution.
    private static func serverImage(_ window: NSWindow) -> NSImage? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let capture = unsafeBitCast(sym, to: Capture.self)
        // option 8 = this window only; image options 1 | 8 = without its shadow, at full resolution
        guard let image = capture(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() else { return nil }
        return NSImage(cgImage: image, size: window.frame.size)
    }

    /// Whether this run draws its snapshot in-process: then views avoid what cacheDisplay can't draw (Liquid Glass).
    nonisolated static let drawsItself: Bool = ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT"] != nil && screenLocked

    /// Whether the login window is over the screen (the Mac is locked): then only self-drawing gives a picture.
    nonisolated private static var screenLocked: Bool {
        guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (d["CGSSessionScreenIsLocked"] as? Bool) == true || ProcessInfo.processInfo.environment["FUJI_CULL_SNAPSHOT_SELFDRAW"] == "1"
    }

    private static func write(_ window: NSWindow, to path: String) -> Bool {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        // With the screen locked the window server hands back a blank image: draw the window ourselves then.
        if !screenLocked, let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {   // RTLD_DEFAULT
            let capture = unsafeBitCast(sym, to: Capture.self)
            // option 8 = this window only; image options 1 | 8 = without its shadow, at full resolution
            if let image = capture(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue(),
               let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
               (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                lastMethod = "window server"
                return true
            }
        }
        lastMethod = "self-drawn"
        guard let view = window.contentView?.superview ?? window.contentView else { return false }
        // At 2x, as a Retina screen shows it, even when the window's screen can't be asked (locked).
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                         pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}
