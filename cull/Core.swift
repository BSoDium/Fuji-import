// Fuji Keep core: pairing, marks, the Trash plan, undo. Foundation only (no AppKit), so it is tested on its own.
//
// Safety rules this file enforces (see cull/README.md):
//   - A photo is the camera JPEG (or HEIF) and the RAW with the same name. Any other file with that name (an
//     .afphoto, an edited TIFF, an .xmp) is shown as "also here" and is never moved.
//   - Only the JPEG is ever read, for previews. RAW files are listed, never opened, so Nextcloud doesn't download
//     them.
//   - Files still waiting for their upload (in the importer's pending.json) are never moved: removing one would make
//     the importer say "please check before formatting". If pending.json can't be read, nothing is moved.
//   - Moving goes through a Trasher (the macOS Trash in the app) and can be undone. Restoring never overwrites.
import Foundation

enum FileKinds {
    /// The half that previews are made from.
    static let preview: Set<String> = ["jpg", "jpeg", "hif", "heif", "heic"]
    /// Keep in step with DEFAULT_EXTENSIONS in fuji_import.py (its RAW formats).
    static let raw: Set<String> = ["raf", "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "orf", "ori",
                                   "rw2", "pef", "srw", "x3f", "3fr", "fff", "iiq", "rwl", "erf", "mrw", "kdc", "dcr",
                                   "gpr"]
}

struct Photo: Identifiable, Equatable {
    let id: String          // the name without extension, lowercased
    let stem: String        // as on disk
    var jpeg: URL?
    var raw: URL?
    var others: [URL] = []  // same name, other types: shown, never moved
    var date: Date
    var stamps: [String: String] = [:]   // file name -> "size:modification second", read when listing

    /// The pair's files as they are on disk: names, sizes and modification times. A saved mark only applies while
    /// this is unchanged, so a different photo that later takes the same name (the camera's counter rolling over
    /// after the first was deleted elsewhere) never inherits it.
    var signature: String {
        members.map { "\($0.lastPathComponent):\(stamps[$0.lastPathComponent] ?? "?")" }.joined(separator: "|")
    }

    var hasPair: Bool { jpeg != nil && raw != nil }
    /// The JPEG. A RAW-only photo has none here: tiles then try the RAW's embedded preview, but only if it is
    /// already on this Mac (PreviewImage rawOnly), never a downloaded RAW.
    var previewURL: URL? { jpeg }
    var members: [URL] { [jpeg, raw].compactMap { $0 } }
}

enum Mark: String, Codable, CaseIterable {
    case pick, reject, jpegOnly, rawOnly

    var label: String {
        switch self {
        case .pick: return "Keep Both"
        case .reject: return "Delete both"
        case .jpegOnly: return "Keep JPEG only"
        case .rawOnly: return "Keep RAW only"
        }
    }
    var removes: Bool { self != .pick }
    /// Any kind of keeping: both files, only the JPEG, or only the RAW. Delete both is the one mark that keeps nothing.
    var keeps: Bool { self != .reject }

    /// The label for this photo: "Delete both" and "Keep Both" only where there are two files.
    func label(for p: Photo) -> String {
        guard !p.hasPair else { return label }
        switch self {
        case .reject: return p.jpeg == nil ? "Delete RAW" : "Delete JPEG"
        case .pick: return "Keep"       // "Keep Both" only where there are two files
        default: return label
        }
    }
}

/// What the loupe develops. A photo with a JPEG shows the JPEG, and its RAW only when asked for (Tab). A RAW-only
/// photo has nothing else to show, so its RAW is developed at once (Nextcloud downloads it if needed).
func loupeWantsRAW(showRAW: Bool, hasJPEG: Bool, hasRAW: Bool) -> Bool {
    hasRAW && (showRAW || !hasJPEG)
}

/// Lists a folder without reading any file's contents (names, sizes and dates only).
func scanFolder(_ folder: URL, fileManager fm: FileManager = .default) throws -> [Photo] {
    let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
    let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                          options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
    var byID: [String: Photo] = [:]
    for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        let name = url.lastPathComponent
        if name.hasPrefix(".") { continue }      // ._ AppleDouble files, .DS_Store
        let v = try? url.resourceValues(forKeys: Set(keys))
        guard v?.isRegularFile == true else { continue }
        let ext = url.pathExtension.lowercased()
        let stem = url.deletingPathExtension().lastPathComponent
        let id = stem.lowercased()
        let date = v?.contentModificationDate ?? .distantPast
        var p = byID[id] ?? Photo(id: id, stem: stem, jpeg: nil, raw: nil, date: date)
        if FileKinds.preview.contains(ext) && p.jpeg == nil {
            p.jpeg = url
        } else if FileKinds.raw.contains(ext) && p.raw == nil {
            p.raw = url
        } else {
            p.others.append(url)
        }
        p.date = min(p.date, date)
        // Whole seconds, rounded down, as a server that keeps only seconds would give the time back.
        p.stamps[name] = "\(v?.fileSize ?? -1):\(Int(date.timeIntervalSince1970.rounded(.down)))"
        byID[id] = p
    }
    // Only photos: names with neither a JPEG nor a RAW (videos, documents) are left out entirely.
    return byID.values.filter { $0.jpeg != nil || $0.raw != nil }
        .sorted { ($0.date, $0.stem) < ($1.date, $1.stem) }
}

// MARK: - The importer's state

enum Uploading {
    case files(Set<String>)  // lowercased file names waiting for their upload
    case unknown(String)     // pending.json unreadable: treat every file as waiting

    func blocks(_ url: URL) -> Bool {
        switch self {
        case .files(let names): return names.contains(url.lastPathComponent.lowercased())
        case .unknown: return true
        }
    }
}

enum ImporterState {
    static var home: URL {
        if let h = ProcessInfo.processInfo.environment["FUJI_IMPORT_HOME"] { return URL(fileURLWithPath: h) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FujiImport")
    }

    /// Files the importer put in the destination and hasn't seen uploaded yet. Matched by name, not path, so a
    /// symlink or renamed folder can only make more files count as waiting, never fewer.
    static func uploading(home: URL = home) -> Uploading {
        let url = home.appendingPathComponent("pending.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return .files([]) }
        do {
            let data = try Data(contentsOf: url)
            guard let batches = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return .unknown("pending.json has an unexpected format")
            }
            var names = Set<String>()
            for b in batches {
                guard let files = b["files"] as? [String] else { return .unknown("pending.json has an unexpected format") }
                for f in files { names.insert((f as NSString).lastPathComponent.lowercased()) }
            }
            return .files(names)
        } catch {
            return .unknown("pending.json can't be read: \(error.localizedDescription)")
        }
    }

    /// The importer's destination folder, if it is installed.
    static func destination(home: URL = home) -> URL? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent("config.json")),
              let cfg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dest = cfg["destination"] as? String else { return nil }
        return URL(fileURLWithPath: (dest as NSString).expandingTildeInPath)
    }
}

// MARK: - Moving to the Trash

protocol Trasher {
    /// Moves the file away; returns where it went, if it can be put back.
    func trash(_ url: URL) throws -> URL?
    /// Puts it back. Must fail rather than overwrite a file at `original`.
    func restore(_ trashed: URL, to original: URL) throws
}

struct PlanItem: Equatable {
    let photoID: String
    let mark: Mark
    let files: [URL]
}

struct Plan: Equatable {
    var items: [PlanItem] = []
    var blocked: [(photoID: String, reason: String)] = []
    var fileCount: Int { items.reduce(0) { $0 + $1.files.count } }

    static func == (a: Plan, b: Plan) -> Bool {
        a.items == b.items && a.blocked.map { "\($0.photoID)|\($0.reason)" } == b.blocked.map { "\($0.photoID)|\($0.reason)" }
    }
}

extension Plan {
    /// The files the Trash dialog is about, one photo per line ("DSCF1234.JPG, DSCF1234.RAF"), the first `limit`
    /// in name order, so the person sees what goes and not only how many.
    func fileList(limit: Int = 12) -> String {
        let lines = items.map { $0.files.map(\.lastPathComponent).sorted().joined(separator: ", ") }.sorted()
        var out = lines.prefix(limit).joined(separator: "\n")
        if lines.count > limit { out += "\nand \(lines.count - limit) more" }
        return out
    }

    /// What may be moved once the person has confirmed `confirmed`: the folder is listed again just before moving
    /// (uploads may have started), and anything that changed since the dialog is left alone. A photo whose files
    /// differ from what was confirmed (a RAW that has just arrived for a "Delete both", say) stays marked, so no
    /// file the person didn't see in the dialog is ever moved.
    func limited(to confirmed: Plan) -> Plan {
        let agreed = Dictionary(confirmed.items.map { ($0.photoID, $0) }, uniquingKeysWith: { a, _ in a })
        var out = Plan(items: [], blocked: blocked)
        for item in items {
            guard let c = agreed[item.photoID] else { continue }       // newly marked: not in the dialog
            if c.mark == item.mark && Set(c.files) == Set(item.files) {
                out.items.append(item)
            } else {
                out.blocked.append((item.photoID, "changed since you confirmed"))
            }
        }
        return out
    }

    /// The confirmed photos that are neither moved nor held back by `self` (the plan made at the moment of moving):
    /// their mark was cleared, or their files left the folder, between the dialog and the move.
    func dropped(from confirmed: Plan) -> [String] {
        let here = Set(items.map(\.photoID) + blocked.map(\.photoID))
        return confirmed.items.map(\.photoID).filter { !here.contains($0) }
    }
}

struct Trashed: Equatable {
    let original: URL
    let inTrash: URL?
}

