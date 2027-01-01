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
import ImageIO

enum FileKinds {
    /// The half that previews are made from.
    static let preview: Set<String> = ["jpg", "jpeg", "hif", "heif", "heic"]
    /// Keep in step with DEFAULT_EXTENSIONS in fuji_import.py (its RAW formats).
    static let raw: Set<String> = ["raf", "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "arq", "srf", "sr2", "orf", "ori",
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
    /// Where the importer keeps its list of waiting uploads, for a check made just before a file is touched.
    var importerDirectory: URL { importerHome }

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
        KeptDates.shared.reconcile(folder: folder, fileManager: fileManager)   // a rewritten photo keeps its date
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

    /// Fuji Keep itself rewrote these photos' tags, so their size changed (the date is kept): their marks are theirs
    /// still. Moves each mark's saved signature (and the ones ⌘Z would restore) to the files as they are now.
    func adoptEdited(_ ids: [String], fileManager: FileManager = .default) {
        KeptDates.shared.reconcile(folder: folder, fileManager: fileManager)
        guard let fresh = try? scanFolder(folder, fileManager: fileManager) else { return }
        let now = Dictionary(fresh.map { ($0.id, $0.signature) }, uniquingKeysWith: { a, _ in a })
        var moved: [String: String] = [:]      // old signature -> new
        for id in ids {
            guard let old = photo(id)?.signature, let new = now[id], old != new else { continue }
            moved[old] = new
            if signatures[id] == old { signatures[id] = new }
        }
        guard !moved.isEmpty else { return }
        func fix(_ s: String?) -> String? { s.flatMap { moved[$0] } ?? s }
        undoStack = undoStack.map { step in
            switch step {
            case let .mark(id, old, sig): return .mark(id: id, old: old, oldSignature: fix(sig))
            case let .marks(list): return .marks(list.map { ($0.id, $0.old, fix($0.oldSignature)) })
            case let .trash(files, photos, marks, sigs): return .trash(moved: files, photos: photos, marks: marks, signatures: sigs.mapValues { fix($0) ?? $0 })
            }
        }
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
/// What K (and ⇧K) keep of a RAW+JPEG pair: both files, or only one of them. A photo with a single file is
/// always just kept, whatever this says.
enum KeepKind: String, CaseIterable, Identifiable {
    case both, jpeg, raw
    static let key = "keepKind"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .both: return "JPEG and RAW (default)"
        case .jpeg: return "JPEG only"
        case .raw: return "RAW only"
        }
    }
    var mark: Mark {
        switch self {
        case .both: return .pick
        case .jpeg: return .jpegOnly
        case .raw: return .rawOnly
        }
    }
    /// The mark K gives `p`: the chosen one where the photo has both files, else a plain keep.
    func mark(for p: Photo) -> Mark { p.hasPair ? mark : .pick }
}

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

