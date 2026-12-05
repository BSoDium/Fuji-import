// Fuji Cull: look through the photo folder, mark, and move what you don't keep to the Trash.
// The logic and its safety rules are in Core.swift; this file is the window, the keys and the previews.
import AppKit
import ImageIO
import SwiftUI

// MARK: - Previews (JPEG only)

final class Previews: @unchecked Sendable {
    static let shared = Previews()
    private let cache = NSCache<NSString, CGImage>()
    init() { cache.countLimit = 600 }

    /// A downsampled image of the JPEG. Reading it downloads it if Nextcloud keeps it online only; the RAW is never
    /// touched (Photo.previewURL is the JPEG or nothing).
    func image(_ url: URL, maxPixels: Int) async -> CGImage? {
        let key = "\(url.path)#\(maxPixels)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let img: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,   // camera orientation
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }.value
        if let img { cache.setObject(img, forKey: key) }
        return img
    }
}

struct PreviewImage: View {
    let url: URL?
    let maxPixels: Int
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if url == nil {
                VStack(spacing: 6) {
                    Image(systemName: "camera.aperture").font(.system(size: 26, weight: .light))
                    Text("RAW only").font(.caption)
                    Text("no preview, so it isn't downloaded").font(.caption2).foregroundStyle(.tertiary)
                }.foregroundStyle(.secondary)
            } else if failed {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(url?.path ?? "")#\(maxPixels)") {
            image = nil; failed = false
            guard let url else { return }
            image = await Previews.shared.image(url, maxPixels: maxPixels)
            failed = image == nil
        }
    }
}

// MARK: - Model

enum Filter: String, CaseIterable, Identifiable {
    case all = "All", unmarked = "Unmarked", picks = "Picks", removing = "To remove"
    var id: String { rawValue }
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

@MainActor
final class CullModel: ObservableObject {
    @Published private(set) var folder: URL?
    @Published private(set) var photos: [Photo] = []
    @Published private(set) var marks: [String: Mark] = [:]
    @Published var selection: String?
    @Published var loupe = false
    @Published var filter: Filter = .all { didSet { keepSelectionVisible() } }
    @Published var status = ""
    @Published var pendingPlan: Plan?
    @Published private(set) var canUndo = false
    var columns = 4

    private var session: Session?
    private let store = MarkStore.standard
    private let trasher = SystemTrash()
    private static let lastFolderKey = "lastFolder"

    init() {
        // `Fuji Cull.app/Contents/MacOS/Fuji Cull FOLDER` opens FOLDER without remembering it (for trying it out).
        if CommandLine.arguments.count > 1, !CommandLine.arguments[1].hasPrefix("-") {
            open(URL(fileURLWithPath: CommandLine.arguments[1]), remember: false)
            return
        }
        let last = UserDefaults.standard.string(forKey: Self.lastFolderKey).map { URL(fileURLWithPath: $0) }
        if let f = [last, ImporterState.destination()].compactMap({ $0 })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            open(f)
        }
    }

    var visible: [Photo] {
        switch filter {
        case .all: return photos
        case .unmarked: return photos.filter { marks[$0.id] == nil }
        case .picks: return photos.filter { marks[$0.id] == .pick }
        case .removing: return photos.filter { marks[$0.id]?.removes == true }
        }
    }

    var selected: Photo? { selection.flatMap { id in photos.first { $0.id == id } } }

    func isUploading(_ p: Photo) -> Bool { session?.isUploading(p) ?? false }

    func count(_ f: Filter) -> Int {
        switch f {
        case .all: return photos.count
        case .unmarked: return photos.filter { marks[$0.id] == nil }.count
        case .picks: return marks.values.filter { $0 == .pick }.count
        case .removing: return marks.values.filter(\.removes).count
        }
    }

    // MARK: Folder

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = folder ?? ImporterState.destination()
        panel.prompt = "Cull"
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func open(_ url: URL, remember: Bool = true) {
        folder = url
        session = Session(folder: url, marks: store.load(for: url))
        if remember { UserDefaults.standard.set(url.path, forKey: Self.lastFolderKey) }
        reload()
        selection = visible.first?.id
    }