struct ApplyResult {
    var moved: [Trashed] = []
    var failed: [(url: URL, error: String)] = []
    /// Set when macOS refused a move for lack of permission. Moving stops there: every later file would be
    /// refused the same way, and its photo keeps its mark for after the permission is fixed.
    var denied: TrashDenial?
    /// Set when the person stopped the move part-way (the Stop button).
    var stopped = false
    /// Files not tried because moving stopped (a refusal, or Stop). Their photos keep their marks.
    var notTried = 0
}

/// macOS refused to move a file for lack of permission (not a missing or busy file): for an app outside
/// the App Store this is the privacy approval for the cloud folder (Files & Folders), which belongs to one
/// build of an ad-hoc-signed app. `detail` keeps the error's domain and code, which the message hides.
struct TrashDenial: Equatable, Identifiable {
    var id: String { file + "|" + detail }
    let file: String
    let message: String
    let detail: String

    static func from(_ error: Error, file: URL) -> TrashDenial? {
        guard isPermission(error) else { return nil }
        return TrashDenial(file: file.lastPathComponent, message: error.localizedDescription, detail: describe(error))
    }

    static func isPermission(_ error: Error) -> Bool {
        var e: NSError? = error as NSError
        while let n = e {
            if n.domain == NSCocoaErrorDomain && (n.code == NSFileWriteNoPermissionError || n.code == NSFileReadNoPermissionError) { return true }
            if n.domain == NSPOSIXErrorDomain && (n.code == Int(EPERM) || n.code == Int(EACCES)) { return true }
            e = n.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// "NSCocoaErrorDomain 513 ← NSPOSIXErrorDomain 1": every level of the error, for the log and the dialog.
    static func describe(_ error: Error) -> String {
        var parts: [String] = []
        var e: NSError? = error as NSError
        while let n = e, parts.count < 5 {
            parts.append("\(n.domain) \(n.code)")
            e = n.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " ← ")
    }
}

// MARK: - The culling session

final class Session {
    private(set) var folder: URL
    private(set) var photos: [Photo] = [] { didSet { indexStale = true } }
    /// Where each photo is in `photos`: marking looks a photo up on every key press, a folder holds thousands.
    /// Rebuilt on first use after `photos` changes (moving a file edits `photos` in place once per file).
    private var index: [String: Int] {
        if indexStale {
            indexCache = Dictionary(photos.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            indexStale = false
        }
        return indexCache
    }
    private var indexCache: [String: Int] = [:]
    private var indexStale = true
    private(set) var marks: [String: Mark] = [:]
    private var signatures: [String: String] = [:]     // per mark: its photo's signature when it was marked
    private(set) var uploading: Uploading = .files([])
    /// Marks the last reload cleared because their photo's files changed (or were replaced) since they were set.
    private(set) var clearedAsChanged: [String] = []
    private var undoStack: [Step] = []
    /// The photo whose mark the last `undo` took back, if it was one mark (not a Trash move, not a batch).
    private(set) var lastUndoneMarkID: String?
    /// Every photo whose mark the last `undo` took back: one for a single mark, all of them for a batch.
    private(set) var lastUndoneMarkIDs: [String] = []
    private var importerHome = ImporterState.home

    private enum Step {
        case mark(id: String, old: Mark?, oldSignature: String?)
        /// Marks set on a selection at once: one ⌘Z takes them all back.
        case marks([(id: String, old: Mark?, oldSignature: String?)])
        case trash(moved: [Trashed], photos: [Photo], marks: [String: Mark], signatures: [String: String])
    }

    init(folder: URL, saved: [String: StoredMark] = [:]) {
        self.folder = folder
        self.marks = saved.mapValues(\.mark)
        self.signatures = saved.mapValues(\.files)
    }

    /// The marks as they are saved between launches, each with the files it was set on.
    var saved: [String: StoredMark] {
        var out: [String: StoredMark] = [:]
        for (id, m) in marks { if let sig = signatures[id] { out[id] = StoredMark(mark: m, files: sig) } }
        return out
    }

    var canUndo: Bool { !undoStack.isEmpty }

    /// Re-lists the folder and the importer's waiting files. A mark is dropped when its photo is gone, can't take
    /// it any more, or isn't the same files it was set on (a size or date changed, or another photo took the name).
    func reload(fileManager: FileManager = .default, importerHome home: URL? = nil) throws {
        if let h = home { importerHome = h }
        photos = try scanFolder(folder, fileManager: fileManager)
        uploading = ImporterState.uploading(home: importerHome)
        let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        clearedAsChanged = []
        marks = marks.filter { id, mark in
            guard let p = byID[id], Session.valid(mark, for: p) else { return false }
            if signatures[id] != p.signature { clearedAsChanged.append(p.stem); return false }
            return true
        }
        signatures = signatures.filter { marks[$0.key] != nil }
    }

    func photo(_ id: String) -> Photo? { index[id].map { photos[$0] } }

    static func valid(_ mark: Mark, for p: Photo) -> Bool {
        switch mark {
        case .pick, .reject: return true
        case .jpegOnly, .rawOnly: return p.hasPair     // keeping one half needs both halves
        }
    }

    /// Gives Keep Both to each of `ids` that has no mark, as a step of no undo: for photos on To Edit that were never
    /// marked (To Edit is a flag on a kept photo). Keeping removes nothing, so no Trash mark is ever set here. Returns
    /// the photos that got the mark.
    @discardableResult
    func adoptKeeps(_ ids: [String]) -> [String] {
        var done: [String] = []
        for id in ids where marks[id] == nil {
            guard let p = photo(id) else { continue }
            marks[id] = .pick
            signatures[id] = p.signature
            done.append(id)
        }
        return done
    }

    /// Sets or clears a mark. Returns false (and changes nothing) if the mark doesn't apply to this photo.
    @discardableResult
    func setMark(_ mark: Mark?, for id: String) -> Bool {
        guard let p = photo(id) else { return false }
        if let m = mark, !Session.valid(m, for: p) { return false }
        let old = marks[id]
        if old == mark { return true }
        undoStack.append(.mark(id: id, old: old, oldSignature: signatures[id]))
        marks[id] = mark
        signatures[id] = mark == nil ? nil : p.signature
        return true
    }

    /// Sets or clears marks on several photos as one step: one undo takes them all back. A change that doesn't apply
    /// to its photo (gone, or keeping one half of a lone file) is left out, as are photos already marked so. Returns
    /// the photos whose mark changed, in the order given. Only marks: nothing is moved here.
    @discardableResult
    func setMarks(_ changes: [(id: String, mark: Mark?)]) -> [String] {
        var undo: [(id: String, old: Mark?, oldSignature: String?)] = []
        var seen = Set<String>()
        for (id, mark) in changes where !seen.contains(id) {
            seen.insert(id)
            guard let p = photo(id) else { continue }
            if let m = mark, !Session.valid(m, for: p) { continue }
            let old = marks[id]
            if old == mark { continue }
            undo.append((id, old, signatures[id]))
            marks[id] = mark
            signatures[id] = mark == nil ? nil : p.signature
        }
        if !undo.isEmpty { undoStack.append(.marks(undo)) }
        return undo.map { $0.id }
    }

    func isUploading(_ p: Photo) -> Bool { p.members.contains { uploading.blocks($0) } }

    /// Why a file's cloud drive state rules out moving it: the server doesn't have it yet, or its upload failed.
    static func cloudBlock(_ state: CloudState?) -> String? {
        switch state {
        case .uploading?, .waiting?: return "not uploaded to the cloud drive yet"
        case .error(let m)?: return "cloud drive upload error (\(m))"
        default: return nil
        }
    }

    /// What applying the marks would move. A photo is left whole if any of its files is still waiting in the
    /// importer's pending.json, or if `cloud` (the File Provider's state, nil where unknown) says the server doesn't
    /// have it yet or its upload failed. Files outside any cloud folder (.local) can be moved.
    func plan(cloud: (URL) -> CloudState? = { _ in nil }) -> Plan {
        var plan = Plan()
        for p in photos {
            guard let m = marks[p.id], m.removes else { continue }
            let files: [URL]
            switch m {
            case .reject: files = p.members
            case .jpegOnly: files = p.raw.map { [$0] } ?? []
            case .rawOnly: files = p.jpeg.map { [$0] } ?? []
            case .pick: files = []
            }
            if files.isEmpty { continue }
            if p.members.contains(where: { uploading.blocks($0) }) {
                let why: String
                if case .unknown(let reason) = uploading { why = reason } else { why = "still uploading to the cloud drive" }
                plan.blocked.append((p.id, why))
                continue
            }
            if let why = p.members.compactMap({ Session.cloudBlock(cloud($0)) }).first {
                plan.blocked.append((p.id, why))
                continue
            }
            plan.items.append(PlanItem(photoID: p.id, mark: m, files: files))
        }
        return plan
    }

    /// Moves the planned files. A file that fails stays, with its photo still marked. One undo step for the lot.
    /// `progress` is told after each file (files done, files planned), and `moved` as soon as a file is in the Trash
    /// (the app logs it there and then, so quitting part-way never loses where a file went). When `stop` turns true,
    /// moving ends after the photo in hand (a RAW never goes without its JPEG) and everything not tried keeps its
    /// mark, as after a refusal. Runs off the main thread in the app: the caller must not touch the session until it
    /// returns.
    func apply(_ plan: Plan, trasher: Trasher, fileManager fm: FileManager = .default,
               progress: (Int, Int) -> Void = { _, _ in }, moved: (Trashed) -> Void = { _ in },
               stop: () -> Bool = { false }) -> ApplyResult {
        var result = ApplyResult()
        let photosBefore = photos, marksBefore = marks, signaturesBefore = signatures
        let total = plan.fileCount
        var done = 0
        for item in plan.items {
            if result.denied == nil && !result.stopped && stop() { result.stopped = true }
            if result.denied != nil || result.stopped { result.notTried += item.files.count; continue }
            var allMoved = true
            for url in item.files {
                if result.denied != nil { result.notTried += 1; allMoved = false; continue }
                defer { done += 1; progress(done, total) }
                guard fm.fileExists(atPath: url.path) else {
                    result.failed.append((url, "no longer in the folder")); allMoved = false; continue
                }
                do {
                    let to = try trasher.trash(url)
                    let t = Trashed(original: url, inTrash: to)
                    result.moved.append(t)
                    moved(t)
                    remove(url, from: item.photoID)
                } catch {
                    result.failed.append((url, error.localizedDescription)); allMoved = false
                    if let d = TrashDenial.from(error, file: url) { result.denied = d }
                }
            }
            if allMoved {
                marks[item.photoID] = nil; signatures[item.photoID] = nil
            } else if let p = photo(item.photoID) {
                signatures[item.photoID] = p.signature     // what is left keeps its mark, to try again
            }
        }
        photos.removeAll { $0.jpeg == nil && $0.raw == nil }
        if !result.moved.isEmpty {
            undoStack.append(.trash(moved: result.moved, photos: photosBefore, marks: marksBefore,
                                    signatures: signaturesBefore))
        }
        return result
    }

    private func remove(_ url: URL, from id: String) {
        guard let i = index[id], photos[i].id == id else { return }
        if photos[i].jpeg == url { photos[i].jpeg = nil }
        if photos[i].raw == url { photos[i].raw = nil }
    }

    /// Undoes the last mark, or puts back the files of the last apply. Returns what happened, for the status line.
    /// Files that can't be put back (a file now has that name, or the Trash was emptied) are reported, not forced.
    @discardableResult
    func undo(trasher: Trasher) -> String? {
        guard let step = undoStack.popLast() else { return nil }
        lastUndoneMarkID = nil
        lastUndoneMarkIDs = []
        switch step {
        case let .mark(id, old, oldSignature):
            lastUndoneMarkID = id
            lastUndoneMarkIDs = [id]
            marks[id] = old
            signatures[id] = oldSignature
            return "Undid mark on \(photo(id)?.stem ?? id)"
        case let .marks(changes):
            for c in changes.reversed() {
                marks[c.id] = c.old
                signatures[c.id] = c.oldSignature
            }
            lastUndoneMarkIDs = changes.map { $0.id }
            return changes.count == 1 ? "Undid mark on \(photo(changes[0].id)?.stem ?? changes[0].id)"
                : "Undid marks on \(changes.count) photos"
        case let .trash(moved, photosBefore, marksBefore, signaturesBefore):
            var failed: [String] = []
            for t in moved {
                guard let from = t.inTrash else { failed.append(t.original.lastPathComponent); continue }
                do { try trasher.restore(from, to: t.original) } catch { failed.append(t.original.lastPathComponent) }
            }
            photos = photosBefore
            marks = marksBefore
            signatures = signaturesBefore
            if failed.isEmpty { return "Put back \(moved.count) file\(moved.count == 1 ? "" : "s") from the Trash" }
            // What really is in the folder now wins over the snapshot.
            try? reload()
            return "Put back \(moved.count - failed.count) of \(moved.count) files. Not restored: "
                + failed.prefix(5).joined(separator: ", ") + (failed.count > 5 ? "…" : "")
        }
    }
}

// MARK: - Several photos at once

/// To Edit follows some marks by itself: a photo to delete can't be edited, a RAW kept alone is there to be developed.
enum EditFollow {
    /// Whether the photo is on To Edit after `target` replaces `previous`, and whether the mark put it there (`auto`).
    /// To Edit is a flag on a kept photo, so a mark that keeps nothing (Delete both) or no mark at all takes it off;
    /// Keep RAW only adds it; the RAW mark going takes off only what it added itself.
    static func after(target: Mark?, previous: Mark?, editing: Bool, auto: Bool) -> (edit: Bool, auto: Bool) {
        if target == nil || target == .reject { return (false, false) }
        if target == .rawOnly, !editing { return (true, true) }
        if target != .rawOnly, previous == .rawOnly, auto, editing { return (false, false) }
        return (editing, auto)
    }
}

/// A selection of several grid entries, and what a mark or E does to all of it. Pure: the app's model applies it.
/// What a key of the mark group means, apart from its modifiers: "." (Photos' Favorite) is Keep whatever Shift says,
/// since on some layouts (AZERTY) a full stop needs Shift; only K and P (its old name) with Shift keep one frame of a burst.
enum KeepKey {
    enum Action: Equatable { case keep, keepOnlyThisFrame }
    static func action(characters: String, shift: Bool) -> Action? {
        switch characters.lowercased() {
        case "k", "p": return shift ? .keepOnlyThisFrame : .keep
        case ".": return .keep
        default: return nil
        }
    }
}

enum Bulk {
    /// The photos a selection stands for, in grid order: each selected entry's photos, a closed stack's being all its
    /// shown frames (as selecting a stack in Photos or Finder takes everything in it). `selected` holds entry ids;
    /// an id of any photo inside a closed stack selects that stack, so a cover that changed is still found.
    static func photos(selected: Set<String>, entries: [Stacks.Entry]) -> [String] {
        guard !selected.isEmpty else { return [] }
        var out: [String] = []
        for e in entries where e.photos.contains(where: selected.contains) { out += e.photos }
        return out
    }

    /// How many photos of the selection are hidden in closed stacks (not counting their covers), and in how many.
    static func hidden(selected: Set<String>, entries: [Stacks.Entry]) -> (frames: Int, stacks: Int) {
        var frames = 0, stacks = 0
        for case let .stack(_, f, _) in entries where f.contains(where: selected.contains) {
            stacks += 1; frames += f.count - 1
        }
        return (frames, stacks)
    }

    /// The entries from `anchor` to `to`, both included, in grid order (Shift-click, Shift-arrow). Just `to` when the
    /// anchor isn't shown any more.
    static func range(from anchor: String, to: String, in ids: [String]) -> [String] {
        guard let j = ids.firstIndex(of: to) else { return [] }
        guard let i = ids.firstIndex(of: anchor) else { return [to] }
        return Array(ids[min(i, j)...max(i, j)])
    }

    /// The entries of `ids` that hold a photo of `selected`, as entry ids (a stack by its cover as it is now).
    static func normalized(_ selected: Set<String>, entries: [Stacks.Entry]) -> Set<String> {
        var out = Set<String>()
        for e in entries where e.photos.contains(where: selected.contains) { out.insert(e.id) }
        return out
    }

    struct Plan: Equatable {
        /// The mark each changing photo gets (nil clears it), in grid order.
        var changes: [Change] = []
        /// Photos left as they were because the mark doesn't apply to them (J or R on a lone JPEG or RAW).
        var skipped: [String] = []
        /// Whether the key cleared the mark (every photo already had it, so pressing it again takes it off, as for one).
        var clears = false

        struct Change: Equatable { let id: String; let mark: Mark? }
    }

    /// ⇧P on a frame of a burst: keep this frame, delete both files of every other frame. A frame the person decided
    /// on by hand is left as it is: a pick, Keep JPEG only, Keep RAW only, or a photo on To Edit (the Trash sheet warns
    /// about a RAW going from To Edit, and that has to keep meaning something). Frames already Delete both stay so.
    struct KeepOne: Equatable {
        /// What changes: the kept frame becomes a pick, each other frame Delete both.
        var changes: [Plan.Change] = []
        /// The other frames that end up marked Delete both (already or now).
        var removing: [String] = []
        /// The other frames left alone because of an earlier choice.
        var left: [String] = []
    }

    static func keepOne(_ keep: String, in frames: [String], marks: [String: Mark], toEdit: Set<String> = []) -> KeepOne {
        var r = KeepOne()
        if marks[keep] != .pick { r.changes.append(Plan.Change(id: keep, mark: .pick)) }
        for id in frames where id != keep {
            switch marks[id] {
            case .pick?, .jpegOnly?, .rawOnly?: r.left.append(id)
            case .reject?: r.removing.append(id)
            case nil:
                if toEdit.contains(id) { r.left.append(id); continue }
                r.changes.append(Plan.Change(id: id, mark: .reject))
                r.removing.append(id)
            }
        }
        return r
    }

    /// What a mark key does to the selection's photos. As for one photo, the same key again clears it: when every
    /// photo that can take the mark already has it, the mark comes off them all. Otherwise every photo that can take
    /// it gets it, and those that can't (keeping one half of a lone file) are left as they are and listed.
    static func plan(_ mark: Mark?, photos: [Photo], marks: [String: Mark]) -> Plan {
        var plan = Plan()
        guard let m = mark else {
            plan.changes = photos.filter { marks[$0.id] != nil }.map { Plan.Change(id: $0.id, mark: nil) }
            return plan
        }
        let able = photos.filter { Session.valid(m, for: $0) }
        plan.skipped = photos.filter { !Session.valid(m, for: $0) }.map(\.id)
        if !able.isEmpty, able.allSatisfy({ marks[$0.id] == m }) {
            plan.clears = true
            plan.changes = able.map { Plan.Change(id: $0.id, mark: nil) }
        } else {
            plan.changes = able.filter { marks[$0.id] != m }.map { Plan.Change(id: $0.id, mark: m) }
        }
        return plan
    }

    /// What E does to the selection: adds every photo that can be edited to To Edit, or, when all of them are on it
    /// already, takes them all off. Photos marked Delete both can't be edited and are left out (listed in `skipped`).
    static func edit(photos ids: [String], marks: [String: Mark], toEdit: Set<String>)
        -> (add: [String], remove: [String], skipped: [String]) {
        let able = ids.filter { marks[$0] != .reject }
        let skipped = ids.filter { marks[$0] == .reject }
        if !able.isEmpty, able.allSatisfy(toEdit.contains) { return ([], able, skipped) }
        return (able.filter { !toEdit.contains($0) }, [], skipped)
    }

    /// "DSCF0012, DSCF0013 and 4 more": a few names of a list, for the status line.
    static func names(_ stems: [String], limit: Int = 3) -> String {
        guard stems.count > limit else {
            return stems.count <= 1 ? (stems.first ?? "") : stems.dropLast().joined(separator: ", ") + " and " + stems.last!
        }
        return stems.prefix(limit).joined(separator: ", ") + " and \(stems.count - limit) more"
    }
}

// MARK: - Marks kept between launches

/// Where Fuji Keep keeps its own files (FUJI_CULL_HOME overrides it, for tests and trying it out).
enum AppSupport {
    static var dir: URL {
        if let h = ProcessInfo.processInfo.environment["FUJI_CULL_HOME"] { return URL(fileURLWithPath: h) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FujiCull")
    }
}

/// A mark as saved, with the files it was set on (Photo.signature).
struct StoredMark: Codable, Equatable {
    let mark: Mark
    let files: String
}

struct MarkStore {
    let url: URL

    static var standard: MarkStore { MarkStore(url: AppSupport.dir.appendingPathComponent("marks.json")) }

    /// Every folder's marks. `unreadable` when the file exists but can't be read or decoded (damaged, or the
    /// earlier format without file signatures): saving then sets it aside instead of writing over it.
    private func read() -> (all: [String: [String: StoredMark]], unreadable: Bool) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([:], false) }
        guard let data = try? Data(contentsOf: url),
              let a = try? JSONDecoder().decode([String: [String: StoredMark]].self, from: data) else { return ([:], true) }
        return (a, false)
    }

    func load(for folder: URL) -> [String: StoredMark] { read().all[folder.standardizedFileURL.path] ?? [:] }

    func save(_ marks: [String: StoredMark], for folder: URL) throws {
        let r = read()
        if r.unreadable {
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("marks-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: url, to: aside)
        }
        var a = r.all
        a[folder.standardizedFileURL.path] = marks.isEmpty ? nil : marks
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(a).write(to: url, options: .atomic)
    }
}

// MARK: - Tone

/// Quick tone fixes for the large view: how a photo is drawn while judging it, never written into its files. Each
/// step of a key press moves one value; the picture is redrawn from the untouched original every time.
struct Tone: Codable, Equatable, Hashable {
    var exposure = 0.0      // EV, -2...2
    var shadows = 0.0       // -1...1, positive lifts
    var highlights = 0.0    // -1...0, negative pulls bright areas down
    var contrast = 0.0      // -1...1
    var vibrance = 0.0      // -1...1

    enum Adjust: String, CaseIterable { case exposure, shadows, highlights, contrast, vibrance }

    var isNeutral: Bool { self == Tone() }

    /// The presets in the tone panel: where a photo of that kind usually starts. Starting points to judge a frame by,
    /// not a look: the sliders move from here.
    struct Preset: Identifiable {
        let name: String
        let symbol: String      // SF Symbol
        let tone: Tone
        var id: String { name }
    }
    static let presets: [Preset] = [
        Preset(name: "Night", symbol: "moon.stars", tone: Tone(exposure: 0.5, shadows: 0.6, highlights: -0.3, contrast: -0.1, vibrance: 0.1)),
        Preset(name: "Underexposed", symbol: "sun.min", tone: Tone(exposure: 1.0, shadows: 0.4, highlights: -0.2, contrast: 0, vibrance: 0.1)),
        Preset(name: "Overexposed", symbol: "sun.max", tone: Tone(exposure: -0.75, shadows: 0, highlights: -0.7, contrast: 0.1, vibrance: 0)),
        Preset(name: "Backlit", symbol: "sun.horizon", tone: Tone(exposure: 0.25, shadows: 0.8, highlights: -0.5, contrast: 0.1, vibrance: 0.1)),
    ]

    /// The preset these values are exactly, if any (the panel marks it).
    var presetName: String? { Tone.presets.first { $0.tone == self }?.name }

    /// Auto: from a small grey copy of the picture (0 = black, 255 = white, as displayed), the fixes a quick look would
    /// make. Exposure moves the middle grey toward a mid tone, shadows lift when much of the frame is near black,
    /// highlights come down when much is near white, and a flat frame gets contrast. Neutral for an even frame.
    static func auto(luma: [UInt8]) -> Tone {
        guard luma.count >= 16 else { return Tone() }
        var hist = [Int](repeating: 0, count: 256)
        for v in luma { hist[Int(v)] += 1 }
        let n = Double(luma.count)
        func percentile(_ q: Double) -> Double {
            var acc = 0.0
            for (i, c) in hist.enumerated() { acc += Double(c); if acc / n >= q { return Double(i) / 255 } }
            return 1
        }
        let median = max(percentile(0.5), 0.02)
        let dark = Double(hist[0...30].reduce(0, +)) / n         // under about 12%
        let bright = Double(hist[240...255].reduce(0, +)) / n    // over about 94%
        let range = percentile(0.99) - percentile(0.01)
        // Middle grey as light, 0.42 as displayed (a touch under the middle: a photo is judged a little dim).
        var ev = log2(pow(0.42, 2.2) / pow(median, 2.2)) * 0.7
        ev = min(max(ev, -1.5), 1.5)
        if abs(ev) < 0.2 { ev = 0 }
        var t = Tone()
        t.exposure = (ev * 20).rounded() / 20
        // Brightening shows the dark parts too, so only what is still dark after it asks for lifting.
        let lift = ev > 0 ? dark * 0.6 : dark
        t.shadows = lift > 0.08 ? (min(0.8, lift * 1.6) * 10).rounded() / 10 : 0
        t.highlights = bright > 0.04 ? -(min(0.8, bright * 3) * 10).rounded() / 10 : 0
        t.contrast = range < 0.7 ? (min(0.3, (0.7 - range) * 0.8) * 10).rounded() / 10 : 0
        t.vibrance = t.isNeutral ? 0 : 0.1
        return t
    }

    static func range(_ a: Adjust) -> ClosedRange<Double> {
        switch a {
        case .exposure: return -2...2
        case .highlights: return -1...0
        default: return -1...1
        }
    }
    static func step(_ a: Adjust) -> Double { a == .exposure ? 0.25 : 0.1 }

    /// The slider's name in the panel.
    static func title(_ a: Adjust) -> String { a.rawValue.capitalized }

    /// A slider's value moved to `v`, kept in range and rounded to hundredths.
    func setting(_ a: Adjust, to v: Double) -> Tone {
        let r = Tone.range(a)
        let x = (min(max(v, r.lowerBound), r.upperBound) * 100).rounded() / 100
        var t = self
        switch a {
        case .exposure: t.exposure = x
        case .shadows: t.shadows = x
        case .highlights: t.highlights = x
        case .contrast: t.contrast = x
        case .vibrance: t.vibrance = x
        }
        return t
    }

    func value(_ a: Adjust) -> Double {
        switch a {
        case .exposure: return exposure
        case .shadows: return shadows
        case .highlights: return highlights
        case .contrast: return contrast
        case .vibrance: return vibrance
        }
    }

    /// One step up (+1) or down (-1), kept inside its range and rounded so repeated steps never drift.
    func nudged(_ a: Adjust, _ direction: Int) -> Tone {
        let r = Tone.range(a)
        let v = min(max(value(a) + Double(direction) * Tone.step(a), r.lowerBound), r.upperBound)
        let rounded = (v * 100).rounded() / 100
        var t = self
        switch a {
        case .exposure: t.exposure = rounded
        case .shadows: t.shadows = rounded
        case .highlights: t.highlights = rounded
        case .contrast: t.contrast = rounded
        case .vibrance: t.vibrance = rounded
        }
        return t
    }

    /// The words for the status line after a key: "Shadows +0.3", "Exposure -0.50 EV".
    func describe(_ a: Adjust) -> String {
        let v = value(a)
        switch a {
        case .exposure: return String(format: "Exposure %+.2f EV", v)
        case .shadows: return String(format: "Shadows %+.1f", v)
        case .highlights: return String(format: "Highlights %+.1f", v)
        case .contrast: return String(format: "Contrast %+.1f", v)
        case .vibrance: return String(format: "Vibrance %+.1f", v)
        }
    }
}

/// Tone per photo, kept per folder in tone.json beside the marks (never in marks.json, never next to the photos).
/// A neutral tone is not stored.
struct ToneStore {
    let url: URL

    static var standard: ToneStore { ToneStore(url: AppSupport.dir.appendingPathComponent("tone.json")) }

    private func read() -> [String: [String: Tone]]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: [String: Tone]].self, from: data)
    }