    /// The files a drag out of the grid carries: one per selected entry, in grid order. A pair gives its JPEG (what
    /// other apps open), or its RAW with `preferRaw`; a lone RAW gives the RAW. A closed stack is one thing and gives
    /// all its frames, as dragging a stack out of Photos does (open it to take one frame). Plain file references:
    /// nothing is moved or changed.
    static func dragFiles(selected: Set<String>, entries: [Stacks.Entry], preferRaw: Bool = false,
                          photo: (String) -> Photo?) -> [URL] {
        var out: [URL] = []
        for e in entries where e.photos.contains(where: selected.contains) {
            for id in e.photos {
                guard let p = photo(id) else { continue }
                if let u = preferRaw ? (p.raw ?? p.jpeg) : (p.jpeg ?? p.raw) { out.append(u) }
            }
        }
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

    /// `as` is what the kept frame becomes: Keep Both (⇧K), or only its JPEG (⇧J) or only its RAW (⇧R).
    static func keepOne(_ keep: String, in frames: [String], marks: [String: Mark], toEdit: Set<String> = [],
                        as keepMark: Mark = .pick) -> KeepOne {
        var r = KeepOne()
        if marks[keep] != keepMark { r.changes.append(Plan.Change(id: keep, mark: keepMark)) }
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
    /// `loneAs`: what a photo that can't take the mark gets instead of being left out (K with "JPEG only" chosen
    /// gives a lone file a plain keep).
    static func plan(_ mark: Mark?, photos: [Photo], marks: [String: Mark], loneAs: Mark? = nil) -> Plan {
        var plan = Plan()
        guard let m = mark else {
            plan.changes = photos.filter { marks[$0.id] != nil }.map { Plan.Change(id: $0.id, mark: nil) }
            return plan
        }
        let targets: [(photo: Photo, mark: Mark)] = photos.compactMap { p in
            if Session.valid(m, for: p) { return (p, m) }
            if let l = loneAs, Session.valid(l, for: p) { return (p, l) }
            return nil
        }
        let covered = Set(targets.map { $0.photo.id })
        plan.skipped = photos.filter { !covered.contains($0.id) }.map(\.id)
        if !targets.isEmpty, targets.allSatisfy({ marks[$0.photo.id] == $0.mark }) {
            plan.clears = true
            plan.changes = targets.map { Plan.Change(id: $0.photo.id, mark: nil) }
        } else {
            plan.changes = targets.filter { marks[$0.photo.id] != $0.mark }.map { Plan.Change(id: $0.photo.id, mark: $0.mark) }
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

// MARK: - Turning photos and editing their properties: the JPEG's own tags

/// EXIF Orientation arithmetic. A camera that writes none (the Kodak Charmera) leaves its portraits on their side.
enum Orientation {
    /// The value after `q` clockwise quarter turns of the picture as shown (1 = as stored, 6 = turned right).
    static func turned(_ o: Int, clockwise q: Int) -> Int {
        let right: [Int: Int] = [1: 6, 6: 3, 3: 8, 8: 1, 2: 7, 7: 4, 4: 5, 5: 2]
        var v = (1...8).contains(o) ? o : 1
        var n = ((q % 4) + 4) % 4
        while n > 0 { v = right[v] ?? v; n -= 1 }
        return v
    }

    static func label(_ o: Int) -> String? {
        switch o { case 6: return "Turned right"; case 3: return "Upside down"; case 8: return "Turned left"; default: return nil }
    }

    /// "Kodak Charmera" -> Make "Kodak", Model "Charmera". One word is both.
    static func split(camera: String) -> (make: String, model: String) {
        let words = camera.split(separator: " ", maxSplits: 1).map(String.init)
        return words.count == 2 ? (words[0], words[1]) : (camera, camera)
    }
}

/// The tags Fuji Keep reads and writes in a JPEG: Orientation and the properties of `PhotoProperty`. Missing = not recorded.
struct ExifTags: Equatable {
    var orientation: Int?
    var values: [PhotoProperty: PropertyValue] = [:]

    private func text(_ p: PhotoProperty) -> String? { if case .text(let s)? = values[p] { return s }; return nil }
    var make: String? { text(.make) }
    var model: String? { text(.model) }
    var lens: String? { text(.lens) }
    var hasCamera: Bool { make != nil || model != nil }

    static func read(_ url: URL) -> ExifTags? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        var tags = ExifTags(p)
        // ImageIO leaves out an artist that is the photo's only camera tag, so that one is looked up in the file.
        if tags.values[.artist] == nil, p[kCGImagePropertyTIFFDictionary] == nil,
           let name = (try? JPEGFile(Data(contentsOf: url, options: .alwaysMapped)))?.artist?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            tags.values[.artist] = .text(name)
        }
        return tags
    }

    init(_ p: [CFString: Any]) {
        orientation = (p[kCGImagePropertyOrientation] as? NSNumber)?.intValue
        for q in PhotoProperty.allCases { values[q] = q.read(p) }
    }

    enum WriteError: Error, LocalizedError {
        case unreadable, notWritten(String), checkFailed(String)
        var errorDescription: String? {
            switch self {
            case .unreadable: return "the file can't be read as a JPEG"
            case .notWritten(let why): return "the tags couldn't be written (\(why))"
            case .checkFailed(let why): return "the new file didn't pass its check (\(why)); the original is untouched"
            }
        }
    }

    /// Writes the tags that are given (`remove` takes properties away, the rest stay) into a JPEG, changing those tags
    /// and nothing else in it (see ExifBlock.swift). The new file is built outside the folder, read back and checked (the
    /// tags as asked, every other property the same, and byte for byte the same picture, maker's note and other data),
    /// and only then copied over the photo IN PLACE, with the date it had before (see KeptDates): the original is kept
    /// aside until the result has been read back byte for byte, and put back if anything fails (see WriteRecovery).
    /// Returns the tags the file had before, for undo.
    @discardableResult
    static func write(_ url: URL, orientation: Int? = nil, set: [PhotoProperty: PropertyValue] = [:],
                      remove: Set<PhotoProperty> = []) throws -> ExifTags {
        let fm = FileManager.default
        guard let before = read(url), let old = try? JPEGFile(Data(contentsOf: url)) else { throw WriteError.unreadable }
        let had: ExifBlock?
        do { had = try old.exif() } catch { throw WriteError.unreadable }
        var edits: [ExifEdit] = [], names: [String] = []
        if let o = orientation {
            edits.append(ExifEdit(directory: .main, tag: 0x0112, value: o == 0 ? nil : .short(o)))
            names.append("tiff:Orientation")
        }
        for p in PhotoProperty.allCases where set[p] != nil || remove.contains(p) {
            edits += p.edits(set[p]) { d, tag in had?.directories[d]?.entries.contains { $0.tag == tag } ?? false }
            names += p.xmpNames
        }
        var changed = old
        do { try changed.apply(edits, xmpNames: names) } catch ExifError.full {
            throw WriteError.notWritten("there is no room left for more in this photo's details")
        }
        // The new file is built completely, date included, OUTSIDE the synced folder (a scratch folder on the same disk,
        // the one replaceItemAt is made for), and then swapped in with nothing touched afterwards: a temp file inside
        // the Nextcloud folder is seen and uploaded by the File Provider, and a change after the swap starts a second sync.
        let scratchDir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        let tmp = (scratchDir ?? url.deletingLastPathComponent()).appendingPathComponent(".fuji-keep-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tmp); if let d = scratchDir { try? fm.removeItem(at: d) } }
        try changed.data.write(to: tmp)
        guard let copy = try? JPEGFile(Data(contentsOf: tmp)), copy.keeps(old, except: edits) else {
            throw WriteError.checkFailed("something else in the file changed")
        }
        guard let after = read(tmp) else { throw WriteError.checkFailed("unreadable") }
        let turned = max(1, orientation ?? before.orientation ?? 1)
        guard (after.orientation ?? 1) == turned else { throw WriteError.checkFailed("orientation is \(after.orientation ?? 1), not \(turned)") }
        for p in PhotoProperty.allCases {
            let want = set[p] ?? (remove.contains(p) ? nil : before.values[p]), got = after.values[p]
            guard want.map({ $0.matches(got) }) ?? (got == nil) else {
                throw WriteError.checkFailed("\(p.title.lowercased()) is \(got.map(p.display) ?? "missing"), not \(want.map(p.display) ?? "removed")")
            }
        }
        let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        let new = (try? fm.attributesOfItem(atPath: tmp.path)[.size] as? Int) ?? 0
        guard size > 0, abs(new - size) <= 65_600 else { throw WriteError.checkFailed("file size \(size) became \(new)") }
        let attrs = try fm.attributesOfItem(atPath: url.path)
        // The date the photo had before it was ever rewritten here, not the one it has now (a second turn during the
        // first one's upload finds the edit time already there).
        let kept = KeptDates.shared.date(for: url, size: size, current: attrs[.modificationDate] as? Date)
        if let m = kept { try fm.setAttributes([.modificationDate: m], ofItemAtPath: tmp.path) }
        if let mode = attrs[.posixPermissions] { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: tmp.path) }
        // Written IN PLACE, data and date in one copy (what `cp -p` does), not swapped in: inside the Nextcloud folder a
        // replaced file (mv, replaceItemAt) is stamped with the time of the replacing some seconds later, and so is a
        // date set after the write; a copy over the same file keeps the date it arrives with, and stays one item for
        // Nextcloud. It isn't atomic, so the original waits aside until the result is read back (see WriteRecovery).
        let backup = try WriteRecovery.keep(url, new: tmp)
        do {
            try overwriteInPlace(tmp, url)
            // What is in the photo now must be exactly what was meant to be written: same bytes, not just the same
            // size and a file that opens.
            guard let now = try? Data(contentsOf: url), now == changed.data, read(url) != nil else {
                throw WriteError.checkFailed("it didn't read back right")
            }
        } catch {
            // The copy aside goes only once the photo is verified to be back as it was; if it can't be put back (a full
            // disk, say), the copy and its note stay, and the next start of Fuji Keep tries again.
            guard WriteRecovery.restore(backup, to: url) else {
                throw WriteError.notWritten("\(error.localizedDescription); the original is kept in Fuji Keep's write-recovery folder")
            }
            throw error
        }
        WriteRecovery.finish(backup)
        if let m = kept { KeptDates.shared.record(url, date: m, size: new) }
        return before
    }

    /// Puts back what `write` returned, for the properties that write touched (one the file had none of is taken away
    /// again); anything else in the file stays as it is now.
    static func restore(_ url: URL, to before: ExifTags, touched: Set<PhotoProperty>, turned: Bool) throws {
        // 0: it had no orientation, so none is left behind.
        try write(url, orientation: turned ? before.orientation ?? 0 : nil, set: before.values.filter { touched.contains($0.key) },
                  remove: touched.filter { before.values[$0] == nil })
    }
}

/// Copies the finished file over `dst`, the same file, with its data, mode and dates.
func overwriteInPlace(_ src: URL, _ dst: URL) throws {
    guard copyfile(src.path, dst.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_STAT)) == 0 else {
        throw ExifTags.WriteError.notWritten("the file couldn't be written: \(String(cString: strerror(errno)))")
    }
}

/// A photo is overwritten in place, which a crash or a full disk can stop half way, so its original is copied aside
/// first, with the file that is being written. Both are removed only once the photo is known to be right: the new
/// file whole, or the original put back and checked byte for byte. What is left over after a crash is looked at the
/// next time Fuji Keep starts: a photo that is the new file whole is let go; one that is empty or only the beginning
/// of the new file is put back from its copy; anything else was changed by something else since (a newer version that
/// Nextcloud synced, say), so it is left exactly as it is, and the copy stays.
enum WriteRecovery {
    /// Where the copies and their notes are kept (the app sets it); nil in the tests: a temporary folder, no notes.
    static var dir: URL?
    /// When this launch began. Notes made after it belong to writes of this launch, which are not finished yet.
    static let launched = Date()
    private struct Note: Codable { var path: String, backup: String, new: String, at: Double }

    /// Returns the copy of the original, to give to `restore` or `finish`.
    static func keep(_ url: URL, new: URL, fileManager fm: FileManager = .default) throws -> URL {
        let base = dir ?? fm.temporaryDirectory.appendingPathComponent("fuji-keep-recovery")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let backup = base.appendingPathComponent(id + ".jpg"), copyOfNew = base.appendingPathComponent(id + ".new")
        try fm.copyItem(at: url, to: backup)
        if dir != nil {
            try fm.copyItem(at: new, to: copyOfNew)
            let n = Note(path: url.path, backup: backup.path, new: copyOfNew.path, at: Date().timeIntervalSince1970)
            try JSONEncoder().encode(n).write(to: note(backup), options: .atomic)
        }
        return backup
    }

    static func finish(_ backup: URL, fileManager fm: FileManager = .default) {
        try? fm.removeItem(at: backup)
        try? fm.removeItem(at: backup.deletingPathExtension().appendingPathExtension("new"))
        try? fm.removeItem(at: note(backup))
    }

    /// Puts the copy back over the photo and lets it go only if the photo now holds exactly its bytes.
    @discardableResult
    static func restore(_ backup: URL, to file: URL, fileManager fm: FileManager = .default) -> Bool {
        guard (try? overwriteInPlace(backup, file)) != nil || !fm.fileExists(atPath: file.path) && (try? fm.copyItem(at: backup, to: file)) != nil,
              let now = try? Data(contentsOf: file), let was = try? Data(contentsOf: backup), now == was else { return false }
        finish(backup, fileManager: fm)
        return true
    }

    /// Photos put back from their copy because a write did not finish. Only notes made before this launch began.
    @discardableResult
    static func recover(launched: Date = WriteRecovery.launched, fileManager fm: FileManager = .default) -> [String] {
        guard let base = dir, let names = try? fm.contentsOfDirectory(atPath: base.path) else { return [] }
        var restored: [String] = []
        for n in names where n.hasSuffix(".json") {
            let u = base.appendingPathComponent(n)
            guard let d = try? Data(contentsOf: u), let note = try? JSONDecoder().decode(Note.self, from: d),
                  note.at < launched.timeIntervalSince1970 else { continue }
            let file = URL(fileURLWithPath: note.path), backup = URL(fileURLWithPath: note.backup)
            guard let wanted = try? Data(contentsOf: URL(fileURLWithPath: note.new)), fm.fileExists(atPath: backup.path) else {
                finish(backup, fileManager: fm); continue      // nothing to compare with or to put back
            }
            let now = try? Data(contentsOf: file)
            if let now, now == wanted { finish(backup, fileManager: fm); continue }          // the write had finished
            if now == nil || wanted.starts(with: now!) {                                    // missing, empty or cut off
                if restore(backup, to: file, fileManager: fm) { restored.append(file.lastPathComponent) }
            }
            // else: changed by something else since: left as it is, and the copy stays
        }
        return restored
    }

    private static func note(_ backup: URL) -> URL { backup.deletingPathExtension().appendingPathExtension("json") }
}

/// How many times Fuji Keep rewrote each file's tags, by path: decoded pictures are cached by file, and a turned photo
/// must be decoded again, so the count is part of every cache key.
final class EditGenerations: @unchecked Sendable {
    static let shared = EditGenerations()
    private let lock = NSLock()
    private var byPath: [String: Int] = [:]
    func generation(_ url: URL) -> Int { lock.lock(); defer { lock.unlock() }; return byPath[url.path] ?? 0 }
    func bump(_ url: URL) { lock.lock(); byPath[url.path, default: 0] += 1; lock.unlock() }
    /// True once Fuji Keep has rewritten this file since it was opened.
    func edited(_ url: URL) -> Bool { generation(url) > 0 }
}

/// The modified date each photo Fuji Keep rewrote had before. Fuji Keep sorts by that date, its marks are tied to it,
/// and Nextcloud's Memories shows a photo without a date taken by it. Replacing a file inside the Nextcloud folder
/// can give the new file the time of the edit (on a plain disk the date stays), so the date is put back after the
/// write, and again whenever the folder is read and a rewritten file has a different date than the one kept here.
final class KeptDates: @unchecked Sendable {
    static let shared = KeptDates()
    struct Entry: Codable { var date: Double; var size: Int; var at: Double; var tries: Int? }
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    /// Where the dates are saved between launches; nil keeps them in memory only (the tests).
    var store: URL? {
        didSet {
            lock.lock(); defer { lock.unlock() }
            if let u = store, let d = try? Data(contentsOf: u), let e = try? JSONDecoder().decode([String: Entry].self, from: d) {
                entries.merge(e) { mine, _ in mine }
            }
        }
    }

    /// The date to keep for a file about to be rewritten: the one kept before, if the file is still the one that was
    /// written then (same size), else the date it has now.
    func date(for url: URL, size: Int, current: Date?) -> Date? {
        lock.lock(); defer { lock.unlock() }
        if let e = entries[url.path], e.size == size { return Date(timeIntervalSince1970: e.date) }
        return current
    }

    func record(_ url: URL, date: Date, size: Int) {
        lock.lock()
        entries[url.path] = Entry(date: date.timeIntervalSince1970, size: size, at: Date().timeIntervalSince1970)
        let cutoff = Date().timeIntervalSince1970 - 30 * 86_400
        entries = entries.filter { $0.value.at > cutoff }
        save()
        lock.unlock()
    }

    /// Puts back the kept date on every rewritten file of this folder that has another one now (a second or more off:
    /// a server keeps whole seconds). A file that was changed by anything else since (another size) is let go.
    /// Returns the photos' file names whose date it restored.
    @discardableResult
    func reconcile(folder: URL, fileManager fm: FileManager = .default) -> [String] {
        lock.lock(); defer { lock.unlock() }
        var restored: [String] = [], dropped: [String] = []
        for (path, e) in entries where URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL {
            guard let a = try? fm.attributesOfItem(atPath: path), let size = a[.size] as? Int, size == e.size,
                  let now = a[.modificationDate] as? Date else { dropped.append(path); continue }
            // Twice at most: every restoring is a change for the File Provider to sync, and it may stamp it again.
            // Right after the write the file still has the kept date, which is older than the write: nothing to do. A date
            // that differs from it is put back only if it was stamped at or after our write; an older one was set by
            // someone else since (a repair made outside Fuji Keep, say), so the entry is let go.
            let off = abs(now.timeIntervalSince1970 - e.date) >= 1
            if off, now.timeIntervalSince1970 < e.at - 2 { dropped.append(path); continue }
            if off, (e.tries ?? 0) < 2 {
                entries[path]?.tries = (e.tries ?? 0) + 1
                if (try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: e.date)], ofItemAtPath: path)) != nil {
                    restored.append(URL(fileURLWithPath: path).lastPathComponent)
                }
            }
        }
        for d in dropped { entries[d] = nil }
        if !dropped.isEmpty || !restored.isEmpty { save() }
        return restored
    }

    private func save() {
        guard let u = store else { return }
        try? fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: u, options: .atomic)
    }
    private var fm: FileManager { .default }
}