    /// Re-lists the folder (new imports, files changed in Finder) and the importer's waiting uploads.
    func reload() {
        guard let s = session else { return }
        do {
            try s.reload()
            if case .unknown(let why) = s.uploading { status = "Nothing can be moved to the Trash: \(why)." }
        } catch {
            status = "Can't read \(s.folder.lastPathComponent): \(error.localizedDescription)"
        }
        sync()
        keepSelectionVisible()
    }

    private func sync() {
        guard let s = session else { return }
        photos = s.photos
        marks = s.marks
        canUndo = s.canUndo
        if let f = folder { try? store.save(s.marks, for: f) }
    }

    // MARK: Navigation

    private func keepSelectionVisible() {
        let v = visible
        if let sel = selection, v.contains(where: { $0.id == sel }) { return }
        selection = v.first?.id
    }

    func move(_ delta: Int) {
        let v = visible
        guard !v.isEmpty else { return }
        let i = selection.flatMap { id in v.firstIndex { $0.id == id } } ?? 0
        selection = v[max(0, min(v.count - 1, i + delta))].id
    }

    // MARK: Marks

    func mark(_ m: Mark?) {
        guard let s = session, let p = selected else { return }
        let target = (m != nil && marks[p.id] == m) ? nil : m      // same key again clears it
        guard s.setMark(target, for: p.id) else {
            status = "\(p.stem) has no \(p.jpeg == nil ? "JPEG" : "RAW"): keeping one half needs both."
            NSSound.beep()
            return
        }
        status = target.map { "\(p.stem): \($0.label)" } ?? "\(p.stem): mark cleared"
        let wasVisible = visible
        sync()
        // Move on after marking, as you would through a card. In a filter the photo may just have left the list.
        if target != nil, let i = wasVisible.firstIndex(where: { $0.id == p.id }) {
            let v = visible
            if let next = wasVisible.dropFirst(i + 1).first(where: { n in v.contains { $0.id == n.id } }) {
                selection = next.id
            } else {
                keepSelectionVisible()
            }
        } else {
            keepSelectionVisible()
        }
    }

    func undo() {
        guard let s = session else { return }
        status = s.undo(trasher: trasher) ?? "Nothing to undo"
        sync()
        keepSelectionVisible()
    }

    // MARK: Trash

    func prepareTrash() {
        guard let s = session else { return }
        reload()        // the importer may have finished (or started) uploads since
        let plan = s.plan()
        if plan.items.isEmpty {
            status = plan.blocked.isEmpty ? "Nothing is marked for removal."
                : "\(plan.blocked.count) marked photo\(plan.blocked.count == 1 ? " is" : "s are") still uploading. Try again once Nextcloud has them."
            return
        }
        pendingPlan = plan
    }

    func confirmTrash() {
        guard let s = session else { return }
        pendingPlan = nil
        try? s.reload()      // re-check uploads at the moment of moving
        let plan = s.plan()
        let r = s.apply(plan, trasher: trasher)
        var msg = "Moved \(r.moved.count) file\(r.moved.count == 1 ? "" : "s") to the Trash (⌘Z puts them back)."
        if !r.failed.isEmpty {
            msg += " Not moved: " + r.failed.prefix(3).map { "\($0.url.lastPathComponent) (\($0.error))" }.joined(separator: ", ")
        }
        if !plan.blocked.isEmpty { msg += " \(plan.blocked.count) left for now: still uploading." }
        status = msg
        sync()
        keepSelectionVisible()
    }

    // MARK: Other apps