    func load(for folder: URL) -> [String: Tone] { read()?[folder.standardizedFileURL.path] ?? [:] }

    /// Throws rather than write over a file it can't read.
    func save(_ tones: [String: Tone], for folder: URL) throws {
        guard var all = read() else { throw CocoaError(.fileReadCorruptFile) }
        all[folder.standardizedFileURL.path] = tones.isEmpty ? nil : tones
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(all).write(to: url, options: .atomic)
    }
}

// MARK: - Trash log

/// Every file moved to the Trash, appended to a log that survives quitting (⌘Z doesn't, and the Finder's Put Back
/// isn't reliable for a batch). One JSON object per line: when, where the file was, and where it went in the Trash
/// ("" if the provider gave no place), so a batch can always be found and put back by hand.
struct TrashLog {
    let url: URL

    static var standard: TrashLog { TrashLog(url: AppSupport.dir.appendingPathComponent("trash-log.jsonl")) }

    func append(_ moved: [Trashed], date: Date = Date()) throws {
        guard !moved.isEmpty else { return }
        let time = ISO8601DateFormatter().string(from: date)
        var lines = Data()
        for t in moved {
            let entry = ["time": time, "original": t.original.path, "trash": t.inTrash?.path ?? ""]
            lines.append(try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]))
            lines.append(0x0A)
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: url.path) else { try lines.write(to: url); return }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: lines)
    }
}