/// Whether a photo's JPEG may be rewritten now. A file that is still on its way to Nextcloud for the first time is left
/// alone (half an upload, or the importer matching it by checksum). A file Fuji Keep itself rewrote, and that is now
/// uploading that change, may be rewritten again at once: its earlier upload was confirmed, and this is what lets a
/// photo be turned twice, or turned back, straight after the first turn.
func mayRewrite(_ state: CloudState, onThisMac: Bool, importerWaiting: Bool, editedHere: Bool) -> Bool {
    guard onThisMac, !importerWaiting else { return false }
    switch state {
    case .uploaded, .local: return true
    case .uploading, .waiting: return editedHere
    case .missing, .error: return false
    }
}

/// The camera and lens names you have typed, to pick again next time.
struct CameraList {
    let url: URL
    static var standard: CameraList { CameraList(url: AppSupport.dir.appendingPathComponent("cameras.json")) }
    static var lenses: CameraList { CameraList(url: AppSupport.dir.appendingPathComponent("lenses.json")) }
    func load() -> [String] {
        guard let d = try? Data(contentsOf: url), let a = try? JSONDecoder().decode([String].self, from: d) else { return [] }
        return a
    }
    func remember(_ name: String) {
        var all = load()
        all.removeAll { $0 == name }
        all.insert(name, at: 0)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(all.prefix(12))).write(to: url, options: .atomic)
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