    func openInAffinity() {
        guard let p = selected, let url = p.raw ?? p.jpeg else { return }
        guard let app = Self.affinity(for: url) else {
            status = "Affinity wasn't found. Use Open With in Finder (⇧⌘R shows the file)."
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
        guard let p = selected else { return }
        NSWorkspace.shared.activateFileViewerSelecting(p.members)
    }
}

// MARK: - Views

struct Badge: View {
    let text: String
    var on = true
    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(on ? Color.white.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white.opacity(on ? 0 : 0.25)))
            .foregroundStyle(on ? Color.white.opacity(0.9) : Color.white.opacity(0.35))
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

struct MarkLabel: View {
    let mark: Mark
    var body: some View {
        let (icon, color): (String, Color) = {
            switch mark {
            case .pick: return ("star.fill", .yellow)
            case .reject: return ("trash.fill", .red)
            case .jpegOnly: return ("photo.fill", .orange)
            case .rawOnly: return ("camera.aperture", .orange)
            }
        }()
        Label(mark.label, systemImage: icon)
            .font(.system(size: 10.5, weight: .semibold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(color.opacity(mark == .pick ? 0.9 : 0.85), in: Capsule())
            .foregroundStyle(mark == .pick ? Color.black : Color.white)
    }
}

struct Tile: View {
    let photo: Photo
    let mark: Mark?
    let selected: Bool
    let uploading: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black.opacity(0.25)
                PreviewImage(url: photo.previewURL, maxPixels: 480)
                    .padding(6)
                    .opacity(mark == .reject ? 0.35 : 1)
            }
            .frame(height: 150)
            .overlay(alignment: .topLeading) {
                if let mark { MarkLabel(mark: mark).padding(6) }
            }
            .overlay(alignment: .topTrailing) {
                if uploading {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(5).background(.black.opacity(0.6), in: Circle())
                        .foregroundStyle(.white)
                        .help("Still uploading to Nextcloud: it can't be moved to the Trash yet")
                        .padding(6)
                }
            }
            HStack(spacing: 6) {
                Text(photo.stem).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if !photo.others.isEmpty {
                    Image(systemName: "paperclip").font(.system(size: 10))
                        .help("Also here (never moved): " + photo.others.map(\.lastPathComponent).joined(separator: ", "))
                }
                HalvesBadges(photo: photo, mark: mark)
            }
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .background(Color(white: 0.13))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.06), lineWidth: selected ? 2.5 : 1))
    }
}

struct GridPane: View {
    @EnvironmentObject var model: CullModel
    private let tile: CGFloat = 210, gap: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let cols = max(1, Int((geo.size.width - 2 * gap + gap) / (tile + gap)))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 150), spacing: gap), count: cols),
                              spacing: gap) {
                        ForEach(model.visible) { p in
                            Tile(photo: p, mark: model.marks[p.id], selected: model.selection == p.id,
                                 uploading: model.isUploading(p))
                                .id(p.id)
                                .onTapGesture(count: 2) { model.selection = p.id; model.loupe = true }
                                .onTapGesture { model.selection = p.id }
                        }
                    }
                    .padding(gap)
                }
                .onChange(of: model.selection) { _, id in
                    if let id { withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(id) } }
                }
                .onAppear { model.columns = cols; if let id = model.selection { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: cols) { _, c in model.columns = c }
            }
        }
    }
}

struct LoupePane: View {
    @EnvironmentObject var model: CullModel