// MARK: - Sorted and new

/// Which photos of a folder were sorted in an earlier pass. A photo is new until a pass that decided on it ends (a
/// finished move to the Trash, or Mark All as Sorted), so the photos of the next card stand apart from the ones
/// already gone through. Deciding means a mark (Keep Both, Delete both, Keep JPEG or RAW only) or To Edit; looking at a
/// photo and moving on is not a decision. (Older files also list the photos looked at: that list is no longer read.)
struct ReviewState: Codable, Equatable {
    /// Sorted in an earlier pass.
    var sorted: Set<String> = []
    /// Photos to edit later (E), in the To Edit view; a photo is edited once an edit file sits next to it.
    var toEdit: Set<String> = []

    init(sorted: Set<String> = [], toEdit: Set<String> = []) {
        self.sorted = sorted; self.toEdit = toEdit
    }

    private enum CodingKeys: String, CodingKey { case sorted, toEdit }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sorted = try c.decodeIfPresent(Set<String>.self, forKey: .sorted) ?? []
        toEdit = try c.decodeIfPresent(Set<String>.self, forKey: .toEdit) ?? []
    }
}

struct ReviewStore {
    let url: URL

    static var standard: ReviewStore { ReviewStore(url: AppSupport.dir.appendingPathComponent("sorted.json")) }