    /// The sharpness of one part of the picture: `region` is normalised 0...1 (top-left origin), the face or the
    /// camera's focus area. Frames of a burst are compared where the subject is, so a sharp background can't make a
    /// frame whose subject is soft look sharp. Tiles are smaller (a face is a small part of the frame) and the whole
    /// region counts, with a lower percentile than the whole-frame score. Falls back to the whole frame when the
    /// region is too small to hold a tile.
    static func score(gray: [UInt8], width w: Int, height h: Int, region: CGRect) -> Double {
        let x0 = max(0, Int((region.minX * Double(w)).rounded(.down))), y0 = max(0, Int((region.minY * Double(h)).rounded(.down)))
        let x1 = min(w, Int((region.maxX * Double(w)).rounded(.up))), y1 = min(h, Int((region.maxY * Double(h)).rounded(.up)))
        let rw = x1 - x0, rh = y1 - y0
        guard rw >= 24, rh >= 24, gray.count >= w * h else { return score(gray: gray, width: w, height: h) }
        var crop = [UInt8](repeating: 0, count: rw * rh)
        for y in 0..<rh { for x in 0..<rw { crop[y * rw + x] = gray[(y0 + y) * w + x0 + x] } }
        return score(gray: crop, width: rw, height: rh, tile: 16, percentile: 0.75)
    }