    var body: some View {
        if let p = model.selected {
            VStack(spacing: 0) {
                ZStack {
                    Color.black
                    PreviewImage(url: p.previewURL, maxPixels: 3000).padding(12)
                }
                .overlay(alignment: .topLeading) {
                    if let m = model.marks[p.id] { MarkLabel(mark: m).scaleEffect(1.2, anchor: .topLeading).padding(14) }
                }
                HStack(spacing: 10) {
                    Text(p.stem).font(.system(size: 12, design: .monospaced))
                    HalvesBadges(photo: p, mark: model.marks[p.id])
                    if model.isUploading(p) { Label("Uploading", systemImage: "icloud.and.arrow.up").font(.caption) }
                    if !p.others.isEmpty {
                        Text("Also here: " + p.others.map(\.lastPathComponent).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Text(p.date.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(.white.opacity(0.85))
                .background(Color(white: 0.1))
            }
            .onTapGesture(count: 2) { model.loupe = false }
        } else {
            Color.black
        }
    }
}

struct KeyHelp: View {
    var body: some View {
        HStack(spacing: 14) {
            ForEach([("P", "pick"), ("X", "delete both"), ("J", "keep JPEG"), ("R", "keep RAW"), ("U", "clear"),
                     ("Space", "loupe"), ("A", "Affinity"), ("⌘⌫", "to Trash"), ("⌘Z", "undo")], id: \.0) { k, v in
                HStack(spacing: 4) {
                    Text(k).font(.system(size: 10, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                    Text(v).font(.system(size: 10.5))
                }
            }
        }
        .foregroundStyle(.white.opacity(0.6))
    }
}

struct ContentView: View {
    @EnvironmentObject var model: CullModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if model.folder == nil {
                VStack(spacing: 12) {
                    Text("Choose the folder your photos are imported to.").foregroundStyle(.secondary)
                    Button("Choose Folder…") { model.chooseFolder() }.keyboardShortcut(.defaultAction)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.loupe {
                LoupePane()
            } else {
                GridPane()
            }
            HStack(spacing: 12) {
                Text(model.status).lineLimit(1).truncationMode(.tail).font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.8))
                Spacer(minLength: 12)
                KeyHelp()
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(white: 0.08))
        }
        .background(Color(white: 0.1))
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.chooseFolder() } label: {
                    Label(model.folder?.lastPathComponent ?? "Choose Folder", systemImage: "folder")
                        .labelStyle(.titleAndIcon)
                }
            }
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $model.filter) {
                    ForEach(Filter.allCases) { f in Text("\(f.rawValue) \(model.count(f))").tag(f) }
                }
                .pickerStyle(.segmented)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.prepareTrash() } label: {
                    Label("Move to Trash (\(model.count(.removing)))", systemImage: "trash")
                }
                .disabled(model.count(.removing) == 0)
                .help("Moves the files marked for removal to the Trash (⌘⌫)")
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { press in handle(press) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .alert("Move \(model.pendingPlan?.fileCount ?? 0) files to the Trash?",
               isPresented: Binding(get: { model.pendingPlan != nil }, set: { if !$0 { model.pendingPlan = nil } })) {
            Button("Move to Trash", role: .destructive) { model.confirmTrash() }
            Button("Cancel", role: .cancel) { model.pendingPlan = nil }
        } message: {
            Text(trashSummary(model.pendingPlan))
        }
    }

    private func trashSummary(_ plan: Plan?) -> String {
        guard let plan else { return "" }
        let c = { (m: Mark) in plan.items.filter { $0.mark == m }.count }
        var parts: [String] = []
        if c(.reject) > 0 { parts.append("\(c(.reject)) photo\(c(.reject) == 1 ? "" : "s") deleted (JPEG and RAW)") }
        if c(.jpegOnly) > 0 { parts.append("\(c(.jpegOnly)) RAW file\(c(.jpegOnly) == 1 ? "" : "s") (keeping the JPEG)") }
        if c(.rawOnly) > 0 { parts.append("\(c(.rawOnly)) JPEG\(c(.rawOnly) == 1 ? "" : "s") (keeping the RAW)") }
        var s = parts.joined(separator: ", ") + ".\n\nUndo (⌘Z) or the Finder's Put Back restores them. Nextcloud also "
            + "keeps deleted files in its own trash."
        if !plan.blocked.isEmpty {
            s += "\n\n\(plan.blocked.count) marked photo\(plan.blocked.count == 1 ? " is" : "s are") still uploading and will be left for now."
        }
        return s
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.command) {
            if press.key == .delete || press.key == .deleteForward { model.prepareTrash(); return .handled }
            return .ignored
        }
        switch press.key {
        case .leftArrow: model.move(-1)
        case .rightArrow: model.move(1)
        case .upArrow: model.move(model.loupe ? -1 : -model.columns)
        case .downArrow: model.move(model.loupe ? 1 : model.columns)
        case .space, .return: model.loupe.toggle()
        case .escape: model.loupe = false
        default:
            switch press.characters.lowercased() {
            case "p": model.mark(.pick)
            case "x": model.mark(.reject)
            case "j": model.mark(.jpegOnly)
            case "r": model.mark(.rawOnly)
            case "u", "0": model.mark(nil)
            case "a", "e": model.openInAffinity()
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
        Window("Fuji Cull", id: "main") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { model.chooseFolder() }.keyboardShortcut("o")
                Button("Reload") { model.reload() }.keyboardShortcut("r")
            }
            CommandMenu("Photo") {
                Button("Pick") { model.mark(.pick) }
                Button("Delete JPEG and RAW") { model.mark(.reject) }
                Button("Keep JPEG Only") { model.mark(.jpegOnly) }
                Button("Keep RAW Only") { model.mark(.rawOnly) }
                Button("Clear Mark") { model.mark(nil) }
                Divider()
                Button("Open in Affinity") { model.openInAffinity() }
                Button("Show in Finder") { model.showInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift])
                Divider()
                Button("Move Marked to Trash…") { model.prepareTrash() }.keyboardShortcut(.delete, modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // A folder passed on the command line is read by CullModel. Without this, AppKit treats it as a file to open
    // and SwiftUI then skips opening the main window at launch.
    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