    /// Every folder's state. A damaged file is never written over as if it were empty: what still reads is kept,
    /// folder by folder, and the file as it was is copied aside first (sorted.json.damaged-<time>).
    private func read() -> [String: ReviewState] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        if let all = try? JSONDecoder().decode([String: ReviewState].self, from: data) { return all }
        setAside()
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var all: [String: ReviewState] = [:]
        for (folder, value) in raw {
            guard JSONSerialization.isValidJSONObject(value),
                  let d = try? JSONSerialization.data(withJSONObject: value),
                  let st = try? JSONDecoder().decode(ReviewState.self, from: d) else { continue }
            all[folder] = st
        }
        return all
    }

    private func setAside() {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let copy = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".damaged-" + stamp)
        if !FileManager.default.fileExists(atPath: copy.path) { try? FileManager.default.copyItem(at: url, to: copy) }
    }

    /// Nil when the folder was never recorded (the first time, see Review.baseline).
    func load(for folder: URL) -> ReviewState? { read()[folder.standardizedFileURL.path] }

    func save(_ state: ReviewState, for folder: URL) throws {
        var all = read()
        all[folder.standardizedFileURL.path] = state
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(all).write(to: url, options: .atomic)
    }
}

enum Review {
    /// The first time a folder is opened with this: photos taken up to the last move to the Trash from it, or up to
    /// the newest marked photo, count as sorted (photos are gone through in time order); the rest are new.
    static func baseline(photos: [Photo], marks: [String: Mark], lastMove: Date?) -> Set<String> {
        let lastMarked = photos.filter { marks[$0.id] != nil }.map(\.date).max()
        guard let cutoff = [lastMove, lastMarked].compactMap({ $0 }).max() else { return [] }
        return Set(photos.filter { $0.date <= cutoff }.map(\.id))
    }

    /// The time of the last move to the Trash of a file in `folder`, from the trash log.
    static func lastMove(in log: TrashLog, folder: URL) -> Date? {
        guard let text = try? String(contentsOf: log.url, encoding: .utf8) else { return nil }
        let prefix = folder.standardizedFileURL.path + "/"
        let iso = ISO8601DateFormatter()
        var last: Date?
        for line in text.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String],
                  obj["original"]?.hasPrefix(prefix) == true, let t = obj["time"].flatMap(iso.date) else { continue }
            if last.map({ t > $0 }) ?? true { last = t }
        }
        return last
    }

    /// The end of a pass: what was decided on (marked, or put on To Edit) joins the sorted photos; photos no longer
    /// in the folder are forgotten. New photos nobody decided on stay new, however often they were looked at.
    static func finish(_ s: ReviewState, photos: [String], marked: Set<String>) -> ReviewState {
        let present = Set(photos)
        return ReviewState(sorted: s.sorted.union(marked).union(s.toEdit).intersection(present),
                           toEdit: s.toEdit.intersection(present))
    }

    /// File types an edit is saved as next to the photo (same name): Affinity's own documents, or a TIFF or PSD.
    static let editTypes: Set<String> = ["afphoto", "afdesign", "tif", "tiff", "psd"]

    /// Edited: an edit file with the photo's name sits next to it (DSCF1234.afphoto beside DSCF1234.JPG).
    static func isEdited(_ p: Photo) -> Bool { p.others.contains { editTypes.contains($0.pathExtension.lowercased()) } }

    /// How far the new photos are gone through: decided on (marked, or on To Edit), of all new ones.
    static func progress(photos: [String], state s: ReviewState, marks: [String: Mark]) -> (done: Int, total: Int) {
        var done = 0, total = 0
        for id in photos where !s.sorted.contains(id) {
            total += 1
            if marks[id] != nil || s.toEdit.contains(id) { done += 1 }
        }
        return (done, total)
    }
}

// MARK: - Sharpness hint

enum Sharpness {
    /// How much fine detail the sharpest parts of a picture hold: the variance of the Laplacian (edge strength) in
    /// tiles, taking a high percentile so a sharp subject on a soft background still scores high. `gray` is 8-bit
    /// luminance, row by row. Only comparable between similar pictures, such as the frames of one burst.
    static func score(gray: [UInt8], width w: Int, height h: Int, tile: Int = 32, percentile: Double = 0.9) -> Double {
        var tiles = tileDetail(gray: gray, width: w, height: h, tile: tile).map(\.detail)
        guard !tiles.isEmpty else { return 0 }
        tiles.sort()
        return tiles[min(tiles.count - 1, Int(Double(tiles.count - 1) * percentile))]
    }

    /// Where the picture holds the most fine detail: the centre of the best tile, normalised to 0...1 (top-left
    /// origin). The fallback for F when the camera didn't record its focus point. nil for a flat picture.
    static func sharpestSpot(gray: [UInt8], width w: Int, height h: Int, tile: Int = 48) -> CGPoint? {
        guard let best = tileDetail(gray: gray, width: w, height: h, tile: tile).max(by: { $0.detail < $1.detail }),
              best.detail > 0 else { return nil }
        return CGPoint(x: best.center.x / Double(w), y: best.center.y / Double(h))
    }

    /// Variance of the Laplacian per tile, with each tile's centre in pixels.
    static func tileDetail(gray: [UInt8], width w: Int, height h: Int, tile: Int) -> [(center: CGPoint, detail: Double)] {
        guard w >= 3, h >= 3, tile > 0, gray.count >= w * h else { return [] }
        var tiles: [(center: CGPoint, detail: Double)] = []
        var ty = 1
        while ty < h - 1 {
            var tx = 1
            while tx < w - 1 {
                var sum = 0.0, sumSq = 0.0, n = 0.0
                for y in ty..<min(ty + tile, h - 1) {
                    let row = y * w
                    for x in tx..<min(tx + tile, w - 1) {
                        let i = row + x
                        let l = 4 * Double(gray[i]) - Double(gray[i - 1]) - Double(gray[i + 1])
                            - Double(gray[i - w]) - Double(gray[i + w])
                        sum += l; sumSq += l * l; n += 1
                    }
                }
                if n > 0 {
                    let cx = Double(tx) + Double(min(tile, w - 1 - tx)) / 2
                    let cy = Double(ty) + Double(min(tile, h - 1 - ty)) / 2
                    tiles.append((CGPoint(x: cx, y: cy), sumSq / n - (sum / n) * (sum / n)))
                }
                tx += tile
            }
            ty += tile
        }
        return tiles
    }

    /// Photos taken within `gap` seconds of the one before form a burst. Chained: a burst lasts as long as the
    /// shutter keeps firing, however long that is; only a pause longer than `gap` starts a new one. File times on
    /// the card are FAT times (2 s steps), so a gap under ~3 s splits bursts that were never paused.
    static func bursts(_ photos: [Photo], gap: TimeInterval = Stacks.defaultGap) -> [[String]] {
        var out: [[String]] = []
        var last: Date?
        for p in photos.sorted(by: { ($0.date, $0.stem) < ($1.date, $1.stem) }) {
            if let l = last, p.date.timeIntervalSince(l) <= gap { out[out.count - 1].append(p.id) } else { out.append([p.id]) }
            last = p.date
        }
        return out
    }

    enum Hint: Equatable { case sharpest, soft }

    /// Within each burst of two or more whose scores are all known: the sharpest frame, and frames well below it.
    static func hints(photos: [Photo], scores: [String: Double], softBelow: Double = 0.55,
                      gap: TimeInterval = Stacks.defaultGap) -> [String: Hint] {
        hints(bursts: bursts(photos, gap: gap), scores: scores, softBelow: softBelow)
    }

    static func hints(bursts: [[String]], scores: [String: Double], softBelow: Double = 0.55) -> [String: Hint] {
        var out: [String: Hint] = [:]
        for burst in bursts where burst.count >= 2 {
            let s = burst.compactMap { scores[$0] }
            guard s.count == burst.count, let best = s.max(), best > 0 else { continue }
            for id in burst {
                let v = scores[id]!
                if v == best { out[id] = .sharpest } else if v < best * softBelow { out[id] = .soft }
            }
        }
        return out
    }
}

// MARK: - Stacks