    /// The part of the picture to judge: the face nearest the camera's focus area (the largest face when the camera
    /// recorded none), else the focus area itself grown to a window the size of a head, else nil (whole frame).
    /// Rectangles are normalised, top-left origin.
    static func region(faces: [CGRect], focus: FocusArea?) -> CGRect? {
        func clamp(_ r: CGRect) -> CGRect { r.intersection(CGRect(x: 0, y: 0, width: 1, height: 1)) }
        if !faces.isEmpty {
            let face: CGRect
            if let f = focus {
                face = faces.min { hypot($0.midX - f.center.x, $0.midY - f.center.y) < hypot($1.midX - f.center.x, $1.midY - f.center.y) }!
            } else {
                face = faces.max { $0.width * $0.height < $1.width * $1.height }!
            }
            return clamp(face.insetBy(dx: -face.width * 0.1, dy: -face.height * 0.1))
        }
        guard let f = focus else { return nil }
        let side = max(0.12, (f.size.map { max($0.width, $0.height) } ?? 0) * 2.5)
        return clamp(CGRect(x: f.center.x - side / 2, y: f.center.y - side / 2, width: side, height: side))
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
    /// The scores one burst is judged by. `whole` is every frame's whole-frame score; `subject` the score of the face
    /// or focus area where one was found. A burst is judged on the subject only when every frame has a subject score:
    /// frames of one burst are never compared across the two methods (a face frame's score and another frame's whole
    /// frame score mean different things). Frames of a burst not yet all measured keep their whole-frame score.
    static func effective(whole: [String: Double], subject: [String: Double], bursts: [[String]]) -> [String: Double] {
        var out = whole
        for burst in bursts where burst.count >= 2 && burst.allSatisfy({ subject[$0] != nil && whole[$0] != nil }) {
            for id in burst { out[id] = subject[id] }
        }
        return out
    }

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
        /// Whether `photo` is one of them, without making the array `photos` makes.
        func holds(_ photo: String) -> Bool {
            if case .stack(_, let f, _) = self { return f.contains(photo) }
            return id == photo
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
}

enum FocusPoint {
    /// Fujifilm's maker note "FocusPixel" (tag 0x1031): x, y in the unrotated image. Returns it normalised to 0...1
    /// in the upright image, or nil if it is missing or doesn't fit the image. How ImageIO exposes the tag (name or
    /// number) is a guess, so both are tried.
    static func normalised(makerFuji: [String: Any]?, width: Int, height: Int, orientation: Int) -> CGPoint? {
        guard let d = makerFuji, width > 0, height > 0 else { return nil }
        let raw = d["FocusPixel"] ?? d["4145"] ?? d["0x1031"]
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

    /// Where the camera focused, from what the photo's maker records, read the way it was checked for that maker:
    /// Fujifilm through ImageIO ({ExifAux} AFInfo, else the maker note's FocusPixel), Sony from its own maker note
    /// (SonyFocus, read from `head`, the start of the file, only asked for when the photo is a Sony's). Any other
    /// maker: nil, so nothing is drawn rather than a box read with another maker's meaning. `width`, `height` are
    /// the image's stored (unrotated) pixel size.
    static func area(make: String?, model: String?, exifAux: [String: Any]?, makerFuji: [String: Any]?,
                     width: Int, height: Int, orientation: Int, head: () -> Data?) -> FocusArea? {
        let maker = (make ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)).uppercased()
        if maker.hasPrefix("FUJIFILM") {
            if let a = area(exifAux: exifAux, orientation: orientation) { return a }
            return normalised(makerFuji: makerFuji, width: width, height: height, orientation: orientation)
                .map { FocusArea(center: $0, size: nil) }
        }
        if maker.hasPrefix("SONY"), let data = head() {
            return SonyFocus.area(head: data, orientation: orientation, width: width, height: height)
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

/// Sony's focus point, from its maker note, which ImageIO doesn't decode: tag 0x2027 FocusLocation (stored image
/// width, height, then the focus x, y in pixels) and 0x2037 FocusFrameSize (frame width, height, and a third value
/// that is 0 when the frame is not valid). Checked on eight CC0 ARW samples from raw.pixls.us (ILCE-6400A, ILCE-7M5,
/// ILCE-1M2, ILME-FX2, ZV-E10M2, ZV-1M2, DSC-RX100M7A, DSC-RX1RM3): drawn on each file's preview, the point lands on
/// the subject (a lantern, a window, flowers, a spire). ExifTool notes that the camera writes the image centre when
/// it has no focus location, so an exact centre with no valid frame is treated as not recorded. All samples were
/// landscape, so a rotated photo is left without a box until one has been checked.
enum SonyFocus {
    /// Bytes to read from the start of a file: the samples' maker notes end within the first 8 KB.
    static let headBytes = 256 << 10

    static func area(head: Data, orientation: Int, width: Int = 0, height: Int = 0) -> FocusArea? {
        guard orientation == 1, let t = Tiff(Array(head)), let ifd0 = t.ifd(at: t.first) else { return nil }
        guard (t.string(ifd0[0x010F]) ?? "").uppercased().hasPrefix("SONY") else { return nil }
        let model = t.string(ifd0[0x0110]) ?? ""
        guard let exifAt = t.u32s(ifd0[0x8769])?.first, let exif = t.ifd(at: Int(exifAt)),
              let note = exif[0x927C], note.type == 7 else { return nil }
        var start = note.offset
        if t.ascii(at: start, count: 4) == "SONY" { start += 12 }          // "SONY DSC \0\0\0" header, when present
        guard let maker = t.ifd(at: start) else { return nil }
        // FocusMode: 0 is manual. Not set by most compact (DSC-) models, which always write 0.
        if !model.uppercased().hasPrefix("DSC-"), let mode = t.bytes(maker[0x201B])?.first, mode == 0 { return nil }
        guard let loc = t.u16s(maker[0x2027]), loc.count == 4 else { return nil }
        let (w, h, x, y) = (Double(loc[0]), Double(loc[1]), Double(loc[2]), Double(loc[3]))
        guard w > 0, h > 0, x > 0, y > 0, x < w, y < h else { return nil }
        if width > 0, height > 0, abs(w / h - Double(width) / Double(height)) > 0.02 * w / h { return nil }
        var frame: CGSize?
        if let e = maker[0x2037] {
            var v: [Int]?
            if e.type == 3 { v = t.u16s(e) }
            else if let b = t.bytes(e), b.count >= 6 { v = (0..<3).map { t.u16(b, $0 * 2) } }
            if let v, v.count >= 3, v[2] != 0, v[0] > 0, v[1] > 0, Double(v[0]) <= w, Double(v[1]) <= h {
                frame = CGSize(width: Double(v[0]) / w, height: Double(v[1]) / h)
            }
        }
        if frame == nil, abs(2 * x - w) <= 1, abs(2 * y - h) <= 1 { return nil }   // the centre, written for "unknown"
        return FocusArea(center: CGPoint(x: x / w, y: y / h), size: frame)
    }

    /// The TIFF structure of an ARW, or of a JPEG's Exif segment, read with every offset checked.
    struct Tiff {
        struct Entry { let type: Int, count: Int, offset: Int }
        let b: [UInt8], base: Int, little: Bool, first: Int

        init?(_ bytes: [UInt8]) {
            var start = 0
            if bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 {         // JPEG: find the APP1 Exif segment
                var i = 2
                var found: Int?
                while i + 4 <= bytes.count, bytes[i] == 0xFF {
                    let marker = bytes[i + 1], len = Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
                    if marker == 0xDA || len < 2 { break }
                    if marker == 0xE1, i + 10 <= bytes.count, Array(bytes[(i + 4)..<(i + 10)]) == Array("Exif\0\0".utf8) {
                        found = i + 10
                        break
                    }
                    i += 2 + len
                }
                guard let f = found else { return nil }
                start = f
            }
            guard start + 8 <= bytes.count else { return nil }
            let le: Bool
            if bytes[start] == 0x49, bytes[start + 1] == 0x49 { le = true }
            else if bytes[start] == 0x4D, bytes[start + 1] == 0x4D { le = false }
            else { return nil }
            let v = (0..<4).map { Int(bytes[start + 4 + $0]) }
            b = bytes
            base = start
            little = le
            first = le ? v[0] | v[1] << 8 | v[2] << 16 | v[3] << 24 : v[3] | v[2] << 8 | v[1] << 16 | v[0] << 24
        }

        func u16(_ a: [UInt8], _ o: Int) -> Int {
            little ? Int(a[o]) | Int(a[o + 1]) << 8 : Int(a[o]) << 8 | Int(a[o + 1])
        }
        func u32(_ o: Int) -> Int {
            let v = (0..<4).map { Int(b[o + $0]) }
            return little ? v[0] | v[1] << 8 | v[2] << 16 | v[3] << 24 : v[3] | v[2] << 8 | v[1] << 16 | v[0] << 24
        }
        func ascii(at o: Int, count n: Int) -> String? {
            let s = base + o
            guard o >= 0, n >= 0, s + n <= b.count else { return nil }
            return String(decoding: b[s..<(s + n)], as: UTF8.self)
        }

        /// The entries of the IFD at `offset` (from the TIFF header), by tag; nil if it doesn't fit or looks wrong.
        func ifd(at offset: Int) -> [Int: Entry]? {
            let o = base + offset
            guard offset >= 8, o + 2 <= b.count else { return nil }
            let n = u16(b, o)
            guard n > 0, n < 1000, o + 2 + 12 * n <= b.count else { return nil }
            let sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4]
            var out: [Int: Entry] = [:]
            for i in 0..<n {
                let e = o + 2 + 12 * i
                let tag = u16(b, e), type = u16(b, e + 2), count = u32(e + 4)
                guard let size = sizes[type], count >= 0, count < 1 << 24 else { continue }
                // Values of 4 bytes or less sit in the entry itself; larger ones at an offset from the TIFF header.
                out[tag] = Entry(type: type, count: count, offset: size * count <= 4 ? e + 8 - base : u32(e + 8))
            }
            return out
        }

        func bytes(_ e: Entry?) -> [UInt8]? {
            guard let e, [1, 2, 6, 7].contains(e.type) else { return nil }
            let s = base + e.offset
            guard e.offset >= 0, s + e.count <= b.count else { return nil }
            return Array(b[s..<(s + e.count)])
        }
        func string(_ e: Entry?) -> String? {
            guard let e, e.type == 2, let a = bytes(e) else { return nil }
            return String(decoding: a.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        func u16s(_ e: Entry?) -> [Int]? {
            guard let e, e.type == 3 else { return nil }
            let s = base + e.offset
            guard e.offset >= 0, s + 2 * e.count <= b.count else { return nil }
            return (0..<e.count).map { u16(b, s + 2 * $0) }
        }
        func u32s(_ e: Entry?) -> [Int]? {
            guard let e, e.type == 4 || e.type == 13 else { return nil }
            let s = base + e.offset
            guard e.offset >= 0, s + 4 * e.count <= b.count else { return nil }
            return (0..<e.count).map { u32(s + 4 * $0) }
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