/// Bursts drawn as one stack in the grid, as Photos and Lightroom stack them: one cover (the sharpest frame once
/// they are measured), opened to see and mark the frames one by one. Only how the grid lays photos out: marks,
/// plans and the Trash never look at stacks, and every mark stays on the one frame it was given to.
enum Stacks {
    static let gapKey = "burstGap"
    static let enabledKey = "stackBursts"
    static let defaultGap: TimeInterval = 4
    static let gapRange: ClosedRange<Double> = 1...10

    enum Entry: Equatable, Identifiable {
        /// A photo outside any stack (or in a burst of which only it is shown).
        case photo(String)
        /// A closed stack: `frames` are the burst's shown frames in order, `cover` one of them; `key` names the burst.
        case stack(cover: String, frames: [String], key: String)
        /// One frame of an open stack, `index` counted from 0 among the burst's shown frames.
        case frame(String, index: Int, count: Int, key: String)

        /// The photo this entry stands for, and selects.
        var id: String {
            switch self {
            case .photo(let i): return i
            case .stack(let c, _, _): return c
            case .frame(let i, _, _, _): return i
            }
        }
        /// Every photo the entry stands for: one, or all the frames of a closed stack.
        var photos: [String] {
            if case .stack(_, let f, _) = self { return f }
            return [id]
        }
    }

    /// The key of a burst: its first frame, which doesn't change when frames are marked or measured.
    static func key(_ burst: [String]) -> String { burst.first ?? "" }

    /// The grid's entries for `shown` (photo ids, in grid order): each burst of two or more shown frames becomes
    /// one stack where it starts, unless it is in `open`. The cover is the sharpest shown frame once every shown
    /// frame is measured, else the first. Every shown photo is in exactly one entry.
    static func entries(shown: [String], bursts: [[String]], open: Set<String>, scores: [String: Double]) -> [Entry] {
        let shownSet = Set(shown)
        var burstOf: [String: [String]] = [:]
        for b in bursts where b.count >= 2 {
            let visible = b.filter { shownSet.contains($0) }
            guard visible.count >= 2 else { continue }
            for id in visible { burstOf[id] = visible }
        }
        var out: [Entry] = []
        var done = Set<String>()
        for id in shown {
            guard let frames = burstOf[id] else { out.append(.photo(id)); continue }
            let key = key(bursts.first { $0.contains(id) } ?? frames)
            if open.contains(key) {
                out.append(.frame(id, index: frames.firstIndex(of: id) ?? 0, count: frames.count, key: key))
            } else if !done.contains(key) {
                done.insert(key)
                out.append(.stack(cover: cover(frames, scores: scores), frames: frames, key: key))
            }
        }
        return out
    }

    /// `entries` (in time order) turned round for a grid with the newest photos on top. Each entry stays where its
    /// first frame was; the frames of an open stack keep their own order, so a burst still reads frame 1 to n.
    static func newestFirst(_ entries: [Entry]) -> [Entry] {
        let rev = Array(entries.reversed())
        var out: [Entry] = []
        var i = 0
        while i < rev.count {
            guard case .frame(_, _, _, let key) = rev[i] else { out.append(rev[i]); i += 1; continue }
            var j = i
            while j < rev.count, case .frame(_, _, _, let k) = rev[j], k == key { j += 1 }
            out += rev[i..<j].reversed()
            i = j
        }
        return out
    }

    static func cover(_ frames: [String], scores: [String: Double]) -> String {
        let s = frames.compactMap { scores[$0] }
        guard s.count == frames.count, let best = s.max() else { return frames.first ?? "" }
        return frames.first { scores[$0] == best } ?? frames[0]
    }

    /// What the frames of a closed stack other than its cover are marked with, for the cover to show: a stack never
    /// hides that frames in it are marked for removal.
    struct Summary: Equatable {
        var removing = 0
        var picks = 0
    }

    static func summary(frames: [String], cover: String, marks: [String: Mark]) -> Summary {
        var s = Summary()
        for id in frames where id != cover {
            if marks[id]?.removes == true { s.removing += 1 } else if marks[id] == .pick { s.picks += 1 }
        }
        return s
    }
}

/// How the grid lays its entries out, as Photos lays out its Days view: a section per day (when wanted), rows of
/// `cols` entries, and an open stack on rows of its own inside one group, so its frames read as one burst and don't
/// flow in among the photos either side. Only layout: what is shown and selected comes from the entries.
enum GridLayout {
    enum Item: Identifiable, Equatable {
        case row([Stacks.Entry])
        /// An open stack's frames, on rows of their own.
        case stack(key: String, rows: [[Stacks.Entry]])

        var id: String {
            switch self {
            case .row(let e): return "row:" + (e.first?.id ?? "")
            case .stack(let k, _): return "stack:" + k
            }
        }
        /// The rows as they are on screen, as photo ids (a closed stack is its cover).
        var rows: [[String]] {
            switch self {
            case .row(let e): return [e.map(\.id)]
            case .stack(_, let r): return r.map { $0.map(\.id) }
            }
        }
    }

    struct Section: Identifiable, Equatable {
        let id: String
        /// The day it holds, or nil when the grid isn't split by day.
        let day: Date?
        var items: [Item]
        /// How many photos it holds, frames of closed stacks included.
        var count: Int
        /// Which part of a grid split into new and sorted photos it belongs to (nil when the grid isn't split).
        var part: Part? = nil
    }

    enum Part: Equatable { case new, sorted }

    /// `dayOf` gives an entry's day (start of the day); nil keeps everything in one section. Entries come in date
    /// order, so a day's entries are together.
    static func sections(_ entries: [Stacks.Entry], cols: Int, dayOf: ((Stacks.Entry) -> Date)? = nil) -> [Section] {
        let cols = max(1, cols)
        var out: [Section] = []
        var i = 0
        while i < entries.count {
            let day = dayOf?(entries[i])
            var j = i + 1
            while j < entries.count, dayOf?(entries[j]) == day { j += 1 }
            let part = Array(entries[i..<j])
            var id = day.map { "day:\(Int($0.timeIntervalSince1970))" } ?? "all"
            if out.contains(where: { $0.id == id }) { id += "#\(out.count)" }
            out.append(Section(id: id, day: day, items: items(part, cols: cols), count: part.reduce(0) { $0 + $1.photos.count }))
            i = j
        }
        return out
    }

    private static func items(_ part: [Stacks.Entry], cols: Int) -> [Item] {
        var items: [Item] = [], row: [Stacks.Entry] = []
        var k = 0
        while k < part.count {
            if case .frame(_, _, _, let key) = part[k] {
                if !row.isEmpty { items.append(.row(row)); row = [] }
                var frames: [Stacks.Entry] = []
                while k < part.count, case .frame(_, _, _, let kk) = part[k], kk == key { frames.append(part[k]); k += 1 }
                items.append(.stack(key: key, rows: stride(from: 0, to: frames.count, by: cols).map {
                    Array(frames[$0..<min($0 + cols, frames.count)])
                }))
                continue
            }
            row.append(part[k]); k += 1
            if row.count == cols { items.append(.row(row)); row = [] }
        }
        if !row.isEmpty { items.append(.row(row)) }
        return items
    }

    /// Every row on screen, top to bottom, for the up and down arrows.
    static func rows(_ sections: [Section]) -> [[String]] { sections.flatMap { $0.items.flatMap(\.rows) } }

    /// The photo above (`by` -1) or below (+1) `id`: same column in the next row, or that row's last photo when it
    /// is shorter, as the Finder's icon view moves. Nil at the top or bottom.
    static func step(from id: String, rows: [[String]], by: Int) -> String? {
        guard let r = rows.firstIndex(where: { $0.contains(id) }), let c = rows[r].firstIndex(of: id) else { return nil }
        let t = r + by
        guard rows.indices.contains(t), !rows[t].isEmpty else { return nil }
        return rows[t][min(c, rows[t].count - 1)]
    }
}

// MARK: - Where the grid is scrolled to

/// What the grid says about where you are while it scrolls fast: the date at its top edge, as a day, a month or a
/// year, whichever tells the places in this library apart without more words than they need.
enum ScrubLabel {
    enum Grain: Equatable { case day, month, year }

    /// A library of a few months reads in days, one of a few years in months, a longer one in years.
    static func grain(from first: Date, to last: Date) -> Grain {
        let days = abs(last.timeIntervalSince(first)) / 86_400
        if days <= 92 { return .day }
        if days <= 3 * 366 { return .month }
        return .year
    }

    static func text(_ date: Date, grain: Grain, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        var cal = calendar; cal.locale = locale
        let thisYear = cal.isDate(date, equalTo: now, toGranularity: .year)
        func format(_ style: Date.FormatStyle) -> String {
            var s = style; s.locale = locale; s.timeZone = cal.timeZone; s.calendar = cal
            return date.formatted(s)
        }
        switch grain {
        case .day:
            return format(thisYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
        case .month: return format(.dateTime.month(.abbreviated).year())
        case .year: return format(.dateTime.year())
        }
    }
}

/// The grid's rows with a weight (about how tall they are) and a date each, so that how far down the scroll bar is
/// gives the date there. The lazy grid knows no row's place before it has built it (and its reported height is an
/// estimate), so the places are worked out here from the rows' own heights in points.
struct ScrubIndex {
    private var starts: [Double] = []
    private var dates: [Date?] = []
    private(set) var total: Double = 0
    private(set) var first: Date?
    private(set) var last: Date?

    init(_ rows: [(weight: Double, date: Date?)]) {
        for r in rows where r.weight > 0 {
            starts.append(total); dates.append(r.date); total += r.weight
            if let d = r.date {
                if first == nil || d < first! { first = d }
                if last == nil || d > last! { last = d }
            }
        }
    }

    /// The date at `fraction` (0 at the top, 1 at the bottom) of the grid. A row without a date (a heading, a folded
    /// part) takes the next row's, or the one before when it is the last.
    func date(at fraction: Double) -> Date? {
        guard !starts.isEmpty, total > 0 else { return nil }
        let y = min(max(fraction, 0), 1) * total
        var lo = 0, hi = starts.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if starts[mid] <= y { lo = mid } else { hi = mid - 1 } }
        if let d = dates[lo] { return d }
        for i in lo..<dates.count { if let d = dates[i] { return d } }
        for i in stride(from: lo, through: 0, by: -1) { if let d = dates[i] { return d } }
        return nil
    }

    /// The label at `fraction`, or nil when there is nothing to tell apart (a library of one day, or no dates).
    func label(at fraction: Double, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let f = first, let l = last, let d = date(at: fraction) else { return nil }
        let grain = ScrubLabel.grain(from: f, to: l)
        guard ScrubLabel.text(f, grain: grain, now: now, calendar: calendar, locale: locale)
                != ScrubLabel.text(l, grain: grain, now: now, calendar: calendar, locale: locale) else { return nil }
        return ScrubLabel.text(d, grain: grain, now: now, calendar: calendar, locale: locale)
    }
}

/// Where the system's scroll bar thumb is, so the label can sit beside it. `offset` is the scrolled distance,
/// `content` and `view` the heights of the grid and of what shows of it.
enum ScrollThumb {
    static func fraction(offset: Double, content: Double, view: Double) -> Double {
        let range = content - view
        return range > 0 ? min(max(offset / range, 0), 1) : 0
    }
    /// The thumb's centre from the top of the view, as the scroller sizes it (its length is the share of the grid
    /// in view, never under a minimum).
    static func center(offset: Double, content: Double, view: Double, minimum: Double = 28) -> Double {
        guard content > view, view > 0 else { return view / 2 }
        let length = max(minimum, view * view / content)
        return fraction(offset: offset, content: content, view: view) * (view - length) + length / 2
    }
}

// MARK: - Focus point

/// Where the camera focused, normalised to 0...1 in the upright image; `size` is the AF area's, when recorded.
struct FocusArea: Equatable {
    var center: CGPoint
    var size: CGSize?
    /// How far the frame can be trusted, from the camera's own focus settings (unknown when they weren't readable).
    var context: FocusContext?
    var trust: FocusTrust { context?.trust ?? .unknown }
}

/// What the recorded AF frame really tells you. The camera saves where its AF frame was when it locked, not where the
/// subject is: with the camera moved afterwards (focus and recompose), a subject that moved (AF-C), or the camera
/// choosing the spot itself (zone, wide/tracking, face detection), the frame can sit nowhere near what looks sharp.
enum FocusTrust: Equatable {
    case exact          // single-point AF-S: the frame is where the camera focused
    case approximate    // the camera picked the spot, or it was tracking: the frame is only a region
    case manual         // focused by hand: the frame is a leftover, not a focus point
    case unknown        // focus settings not readable (other cameras, edited files)
}

struct FocusContext: Equatable {
    var manual = false
    var continuous = false
    /// 0 single point, 1 zone, 2 wide/tracking (Fujifilm's FocusSettings).
    var areaMode: Int?
    var faces = 0
    var known = true

    var trust: FocusTrust {
        if manual { return .manual }
        if !known { return .unknown }
        if continuous || faces > 0 || (areaMode ?? 0) > 0 { return .approximate }
        return .exact
    }

    /// "AF-S, single point", for the details panel.
    var summary: String {
        if manual { return "Manual focus" }
        var parts = [continuous ? "AF-C" : "AF-S"]
        switch areaMode { case 1?: parts.append("zone"); case 2?: parts.append("wide/tracking"); default: parts.append("single point") }
        if faces > 0 { parts.append(faces == 1 ? "1 face detected" : "\(faces) faces detected") }
        return parts.joined(separator: ", ")
    }

    /// Why the frame may not sit on the subject; nil when it can be taken at its word.
    var caveat: String? {
        switch trust {
        case .exact: return nil
        case .approximate:
            if faces > 0 { return "Face detection chose the spot, so the frame is only the area it worked in." }
            if (areaMode ?? 0) > 0 { return "The camera chose the spot inside a zone, so the frame is only the area it worked in." }
            return "AF-C follows a moving subject, so the frame is where focus last was, not necessarily the subject."
        case .manual: return "Focused by hand: the camera has no focus point for this photo."
        case .unknown: return "This camera's focus settings can't be read, so the frame may not match the subject."
        }
    }
}

/// Reads Fujifilm's focus settings straight from the start of a JPEG (its Exif block, then the maker note), because
/// ImageIO doesn't expose them all. Tags (ExifTool's FujiFilm table): 0x1021 FocusMode (1 = manual), 0x102d
/// FocusSettings (bits 0-3: 0 AF-M, 1 AF-S, 2 AF-C; bits 8-11: area, 0 single, 1 zone, 2 wide/tracking),
/// 0x4100 FacesDetected. Reads bytes only; returns nil if the file holds no Fujifilm maker note.
enum FujiMakerNote {
    static func context(from data: Data) -> FocusContext? {
        let b = [UInt8](data)
        func u16(_ o: Int, _ le: Bool) -> Int? {
            guard o >= 0, o + 2 <= b.count else { return nil }
            return le ? Int(b[o]) | Int(b[o + 1]) << 8 : Int(b[o]) << 8 | Int(b[o + 1])
        }
        func u32(_ o: Int, _ le: Bool) -> Int? {
            guard let a = u16(o, le), let c = u16(o + 2, le) else { return nil }
            return le ? a | c << 16 : a << 16 | c
        }
        /// tag → (type, offset of its 4-byte value field) for the IFD at `ifd`.
        func entries(_ ifd: Int, _ le: Bool) -> [Int: (type: Int, field: Int)] {
            guard let n = u16(ifd, le), n < 500 else { return [:] }
            var out: [Int: (type: Int, field: Int)] = [:]
            for k in 0..<n {
                let p = ifd + 2 + 12 * k
                if let tag = u16(p, le), let type = u16(p + 2, le) { out[tag] = (type: type, field: p + 8) }
            }
            return out
        }
        guard b.count > 16, b[0] == 0xFF, b[1] == 0xD8 else { return nil }
        var i = 2
        while i + 4 < b.count, b[i] == 0xFF, let len = u16(i + 2, false) {
            if b[i + 1] == 0xDA { return nil }
            if b[i + 1] == 0xE1, i + 10 <= b.count, Array(b[i + 4..<i + 10]) == [0x45, 0x78, 0x69, 0x66, 0, 0] {
                let t = i + 10
                guard t + 8 <= b.count else { return nil }
                let le = b[t] == 0x49
                guard let ifd0 = u32(t + 4, le), let exifPtr = entries(t + ifd0, le)[0x8769],
                      let exifOff = u32(exifPtr.field, le), let note = entries(t + exifOff, le)[0x927C],
                      let noteOff = u32(note.field, le) else { return nil }
                let m = t + noteOff
                guard m + 12 <= b.count, Array(b[m..<m + 8]) == Array("FUJIFILM".utf8), let first = u32(m + 8, true) else { return nil }
                let tags = entries(m + first, true)
                func short(_ tag: Int) -> Int? { tags[tag].flatMap { $0.type == 3 ? u16($0.field, true) : nil } }
                let mode = short(0x1021)
                var c = FocusContext()
                var settings: Int?
                if let s = tags[0x102D], s.type == 4 { settings = u32(s.field, true) }
                if let s = settings {
                    c.continuous = s & 0xF == 2
                    c.areaMode = (s >> 8) & 0xF
                }
                c.manual = mode == 1 || (mode == nil && settings.map { $0 & 0xF == 0 } == true)
                c.faces = short(0x4100) ?? 0
                c.known = mode != nil || settings != nil
                return c
            }
            i += 2 + len
        }
        return nil
    }
}

enum FocusPoint {
    /// Fujifilm's maker note "FocusPixel" (tag 0x1023, not 0x1031, which is the picture mode): x, y in the unrotated image. Returns it normalised to 0...1
    /// in the upright image, or nil if it is missing or doesn't fit the image. How ImageIO exposes the tag (name or
    /// number) is a guess, so both are tried.
    static func normalised(makerFuji: [String: Any]?, width: Int, height: Int, orientation: Int) -> CGPoint? {
        guard let d = makerFuji, width > 0, height > 0 else { return nil }
        let raw = d["FocusPixel"] ?? d["4131"] ?? d["0x1023"]
        let nums: [Double]
        if let a = raw as? [NSNumber] { nums = a.map(\.doubleValue) }
        else if let a = raw as? [Double] { nums = a }
        else if let a = raw as? [Int] { nums = a.map(Double.init) }
        else if let s = raw as? String { nums = s.split(whereSeparator: { " ,".contains($0) }).compactMap { Double($0) } }
        else { return nil }
        guard nums.count >= 2 else { return nil }
        let x = nums[0] / Double(width), y = nums[1] / Double(height)
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        return upright(CGPoint(x: x, y: y), orientation: orientation)
    }

    /// ImageIO's {ExifAux} "AFInfo", as macOS reads it from an X-T4 RAF: a flat array of AF areas, five values each,
    /// e.g. [0.5450634, 0.475034, 0.04981884, 0.04993207, "f", <the same again>]. The four numbers are x, y, width
    /// and height as fractions of the unrotated image, x, y being the area's top-left corner: on a sample focused on
    /// a colour chart, corner + half the size lands on the chart's centre (0.57, 0.50), the corner itself doesn't.
    /// The fifth value's meaning is unknown and ignored. Returns the first area that fits in the image.
    static func area(exifAux: [String: Any]?, orientation: Int) -> FocusArea? {
        guard let values = exifAux?["AFInfo"] as? [Any] else { return nil }
        func number(_ v: Any) -> Double? {
            if let s = v as? String { return Double(s) }
            if let n = v as? NSNumber { return n.doubleValue }
            return nil
        }
        var i = 0
        while i + 4 <= values.count {
            let n = values[i..<i + 4].compactMap(number)
            i += 5
            guard n.count == 4, n[2] > 0, n[3] > 0, n[0] >= 0, n[1] >= 0, n[0] + n[2] <= 1, n[1] + n[3] <= 1 else { continue }
            let c = upright(CGPoint(x: n[0] + n[2] / 2, y: n[1] + n[3] / 2), orientation: orientation)
            let sideways = orientation >= 5 && orientation <= 8
            return FocusArea(center: c, size: sideways ? CGSize(width: n[3], height: n[2]) : CGSize(width: n[2], height: n[3]))
        }
        return nil
    }

    /// A normalised point in the unrotated image, moved to where it is once the photo stands upright.
    static func upright(_ p: CGPoint, orientation: Int) -> CGPoint {
        switch orientation {
        case 3: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        case 6: return CGPoint(x: 1 - p.y, y: p.x)       // rotated 90° clockwise to stand upright
        case 8: return CGPoint(x: p.y, y: 1 - p.x)
        default: return p
        }
    }
}

// MARK: - Cloud sync state

/// Where cloud drives live on a Mac: ~/Library/CloudStorage/<provider> for File Provider apps (Nextcloud, Dropbox,
/// Google Drive, OneDrive…), and ~/Library/Mobile Documents for iCloud Drive. Same rule as cloud_root() in the importer.
enum CloudDrive {
    /// The drive's top folder holding `path`, or nil outside any cloud drive.
    static func root(_ path: String) -> String? {
        let parts = (path as NSString).standardizingPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for top in ["CloudStorage", "Mobile Documents"] {
            if let i = parts.firstIndex(of: top), i > 0, parts[i - 1] == "Library", i + 1 < parts.count {
                return "/" + parts[...(i + 1)].joined(separator: "/")
            }
        }
        return nil
    }

    static func contains(_ path: String) -> Bool { root(path) != nil }

    /// What the person calls the drive holding `path`: "Nextcloud" for CloudStorage/Nextcloud-host, "iCloud Drive"…
    static func name(_ path: String) -> String? {
        guard let r = root(path) else { return nil }
        let top = (r as NSString).lastPathComponent
        if ((r as NSString).deletingLastPathComponent as NSString).lastPathComponent == "Mobile Documents" { return "iCloud Drive" }
        let provider = String(top.split(separator: "-", maxSplits: 1).first ?? Substring(top))
        return ["GoogleDrive": "Google Drive"][provider] ?? (provider.isEmpty ? nil : provider)
    }
}

enum CloudState: Equatable {
    case uploaded, uploading, waiting, local, missing
    case error(String)

    var isPending: Bool { self == .uploading || self == .waiting }
    var isError: Bool { if case .error = self { return true } else { return false } }
}

/// What the folder's files add up to, for the line under the window title.
struct SyncSummary: Equatable {
    var total = 0, uploaded = 0, pending = 0, errors = 0, local = 0
    var firstError: String?
    /// The cloud drive's name, as the person knows it ("Nextcloud", "iCloud Drive"…), set from the folder.
    var drive = "Nextcloud"

    init(_ states: [CloudState] = []) {
        for s in states {
            switch s {
            case .uploaded: uploaded += 1
            case .uploading, .waiting: pending += 1
            case .local: local += 1
            case .missing: continue
            case .error(let m): errors += 1; if firstError == nil { firstError = m }
            }
            total += 1
        }
    }

    var text: String {
        if total == 0 { return "No photos" }
        if local == total { return "Not in a cloud drive" }
        if errors > 0 { return "\(drive): \(errors) upload error\(errors == 1 ? "" : "s")" }
        if pending > 0 { return "\(drive): uploading \(pending) of \(total)" }
        return "\(drive): all uploaded"
    }

    /// The state as the Finder and iCloud Drive show it: an SF Symbol, a few words for under the folder's name,
    /// and the whole sentence for its tooltip.
    var symbol: String? {
        if total == 0 { return nil }
        if local == total { return "icloud.slash" }
        if errors > 0 { return "exclamationmark.icloud" }
        if pending > 0 { return "icloud.and.arrow.up" }
        return "checkmark.icloud"
    }

    var short: String {
        if total == 0 { return "No photos" }
        if local == total { return "Not in a cloud drive" }
        if errors > 0 { return "\(errors) upload error\(errors == 1 ? "" : "s")" }
        if pending > 0, let percent { return "\(uploaded.formatted()) of \(inCloud.formatted()) uploaded · \(percent)%" }
        return "Uploaded"
    }

    /// The files Nextcloud keeps for this folder (everything but files only on this Mac).
    var inCloud: Int { total - local }

    /// The share uploaded as a whole percent, rounded down so it never says 100% while a file is still going up.
    var percent: Int? { progress.map { Int(($0 * 100).rounded(.down)) } }

    /// How far the uploads are, while some are still going (and none failed): the share of the folder's Nextcloud
    /// files that are up, for a progress pie as the Finder draws one beside a file being copied.
    var progress: Double? {
        let inCloud = total - local
        guard pending > 0, errors == 0, inCloud > 0 else { return nil }
        return Double(uploaded) / Double(inCloud)
    }

    var detail: String {
        if total == 0 { return "No photos in this folder" }
        if local == total { return "This folder isn't in a cloud drive, so nothing here is uploaded" }
        if errors > 0 { return "\(drive) couldn't upload \(errors) file\(errors == 1 ? "" : "s")" + (firstError.map { ": \($0)" } ?? "") }
        if pending > 0 {
            return "\(drive) has \(uploaded.formatted()) of \((total - local).formatted()) files and is still uploading \(pending.formatted()). "
                + "Those can't go to the Trash until it has them."
        }
        return "\(drive) has all \(total) files"
    }

    /// The photo's worst state: an error, then a pending upload, else its files' common state.
    static func worst(_ states: [CloudState]) -> CloudState? {
        if let e = states.first(where: \.isError) { return e }
        if let p = states.first(where: \.isPending) { return p }
        return states.first
    }
}

// MARK: - Viewfinder readout

/// What the camera recorded about the shot, for the viewfinder readout over the photo (any field may be missing).
struct ShotData: Equatable {
    var shutter: Double?        // seconds
    var aperture: Double?       // f-number
    var iso: Int?
    var bias: Double?           // exposure compensation, EV
    var focalLength: Double?    // mm

    var isEmpty: Bool { shutter == nil && aperture == nil && iso == nil && bias == nil && focalLength == nil }
}

/// The words of the readout, in the plain upper-case a camera's viewfinder uses. Kept apart from how they are drawn.
enum Viewfinder {
    static func shutter(_ s: Double) -> String {
        guard s > 0 else { return "" }
        if s >= 1 { return s == s.rounded() ? "\(Int(s))\"" : String(format: "%.1f\"", s) }
        return "1/\(Int((1 / s).rounded()))"
    }
    static func aperture(_ f: Double) -> String { f == f.rounded() ? "F\(Int(f))" : String(format: "F%.1f", f) }
    static func iso(_ v: Int) -> String { "ISO \(v)" }
    static func focal(_ mm: Double) -> String { "\(Int(mm.rounded()))MM" }
    static func bias(_ ev: Double) -> String {
        let r = (ev * 3).rounded() / 3     // cameras step in thirds
        if abs(r) < 0.05 { return "±0" }
        return String(format: "%@%.1f", r > 0 ? "+" : "-", abs(r))
    }

    /// The camera's focus mode and area as the viewfinder would name it: "AF-S", "AF-C", "AF-C WIDE", "MF". nil when the
    /// file doesn't say.
    static func focusMode(_ c: FocusContext?) -> String? {
        guard let c else { return nil }
        if c.manual { return "MF" }
        guard c.known else { return nil }
        var s = c.continuous ? "AF-C" : "AF-S"
        switch c.areaMode { case 1?: s += " ZONE"; case 2?: s += " WIDE"; default: break }
        if c.faces > 0 { s += " FACE" }
        return s
    }

    /// The three values in the middle of the readout, in the order of a camera's: shutter, aperture, ISO.
    static func exposure(_ d: ShotData) -> [String] {
        [d.shutter.map(shutter), d.aperture.map(aperture), d.iso.map(iso)].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// Where the exposure compensation marker sits on the scale of -3...+3 EV in thirds: 0...18, nil outside the scale.
    static func biasTick(_ ev: Double) -> Int? {
        let t = Int((ev * 3).rounded()) + 9
        return (0...18).contains(t) ? t : nil
    }
}

// MARK: - Shooting details

enum ExifFormat {
    static func shutter(_ seconds: Double) -> String {
        guard seconds > 0 else { return "—" }
        if seconds >= 1 { return seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds) }
        return "1/\(Int((1 / seconds).rounded())) s"
    }
    static func aperture(_ f: Double) -> String {
        f == f.rounded() ? "ƒ/\(Int(f))" : String(format: "ƒ/%.1f", f)
    }
    static func focal(_ mm: Double, equivalent: Double?) -> String {
        let base = mm == mm.rounded() ? "\(Int(mm)) mm" : String(format: "%.1f mm", mm)
        guard let e = equivalent, e > 0, abs(e - mm) >= 1 else { return base }
        return "\(base) (\(Int(e.rounded())) mm equiv.)"
    }
    static func bias(_ ev: Double) -> String {
        if abs(ev) < 0.01 { return "0 EV" }
        return String(format: "%@%.1f EV", ev > 0 ? "+" : "−", abs(ev)).replacingOccurrences(of: ".0 EV", with: " EV")
    }
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
