// Tests for cull/Core.swift. No XCTest (not in the Command Line Tools): build.sh test compiles this with Core.swift.
// Every test works in its own temporary folder; the real Trash and the real importer state are never used.
import CoreGraphics
import Foundation

var failures = 0, passed = 0

func check(_ ok: @autoclosure () -> Bool, _ what: String, file: String = #file, line: Int = #line) {
    if ok() { passed += 1 } else { failures += 1; print("FAIL line \(line): \(what)") }
}

func test(_ name: String, _ body: () throws -> Void) {
    let before = failures
    do { try body() } catch { failures += 1; print("FAIL \(name): threw \(error)") }
    print(failures == before ? "ok   \(name)" : "FAIL \(name)")
}

let fm = FileManager.default
let runRoot = fm.temporaryDirectory.appendingPathComponent("fuji-cull-tests-\(UUID().uuidString)")

func tempDir(_ name: String = "f") -> URL {
    let u = runRoot.appendingPathComponent("\(UUID().uuidString)/\(name)")
    try! fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

@discardableResult
func touch(_ dir: URL, _ name: String, _ content: String = "x", date: Date? = nil) -> URL {
    let u = dir.appendingPathComponent(name)
    try! content.data(using: .utf8)!.write(to: u)
    if let d = date { try! fm.setAttributes([.modificationDate: d], ofItemAtPath: u.path) }
    return u
}

func exists(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }

/// Moves files into a private folder standing in for the Trash.
final class FakeTrash: Trasher {
    let dir = tempDir("Trash")
    var failOn: Set<String> = []
    var failWith: Error = CocoaError(.fileWriteUnknown)
    var forgetful = false        // like a provider that deletes for good: nothing to put back
    func trash(_ url: URL) throws -> URL? {
        if failOn.contains(url.lastPathComponent) { throw failWith }
        let to = dir.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
        try fm.moveItem(at: url, to: to)
        return forgetful ? nil : to
    }
    func restore(_ trashed: URL, to original: URL) throws { try fm.moveItem(at: trashed, to: original) }
}

/// An importer home with the given files waiting for upload.
func importerHome(pending: [String]?, raw: String? = nil) -> URL {
    let h = tempDir("FujiImport")
    if let r = raw { touch(h, "pending.json", r) }
    if let p = pending {
        let batch: [String: Any] = ["id": "c@1", "card": "c", "files": p, "keys": [:], "sizes": [:]]
        let data = try! JSONSerialization.data(withJSONObject: [batch])
        try! data.write(to: h.appendingPathComponent("pending.json"))
    }
    return h
}

func session(_ dir: URL, home: URL? = nil) throws -> Session {
    let s = Session(folder: dir)
    try s.reload(importerHome: home ?? importerHome(pending: nil))
    return s
}

// MARK: - Pairing

test("pairs JPEG and RAF by name, any case") {
    let d = tempDir()
    touch(d, "DSCF0001.JPG"); touch(d, "DSCF0001.RAF")
    touch(d, "dscf0002.jpg"); touch(d, "DSCF0002.raf")
    let ps = try scanFolder(d)
    check(ps.count == 2, "two photos, got \(ps.count)")
    check(ps.allSatisfy(\.hasPair), "both paired")
}

test("lone halves, other files with the same name, non-photos, hidden files and folders") {
    let d = tempDir()
    touch(d, "DSCF0003.JPG"); touch(d, "DSCF0004.RAF")
    touch(d, "DSCF0005.JPG"); touch(d, "DSCF0005.RAF"); touch(d, "DSCF0005.afphoto"); touch(d, "DSCF0005.xmp")
    touch(d, "DSCF0006.MOV"); touch(d, "notes.txt"); touch(d, ".DS_Store"); touch(d, "._DSCF0005.JPG")
    try fm.createDirectory(at: d.appendingPathComponent("DSCF0007.JPG"), withIntermediateDirectories: true)
    let ps = try scanFolder(d)
    check(ps.map(\.stem).sorted() == ["DSCF0003", "DSCF0004", "DSCF0005"], "photos: \(ps.map(\.stem))")
    let p3 = ps.first { $0.stem == "DSCF0003" }!, p4 = ps.first { $0.stem == "DSCF0004" }!
    let p5 = ps.first { $0.stem == "DSCF0005" }!
    check(p3.jpeg != nil && p3.raw == nil, "JPEG only")
    check(p4.raw != nil && p4.jpeg == nil, "RAW only")
    check(Set(p5.others.map(\.lastPathComponent)) == ["DSCF0005.afphoto", "DSCF0005.xmp"], "others kept aside")
    check(p5.members.count == 2, "members are just the pair")
}

test("the importer's name-clash suffix pairs when both halves got the same one") {
    let d = tempDir()
    touch(d, "DSCF0001_20261204-180800.JPG"); touch(d, "DSCF0001_20261204-180800.RAF"); touch(d, "DSCF0001.JPG")
    let ps = try scanFolder(d)
    check(ps.count == 2, "two photos")
    check(ps.first { $0.stem == "DSCF0001_20261204-180800" }?.hasPair == true, "suffixed pair")
}

test("previews come from the JPEG, never the RAW") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.RAF")
    let ps = try scanFolder(d)
    check(ps.first { $0.stem == "A" }?.previewURL?.pathExtension == "JPG", "pair previews the JPEG")
    check(ps.first { $0.stem == "B" }?.previewURL == nil, "RAW-only has no preview")
}

test("listing never reads a file (RAF made unreadable)") {
    let d = tempDir()
    touch(d, "A.JPG"); let raf = touch(d, "A.RAF")
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: raf.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: raf.path) }
    let s = try session(d)
    check(s.photos.first?.hasPair == true, "still paired")
    s.setMark(.reject, for: "a")
    check(s.plan().fileCount == 2, "plan made without reading")
}

test("sorted by time, then name") {
    let d = tempDir()
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    touch(d, "B.JPG", date: t); touch(d, "A.JPG", date: t.addingTimeInterval(5)); touch(d, "C.JPG", date: t)
    let order = try scanFolder(d).map(\.stem)
    check(order == ["B", "C", "A"], "order")
}

// MARK: - Marks

test("keep-one-half needs both halves; pick and delete work on any photo") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "C.RAF")
    let s = try session(d)
    check(s.setMark(.jpegOnly, for: "a"), "pair: JPEG only")
    check(!s.setMark(.jpegOnly, for: "b"), "lone JPEG: refused")
    check(!s.setMark(.rawOnly, for: "c"), "lone RAW: refused")
    check(s.marks["b"] == nil && s.marks["c"] == nil, "nothing set")
    check(s.setMark(.reject, for: "b") && s.setMark(.pick, for: "c"), "delete / pick")
    check(!s.setMark(.pick, for: "zzz"), "unknown photo")
}

test("loupe develops the RAW of a RAW-only photo, and labels a lone file's delete by its file") {
    check(loupeWantsRAW(showRAW: false, hasJPEG: false, hasRAW: true), "RAW-only: develop at once")
    check(!loupeWantsRAW(showRAW: false, hasJPEG: true, hasRAW: true), "pair: JPEG first")
    check(loupeWantsRAW(showRAW: true, hasJPEG: true, hasRAW: true), "pair, Tab: RAW")
    check(!loupeWantsRAW(showRAW: true, hasJPEG: true, hasRAW: false), "no RAW: nothing to develop")
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "C.RAF")
    let s = try session(d)
    check(Mark.reject.label(for: s.photo("a")!) == "Delete both", "pair")
    check(Mark.reject.label(for: s.photo("b")!) == "Delete JPEG", "lone JPEG")
    check(Mark.reject.label(for: s.photo("c")!) == "Delete RAW", "lone RAW")
    check(Mark.pick.label(for: s.photo("b")!) == "Keep", "a lone file is just kept")
}

test("undo says which photo's mark it took back, and nothing for a Trash move") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF")
    let s = try session(d)
    check(s.lastUndoneMarkID == nil, "nothing undone yet")
    s.setMark(.pick, for: "a"); s.setMark(.reject, for: "b")
    _ = s.undo(trasher: FakeTrash())
    check(s.lastUndoneMarkID == "b" && s.marks["b"] == nil && s.marks["a"] == .pick, "last mark first")
    _ = s.undo(trasher: FakeTrash())
    check(s.lastUndoneMarkID == "a" && s.marks["a"] == nil, "then the one before")
}

test("undo a mark") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d)
    s.setMark(.pick, for: "a"); s.setMark(.reject, for: "a")
    s.undo(trasher: FakeTrash())
    check(s.marks["a"] == .pick, "back to pick")
    s.undo(trasher: FakeTrash())
    check(s.marks["a"] == nil, "back to none")
    check(!s.canUndo, "stack empty")
}

// MARK: - Plan and apply

test("plan: delete both, keep JPEG, keep RAW, pick; other files never included") {
    let d = tempDir()
    for n in ["A", "B", "C", "D"] { touch(d, "\(n).JPG"); touch(d, "\(n).RAF") }
    touch(d, "A.afphoto")
    let s = try session(d)
    s.setMark(.reject, for: "a"); s.setMark(.jpegOnly, for: "b"); s.setMark(.rawOnly, for: "c"); s.setMark(.pick, for: "d")
    let files = Dictionary(uniqueKeysWithValues: s.plan().items.map { ($0.photoID, $0.files.map(\.lastPathComponent).sorted()) })
    check(files["a"] == ["A.JPG", "A.RAF"], "delete both: \(files["a"] ?? [])")
    check(files["b"] == ["B.RAF"], "keep JPEG: \(files["b"] ?? [])")
    check(files["c"] == ["C.JPG"], "keep RAW: \(files["c"] ?? [])")
    check(files["d"] == nil, "pick moves nothing")
    check(!s.plan().items.flatMap(\.files).contains { $0.pathExtension == "afphoto" }, "afphoto never planned")
}

test("apply moves only planned files, clears their marks, and undo puts them back") {
    let d = tempDir()
    for n in ["A", "B", "C"] { touch(d, "\(n).JPG", n); touch(d, "\(n).RAF", n + "raw") }
    let aff = touch(d, "A.afphoto")
    let s = try session(d), trash = FakeTrash()
    s.setMark(.reject, for: "a"); s.setMark(.jpegOnly, for: "b"); s.setMark(.pick, for: "c")
    let r = s.apply(s.plan(), trasher: trash)
    check(r.moved.count == 3 && r.failed.isEmpty, "moved 3")
    check(!exists(d.appendingPathComponent("A.JPG")) && !exists(d.appendingPathComponent("A.RAF")), "A gone")
    check(exists(aff), "afphoto stays")
    check(exists(d.appendingPathComponent("B.JPG")) && !exists(d.appendingPathComponent("B.RAF")), "B: JPEG kept")
    check(s.photo("a") == nil, "A no longer listed")
    check(s.photo("b")?.raw == nil && s.photo("b")?.jpeg != nil, "B listed as JPEG only")
    check(s.marks["a"] == nil && s.marks["b"] == nil && s.marks["c"] == .pick, "marks: \(s.marks)")
    let msg = s.undo(trasher: trash)
    check(msg?.hasPrefix("Put back 3 files") == true, "message: \(msg ?? "nil")")
    for n in ["A.JPG", "A.RAF", "B.JPG", "B.RAF"] { check(exists(d.appendingPathComponent(n)), "\(n) back") }
    check((try? String(contentsOf: d.appendingPathComponent("B.RAF"), encoding: .utf8)) == "Braw", "same content")
    check(s.marks["a"] == .reject && s.marks["b"] == .jpegOnly, "marks back")
    check(s.photo("b")?.hasPair == true, "pair back")
}

test("a failure leaves that file and its mark; the rest is moved") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF")
    let s = try session(d), trash = FakeTrash()
    trash.failOn = ["A.RAF"]
    s.setMark(.reject, for: "a"); s.setMark(.reject, for: "b")
    let r = s.apply(s.plan(), trasher: trash)
    check(r.failed.map(\.url.lastPathComponent) == ["A.RAF"], "A.RAF failed")
    check(exists(d.appendingPathComponent("A.RAF")), "A.RAF still there")
    check(s.marks["a"] == .reject, "A still marked")
    check(s.photo("a")?.raw != nil && s.photo("a")?.jpeg == nil, "A listed as RAW only")
    check(s.photo("b") == nil, "B gone")
}

test("macOS refusing permission stops the move; everything keeps its mark, the error keeps its code") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF"); touch(d, "C.JPG"); touch(d, "C.RAF")
    let s = try session(d), trash = FakeTrash()
    trash.failOn = ["B.JPG"]
    let posix = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
    trash.failWith = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                             userInfo: [NSUnderlyingErrorKey: posix])
    s.setMark(.reject, for: "a"); s.setMark(.reject, for: "b"); s.setMark(.rawOnly, for: "c")
    let r = s.apply(s.plan(), trasher: trash)
    check(r.moved.count == 2, "A moved before the refusal: \(r.moved.count)")
    check(r.denied?.file == "B.JPG", "refusal reported: \(String(describing: r.denied))")
    check(r.denied?.detail == "NSCocoaErrorDomain 513 ← NSPOSIXErrorDomain 1", r.denied?.detail ?? "nil")
    check(r.notTried == 2, "B.RAF and C.JPG not tried: \(r.notTried)")
    check(exists(d.appendingPathComponent("B.RAF")) && exists(d.appendingPathComponent("C.JPG")), "files stay")
    check(s.marks["b"] == .reject && s.marks["c"] == .rawOnly && s.marks["a"] == nil, "marks kept: \(s.marks)")
    check(TrashDenial.isPermission(posix) && !TrashDenial.isPermission(CocoaError(.fileWriteUnknown)), "classifier")
}

test("progress counts every file; Stop ends after the photo in hand, what wasn't tried keeps its mark, undo puts back the rest") {
    let d = tempDir()
    for n in ["A", "B", "C", "D"] { touch(d, "\(n).JPG"); touch(d, "\(n).RAF") }
    let s = try session(d), trash = FakeTrash()
    for id in ["a", "b", "c", "d"] { s.setMark(.reject, for: id) }
    var seen: [(Int, Int)] = []
    var told: [String] = []
    let r = s.apply(s.plan(), trasher: trash, progress: { seen.append(($0, $1)) },
                    moved: { told.append($0.original.lastPathComponent) }, stop: { seen.count >= 3 })
    check(r.stopped, "stopped")
    check(r.moved.count == 4, "Stop pressed during B: B's RAW goes with its JPEG: \(r.moved.count)")
    check(told.sorted() == r.moved.map(\.original.lastPathComponent).sorted(), "each moved file told as it went: \(told)")
    check(r.notTried == 4, "four not tried: \(r.notTried)")
    check(seen.map(\.0) == [1, 2, 3, 4] && seen.allSatisfy { $0.1 == 8 }, "progress: \(seen)")
    check(s.marks["a"] == nil && s.marks["b"] == nil && s.marks["c"] == .reject && s.marks["d"] == .reject,
          "A and B done, C and D untouched: \(s.marks)")
    check(exists(d.appendingPathComponent("C.JPG")) && exists(d.appendingPathComponent("D.RAF")), "files stay")
    _ = s.undo(trasher: trash)
    check(["A.JPG", "A.RAF", "B.JPG", "B.RAF"].allSatisfy { exists(d.appendingPathComponent($0)) }, "undo puts back what moved")
    let all = s.apply(s.plan(), trasher: trash)
    check(!all.stopped && all.moved.count == 8, "without Stop everything moves: \(all.moved.count)")
}

test("looking photos up by id follows reloads and moves") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG")
    let s = try session(d)
    check(s.photo("b")?.jpeg != nil && s.photo("zz") == nil, "lookup")
    touch(d, "AA.JPG")
    try s.reload()
    check(s.photo("aa") != nil && s.photo("b") != nil && s.photo("a")?.raw != nil, "after a reload: \(s.photos.map(\.id))")
    s.setMark(.rawOnly, for: "a")
    _ = s.apply(s.plan(), trasher: FakeTrash())
    check(s.photo("a")?.jpeg == nil && s.photo("aa") != nil, "after a move")
}

test("restoring never overwrites a file that took the name") {
    let d = tempDir()
    touch(d, "A.JPG", "old"); touch(d, "A.RAF")
    let s = try session(d), trash = FakeTrash()
    s.setMark(.rawOnly, for: "a")
    _ = s.apply(s.plan(), trasher: trash)
    touch(d, "A.JPG", "new")
    let msg = s.undo(trasher: trash) ?? ""
    check(msg.contains("Not restored: A.JPG"), "reported: \(msg)")
    check((try? String(contentsOf: d.appendingPathComponent("A.JPG"), encoding: .utf8)) == "new", "new file kept")
}

test("a provider that deletes for good: reported on undo, nothing invented") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d), trash = FakeTrash()
    trash.forgetful = true
    s.setMark(.jpegOnly, for: "a")
    _ = s.apply(s.plan(), trasher: trash)
    let msg = s.undo(trasher: trash) ?? ""
    check(msg.contains("0 of 1"), "message: \(msg)")
    check(s.photo("a")?.raw == nil, "listing matches the folder")
}

test("a file removed by someone else since listing is skipped, not an error elsewhere") {
    let d = tempDir()
    touch(d, "A.JPG"); let raf = touch(d, "A.RAF")
    let s = try session(d)
    s.setMark(.reject, for: "a")
    try fm.removeItem(at: raf)
    let r = s.apply(s.plan(), trasher: FakeTrash())
    check(r.failed.count == 1 && r.moved.count == 1, "one moved, one missing")
}

// MARK: - The importer's waiting uploads

test("a photo with any file still uploading is left whole") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF")
    let home = importerHome(pending: [d.appendingPathComponent("A.RAF").path])
    let s = try session(d, home: home)
    s.setMark(.reject, for: "a"); s.setMark(.rawOnly, for: "a")   // RAW only: would move the JPEG, which uploaded
    s.setMark(.reject, for: "b")
    let p = s.plan()
    check(p.items.map(\.photoID) == ["b"], "only B planned")
    check(p.blocked.map(\.photoID) == ["a"], "A blocked")
    check(s.isUploading(s.photo("a")!), "A shown as uploading")
}

test("matched by name, so a different path to the same folder still blocks") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d, home: importerHome(pending: ["/Users/x/Library/CloudStorage/Elsewhere/a.jpg"]))
    s.setMark(.reject, for: "a")
    check(s.plan().items.isEmpty && s.plan().blocked.count == 1, "blocked")
}

test("only what was confirmed is moved") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "B.JPG"); touch(d, "B.RAF"); touch(d, "C.JPG")
    let s = try session(d)
    s.setMark(.reject, for: "a"); s.setMark(.reject, for: "b")
    let confirmed = s.plan()
    touch(d, "A.RAF")                  // arrives while the dialog is open
    s.setMark(.reject, for: "c")       // marked after the dialog: wasn't confirmed
    try s.reload()
    let p = s.plan().limited(to: confirmed)
    check(p.items.map(\.photoID) == ["b"], "only B, unchanged, is moved: \(p.items.map(\.photoID))")
    // A's files changed (a RAF arrived), so its mark, set on the JPEG alone, is cleared and reported.
    check(p.blocked.isEmpty && s.marks["a"] == nil && s.clearedAsChanged == ["A"], "A changed, mark cleared: \(s.marks)")
    _ = s.apply(p, trasher: FakeTrash())
    check(exists(d.appendingPathComponent("A.JPG")) && exists(d.appendingPathComponent("A.RAF")), "A untouched")
    check(exists(d.appendingPathComponent("C.JPG")) && s.marks["c"] == .reject, "C untouched, still marked")
    check(!exists(d.appendingPathComponent("B.JPG")) && !exists(d.appendingPathComponent("B.RAF")), "B moved")
}

test("a confirmed photo that is no longer marked or present is reported, not silently skipped") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF")
    let s = try session(d)
    s.setMark(.reject, for: "a"); s.setMark(.reject, for: "b")
    let confirmed = s.plan()
    s.setMark(nil, for: "a")                              // unmarked while the dialog was open
    let p = s.plan().limited(to: confirmed)
    check(p.items.map(\.photoID) == ["b"] && p.dropped(from: confirmed) == ["a"], "A dropped: \(p.dropped(from: confirmed))")
    check(s.plan().limited(to: confirmed).dropped(from: confirmed).count == 1, "stable")
    check(confirmed.dropped(from: confirmed).isEmpty, "nothing dropped from itself")
}

test("unreadable or unexpected pending.json blocks everything") {
    for raw in ["{not json", "{\"files\": []}", "[{\"nofiles\": 1}]"] {
        let d = tempDir()
        touch(d, "A.JPG"); touch(d, "A.RAF")
        let s = try session(d, home: importerHome(pending: nil, raw: raw))
        s.setMark(.reject, for: "a")
        check(s.plan().items.isEmpty && s.plan().blocked.count == 1, "blocked for \(raw)")
    }
}

test("no pending.json (nothing waiting, or importer not installed) blocks nothing") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d, home: importerHome(pending: nil))
    s.setMark(.reject, for: "a")
    check(s.plan().items.count == 1, "planned")
}

test("reads the importer's destination") {
    let h = tempDir("FujiImport")
    touch(h, "config.json", "{\"destination\": \"~/Pictures/X-T4\"}")
    check(ImporterState.destination(home: h)?.path.hasSuffix("/Pictures/X-T4") == true, "destination expanded")
    check(ImporterState.destination(home: tempDir()) == nil, "none without config")
}

// MARK: - Persistence

test("marks are kept per folder, and dropped when their photo is gone or no longer a pair") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF")
    let store = MarkStore(url: tempDir("store").appendingPathComponent("marks.json"))
    let first = try session(d)
    first.setMark(.pick, for: "a"); first.setMark(.jpegOnly, for: "b")
    try store.save(first.saved, for: d)
    try store.save(["x": StoredMark(mark: .reject, files: "X.JPG:1:1")], for: tempDir("other"))
    check(store.load(for: d) == first.saved && first.saved.count == 2, "round trip")
    try fm.removeItem(at: d.appendingPathComponent("B.RAF"))
    let s = Session(folder: d, saved: store.load(for: d))
    try s.reload(importerHome: importerHome(pending: nil))
    check(s.marks == ["a": .pick], "only valid marks: \(s.marks)")
    check(s.clearedAsChanged.isEmpty, "no longer a pair is not a change of files: \(s.clearedAsChanged)")
}

test("a mark survives a reload when nothing changed") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d)
    s.setMark(.reject, for: "a")
    let again = Session(folder: d, saved: s.saved)
    try again.reload(importerHome: importerHome(pending: nil))
    check(again.marks == ["a": .reject] && again.clearedAsChanged.isEmpty, "kept: \(again.marks)")
}

test("a different photo that takes a marked photo's name doesn't inherit the mark") {
    let d = tempDir()
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    touch(d, "DSCF0001.JPG", "old", date: t); touch(d, "DSCF0001.RAF", "old", date: t)
    touch(d, "DSCF0002.JPG", "two", date: t); touch(d, "DSCF0002.RAF", "two", date: t)
    let s = try session(d)
    s.setMark(.reject, for: "dscf0001"); s.setMark(.pick, for: "dscf0002")
    let saved = s.saved
    // Deleted elsewhere, and a new shot arrives under the same name: same size, a later time.
    for n in ["DSCF0001.JPG", "DSCF0001.RAF"] { try fm.removeItem(at: d.appendingPathComponent(n)) }
    touch(d, "DSCF0001.JPG", "new", date: t.addingTimeInterval(86_400)); touch(d, "DSCF0001.RAF", "new", date: t.addingTimeInterval(86_400))
    let later = Session(folder: d, saved: saved)
    try later.reload(importerHome: importerHome(pending: nil))
    check(later.marks == ["dscf0002": .pick], "only the unchanged photo keeps its mark: \(later.marks)")
    check(later.clearedAsChanged == ["DSCF0001"], "reported: \(later.clearedAsChanged)")
    check(later.plan().items.isEmpty, "nothing to move")
    // Same time, different size (a half replaced by an edited copy) also clears it.
    let s2 = try session(d); s2.setMark(.reject, for: "dscf0001")
    let saved2 = s2.saved
    touch(d, "DSCF0001.JPG", "longer content", date: t.addingTimeInterval(86_400))
    let after = Session(folder: d, saved: saved2)
    try after.reload(importerHome: importerHome(pending: nil))
    check(after.marks["dscf0001"] == nil, "size change clears the mark")
    // While the app is open, too.
    s2.setMark(.reject, for: "dscf0001"); touch(d, "DSCF0001.RAF", "a new RAF")
    try s2.reload(importerHome: importerHome(pending: nil))
    check(s2.marks["dscf0001"] == nil && s2.clearedAsChanged == ["DSCF0001"], "cleared on reload in the open session")
}

test("a half that arrives later (RAW after JPEG) clears a mark set on the JPEG alone") {
    let d = tempDir()
    touch(d, "A.JPG")
    let s = try session(d)
    s.setMark(.reject, for: "a")
    touch(d, "A.RAF")
    try s.reload(importerHome: importerHome(pending: nil))
    check(s.marks.isEmpty, "a delete of the JPEG is not a delete of both: \(s.marks)")
}

test("undoing a mark brings back its signature") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d)
    s.setMark(.reject, for: "a"); s.setMark(.pick, for: "a")
    _ = s.undo(trasher: FakeTrash())
    check(s.saved["a"]?.mark == .reject && s.saved["a"]?.files == s.photo("a")?.signature, "restored: \(s.saved)")
    _ = s.undo(trasher: FakeTrash())
    check(s.saved.isEmpty, "back to no mark")
}

test("after a partial failure what is left keeps its mark across a reload") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF")
    let s = try session(d)
    s.setMark(.reject, for: "a")
    let trash = FakeTrash(); trash.failOn = ["A.RAF"]
    let r = s.apply(s.plan(), trasher: trash)
    check(r.moved.count == 1 && r.failed.count == 1, "one moved, one failed")
    let again = Session(folder: d, saved: s.saved)
    try again.reload(importerHome: importerHome(pending: nil))
    check(again.marks["a"] == .reject, "still marked to try again: \(again.marks)")
}

test("an unreadable or old-format marks file is set aside, never written over") {
    let dir = tempDir("store")
    let url = dir.appendingPathComponent("marks.json")
    for old in ["{not json", "{\"/x\": {\"a\": \"pick\"}}"] {
        try? fm.removeItem(at: url)
        for f in try fm.contentsOfDirectory(atPath: dir.path) { try fm.removeItem(at: dir.appendingPathComponent(f)) }
        touch(dir, "marks.json", old)
        let store = MarkStore(url: url)
        check(store.load(for: URL(fileURLWithPath: "/x")).isEmpty, "nothing loaded from \(old)")
        try store.save(["a": StoredMark(mark: .pick, files: "A.JPG:1:1")], for: URL(fileURLWithPath: "/y"))
        let aside = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("marks-unreadable-") }
        check(aside.count == 1, "set aside: \(aside)")
        check(aside.first.flatMap { try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) } == old, "kept as it was")
        check(store.load(for: URL(fileURLWithPath: "/y")).count == 1, "new file readable")
    }
}

// MARK: - Nextcloud state, the trash log and the dialog

test("a photo is left whole while Nextcloud doesn't have every file, or an upload failed") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF"); touch(d, "C.JPG"); touch(d, "D.JPG")
    let s = try session(d)
    for id in ["a", "b", "c", "d"] { s.setMark(.reject, for: id) }
    let states: [String: CloudState] = ["A.RAF": .uploading, "B.JPG": .error("quota"), "C.JPG": .waiting, "D.JPG": .uploaded,
                                        "A.JPG": .uploaded, "B.RAF": .uploaded]
    let plan = s.plan(cloud: { states[$0.lastPathComponent] })
    check(plan.items.map(\.photoID) == ["d"], "only D: \(plan.items.map(\.photoID))")
    let why = Dictionary(plan.blocked.map { ($0.photoID, $0.reason) }, uniquingKeysWith: { a, _ in a })
    check(why["a"] == "not uploaded to the cloud drive yet" && why["c"] == "not uploaded to the cloud drive yet", "pending: \(why)")
    check(why["b"]?.contains("quota") == true, "error: \(why)")
    check(s.plan(cloud: { _ in .local }).items.count == 4, "outside any cloud folder: allowed")
    check(Session.cloudBlock(nil) == nil && Session.cloudBlock(.missing) == nil, "unknown or gone: left to the other checks")
}

test("the trash log keeps every moved file, across batches") {
    let log = TrashLog(url: tempDir("home").appendingPathComponent("trash-log.jsonl"))
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    try log.append([Trashed(original: URL(fileURLWithPath: "/p/A.JPG"), inTrash: URL(fileURLWithPath: "/T/A.JPG")),
                    Trashed(original: URL(fileURLWithPath: "/p/A.RAF"), inTrash: nil)], date: t)
    try log.append([], date: t)
    try log.append([Trashed(original: URL(fileURLWithPath: "/p/B.JPG"), inTrash: URL(fileURLWithPath: "/T/B.JPG"))], date: t)
    let lines = try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
    check(lines.count == 3, "three lines: \(lines)")
    let first = lines.first.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] }
    check(first?["original"] == "/p/A.JPG" && first?["trash"] == "/T/A.JPG" && first?["time"]?.hasPrefix("2027-01-15") == true,
          "fields: \(String(describing: first))")
    check(lines[1].contains("\"trash\":\"\""), "no place in the Trash recorded as empty")
}

test("the Trash dialog lists the files, a dozen at most") {
    let d = tempDir()
    for i in 1...14 { let n = String(format: "DSCF%04d", i); touch(d, n + ".JPG"); touch(d, n + ".RAF") }
    let s = try session(d)
    s.setMark(.reject, for: "dscf0001"); s.setMark(.jpegOnly, for: "dscf0002")
    check(s.plan().fileList() == "DSCF0001.JPG, DSCF0001.RAF\nDSCF0002.RAF", "two lines: \(s.plan().fileList())")
    for i in 3...14 { s.setMark(.reject, for: String(format: "dscf%04d", i)) }
    let list = s.plan().fileList().split(separator: "\n")
    check(list.count == 13 && list.last == "and 2 more", "capped: \(list.last ?? "")")
}

// MARK: - Sharpness and focus point

func pattern(_ w: Int, _ h: Int, blur: Int) -> [UInt8] {
    var g = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w { g[y * w + x] = ((x / 2 + y / 2) % 2 == 0) ? 230 : 25 } }
    guard blur > 0 else { return g }
    var out = g
    for y in 0..<h { for x in 0..<w {
        var s = 0, n = 0
        for dy in -blur...blur { for dx in -blur...blur {
            let yy = y + dy, xx = x + dx
            if yy >= 0, yy < h, xx >= 0, xx < w { s += Int(g[yy * w + xx]); n += 1 }
        } }
        out[y * w + x] = UInt8(s / n)
    } }
    return out
}

test("sharpness: detail scores higher than its blurred copy, flat scores zero") {
    let sharp = Sharpness.score(gray: pattern(128, 96, blur: 0), width: 128, height: 96)
    let soft = Sharpness.score(gray: pattern(128, 96, blur: 2), width: 128, height: 96)
    let flat = Sharpness.score(gray: [UInt8](repeating: 128, count: 128 * 96), width: 128, height: 96)
    check(sharp > soft * 3, "sharp \(sharp) vs soft \(soft)")
    check(flat == 0, "flat \(flat)")
    check(Sharpness.score(gray: [], width: 0, height: 0) == 0, "empty")
}

test("sharpness: a small sharp subject on a soft background still scores high") {
    var g = pattern(128, 128, blur: 3)
    let detail = pattern(128, 128, blur: 0)
    for y in 40..<88 { for x in 40..<88 { g[y * 128 + x] = detail[y * 128 + x] } }
    let mixed = Sharpness.score(gray: g, width: 128, height: 128)
    let allSoft = Sharpness.score(gray: pattern(128, 128, blur: 3), width: 128, height: 128)
    check(mixed > allSoft * 3, "mixed \(mixed) vs soft \(allSoft)")
}

test("bursts and hints: sharpest and soft frames, only within a burst whose scores are all known") {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func p(_ s: String, _ dt: Double) -> Photo { Photo(id: s.lowercased(), stem: s, jpeg: URL(fileURLWithPath: "/x/\(s).JPG"), raw: nil, date: t.addingTimeInterval(dt)) }
    let ps = [p("A", 0), p("B", 0), p("C", 1), p("D", 10), p("E", 30), p("F", 31)]
    check(Sharpness.bursts(ps) == [["a", "b", "c"], ["d"], ["e", "f"]], "bursts \(Sharpness.bursts(ps))")
    let h = Sharpness.hints(photos: ps, scores: ["a": 100, "b": 40, "c": 80, "d": 5, "e": 50])
    check(h["a"] == .sharpest && h["b"] == .soft && h["c"] == nil, "burst 1: \(h)")
    check(h["d"] == nil, "a lone photo gets no hint")
    check(h["e"] == nil && h["f"] == nil, "incomplete burst gets no hint")
}

test("bursts chain: a long burst stays one, only a pause longer than the gap splits it") {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func p(_ s: String, _ dt: Double) -> Photo { Photo(id: s.lowercased(), stem: s, jpeg: URL(fileURLWithPath: "/x/\(s).JPG"), raw: nil, date: t.addingTimeInterval(dt)) }
    // 12 frames over 22 s, FAT-style 2 s steps with one 4 s pause, then a pause of 5 s.
    var ps = (0..<10).map { p(String(format: "B%02d", $0), Double($0 * 2)) }
    ps += [p("B10", 22), p("B11", 22), p("C", 27)]
    check(Sharpness.bursts(ps, gap: 4) == [ps.dropLast().map(\.id), ["c"]], "default-like gap: one burst + lone")
    check(Sharpness.bursts(ps, gap: 1).count == 12, "gap 1 s splits every 2 s step: \(Sharpness.bursts(ps, gap: 1).count)")
    check(Sharpness.bursts(ps, gap: 5).count == 1, "gap 5 s takes in the 5 s pause too")
    check(Sharpness.bursts(ps.reversed(), gap: 4) == Sharpness.bursts(ps, gap: 4), "order of the list doesn't matter")
}

test("stacks: one entry per burst, cover is the sharpest, every shown photo in exactly one entry") {
    let bursts = [["a"], ["b", "c", "d"], ["e", "f"], ["g"]]
    let shown = ["a", "b", "c", "d", "e", "f", "g"]
    let e = Stacks.entries(shown: shown, bursts: bursts, open: [], scores: [:])
    check(e == [.photo("a"), .stack(cover: "b", frames: ["b", "c", "d"], key: "b"),
                .stack(cover: "e", frames: ["e", "f"], key: "e"), .photo("g")], "closed: \(e)")
    check(e.flatMap(\.photos) == shown, "nothing lost or doubled")
    // Cover moves to the sharpest only when every frame is measured.
    let partial = Stacks.entries(shown: shown, bursts: bursts, open: [], scores: ["c": 9, "b": 3])
    check(partial[1].id == "b", "partial scores: first frame")
    let full = Stacks.entries(shown: shown, bursts: bursts, open: [], scores: ["b": 3, "c": 9, "d": 5])
    check(full[1].id == "c" && full[1].photos == ["b", "c", "d"], "measured: sharpest covers \(full[1])")
    // Open: frames in place, numbered.
    let o = Stacks.entries(shown: shown, bursts: bursts, open: ["b"], scores: [:])
    check(o == [.photo("a"), .frame("b", index: 0, count: 3, key: "b"), .frame("c", index: 1, count: 3, key: "b"),
                .frame("d", index: 2, count: 3, key: "b"), .stack(cover: "e", frames: ["e", "f"], key: "e"), .photo("g")],
          "open: \(o)")
    check(o.flatMap(\.photos) == shown, "open: nothing lost")
}

test("newest first: entries turned round, an open stack's frames keep their order") {
    let bursts = [["a"], ["b", "c", "d"], ["e", "f"], ["g"]]
    let shown = ["a", "b", "c", "d", "e", "f", "g"]
    let c = Stacks.newestFirst(Stacks.entries(shown: shown, bursts: bursts, open: [], scores: [:]))
    check(c.map(\.id) == ["g", "e", "b", "a"], "closed: \(c.map(\.id))")
    check(Set(c.flatMap(\.photos)) == Set(shown), "nothing lost")
    let o = Stacks.newestFirst(Stacks.entries(shown: shown, bursts: bursts, open: ["b"], scores: [:]))
    check(o.map(\.id) == ["g", "e", "b", "c", "d", "a"], "open: \(o.map(\.id))")
}

test("stacks under a filter: only shown frames, a lone survivor is a plain photo, the key stays the burst's") {
    let bursts = [["b", "c", "d"], ["e", "f"]]
    let e = Stacks.entries(shown: ["c", "d", "f"], bursts: bursts, open: [], scores: [:])
    check(e == [.stack(cover: "c", frames: ["c", "d"], key: "b"), .photo("f")], "\(e)")
    let o = Stacks.entries(shown: ["c", "d", "f"], bursts: bursts, open: ["b"], scores: [:])
    check(o.map(\.id) == ["c", "d", "f"], "open by burst key")
}

test("grid layout: rows of cols, an open stack on rows of its own, a section per day") {
    let e: [Stacks.Entry] = [.photo("a"), .photo("b"), .photo("c"),
                             .frame("d", index: 0, count: 3, key: "d"), .frame("e", index: 1, count: 3, key: "d"),
                             .frame("f", index: 2, count: 3, key: "d"),
                             .stack(cover: "h", frames: ["g", "h"], key: "g"), .photo("i")]
    let one = GridLayout.sections(e, cols: 2)
    check(one.count == 1 && one[0].day == nil && one[0].count == 9, "one section, 9 photos: \(one.map(\.count))")
    check(one[0].items == [.row([.photo("a"), .photo("b")]), .row([.photo("c")]),
                           .stack(key: "d", rows: [[e[3], e[4]], [e[5]]]),
                           .row([e[6], .photo("i")])], "the open stack breaks the row: \(one[0].items)")
    let rows = GridLayout.rows(one)
    check(rows == [["a", "b"], ["c"], ["d", "e"], ["f"], ["h", "i"]], "rows \(rows)")
    check(rows.flatMap { $0 }.count == e.count, "each entry once")
    check(GridLayout.step(from: "b", rows: rows, by: 1) == "c", "down to a shorter row: its last")
    check(GridLayout.step(from: "c", rows: rows, by: 1) == "d" && GridLayout.step(from: "e", rows: rows, by: 1) == "f", "into and through the stack")
    check(GridLayout.step(from: "a", rows: rows, by: -1) == nil && GridLayout.step(from: "i", rows: rows, by: 1) == nil, "edges")
    check(GridLayout.step(from: "zz", rows: rows, by: 1) == nil, "unknown id")
    // By day: a new section where the day changes; ids stay unique.
    let d1 = Date(timeIntervalSince1970: 0), d2 = Date(timeIntervalSince1970: 86_400)
    let days = GridLayout.sections(e, cols: 4) { ["a", "b", "c"].contains($0.id) ? d1 : d2 }
    check(days.map(\.day) == [d1, d2] && days.map(\.count) == [3, 6], "two days: \(days.map(\.count))")
    check(Set(days.map(\.id)).count == 2, "unique ids")
    check(days[1].items.first == .stack(key: "d", rows: [[e[3], e[4], e[5]]]), "a day starting with an open stack")
    check(GridLayout.sections([], cols: 3).isEmpty, "nothing shown: no sections")
}

test("stacks never hide removal marks: the cover counts the other frames' marks") {
    let marks: [String: Mark] = ["b": .reject, "c": .pick, "d": .jpegOnly, "e": .rawOnly]
    check(Stacks.summary(frames: ["a", "b", "c", "d", "e"], cover: "a", marks: marks) == Stacks.Summary(removing: 3, picks: 1), "others")
    check(Stacks.summary(frames: ["a", "b", "c"], cover: "b", marks: marks) == Stacks.Summary(removing: 0, picks: 1),
          "the cover's own mark is on the cover, not in the count")
    check(Stacks.summary(frames: ["x", "y"], cover: "x", marks: marks) == Stacks.Summary(), "none")
}

test("a mark set while stacked is on one frame only") {
    let dir = tempDir()
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    for i in 0..<4 { touch(dir, "DSCF000\(i).JPG", date: t.addingTimeInterval(Double(i))); touch(dir, "DSCF000\(i).RAF", date: t.addingTimeInterval(Double(i))) }
    let s = Session(folder: dir)
    try s.reload(importerHome: importerHome(pending: nil))
    check(Sharpness.bursts(s.photos).count == 1, "one burst of 4")
    check(s.setMark(.reject, for: "dscf0001"), "marked")
    check(s.marks == ["dscf0001": .reject], "only that frame: \(s.marks)")
    check(s.plan().items.map(\.photoID) == ["dscf0001"], "plan has only that frame: \(s.plan().items.map(\.photoID))")
}

test("focus point: normalised, rotated with the photo, ignored when missing or out of the image") {
    let d: [String: Any] = ["FocusPixel": [NSNumber(value: 1560), NSNumber(value: 1040)]]
    check(FocusPoint.normalised(makerFuji: d, width: 6240, height: 4160, orientation: 1) == CGPoint(x: 0.25, y: 0.25), "upright")
    check(FocusPoint.normalised(makerFuji: d, width: 6240, height: 4160, orientation: 6) == CGPoint(x: 0.75, y: 0.25), "rotated cw")
    check(FocusPoint.normalised(makerFuji: ["4131": "3120 2080"], width: 6240, height: 4160, orientation: 1) == CGPoint(x: 0.5, y: 0.5), "by number, as text")
    check(FocusPoint.normalised(makerFuji: ["FocusPixel": [9000, 10]], width: 6240, height: 4160, orientation: 1) == nil, "outside")
    check(FocusPoint.normalised(makerFuji: [:], width: 6240, height: 4160, orientation: 1) == nil, "missing")
    check(FocusPoint.normalised(makerFuji: nil, width: 6240, height: 4160, orientation: 1) == nil, "no maker note")
}

test("focus area from ImageIO's {ExifAux} AFInfo, as read from a real X-T4 RAF") {
    // Verbatim from DSCF0266.RAF (raw.pixls.us, CC0): NSNumbers, then the string "f", repeated.
    let n = { (d: Double) in NSNumber(value: d) }
    let aux: [String: Any] = ["AFInfo": [n(0.5450634), n(0.475034), n(0.04981884), n(0.04993207), "f",
                                         n(0.5450634), n(0.475034), n(0.04981884), n(0.04993207), "f"] as [Any],
                              "FocusMode": 1, "LensModel": "XF16-55mmF2.8 R LM WR"]
    let near = { (a: CGPoint, x: Double, y: Double) in abs(a.x - x) < 0.0001 && abs(a.y - y) < 0.0001 }
    let up = FocusPoint.area(exifAux: aux, orientation: 1)
    check(up.map { near($0.center, 0.5699728, 0.50000) } == true, "upright centre: \(String(describing: up))")
    check(up?.size.map { abs($0.width - 0.04981884) < 1e-6 && abs($0.height - 0.04993207) < 1e-6 } == true, "size")
    let cw = FocusPoint.area(exifAux: aux, orientation: 6)
    check(cw.map { near($0.center, 1 - 0.5000, 0.5699728) } == true, "rotated cw: \(String(describing: cw))")
    check(cw?.size.map { abs($0.width - 0.04993207) < 1e-6 } == true, "rotated size swaps")
    check(FocusPoint.area(exifAux: ["AFInfo": ["0.2", "0.3", "0.1", "0.1", "t"]], orientation: 1)?.center == CGPoint(x: 0.25, y: 0.35),
          "numbers as text")
    check(FocusPoint.area(exifAux: ["AFInfo": [n(0.98), n(0.5), n(0.05), n(0.05), "f"]], orientation: 1) == nil, "outside")
    check(FocusPoint.area(exifAux: ["AFInfo": [n(0.5), n(0.5)]], orientation: 1) == nil, "too short")
    check(FocusPoint.area(exifAux: ["LensModel": "x"], orientation: 1) == nil, "missing")
    check(FocusPoint.area(exifAux: nil, orientation: 1) == nil, "no ExifAux")
    // As the X-T4 writes it in its own JPEGs: strings, a fixed 0.05 size. The centre AF point (corner 0.475 + half
    // of 0.05) lands on 0.5, which is what makes the corner + size reading right.
    let centre = FocusPoint.area(exifAux: ["AFInfo": ["0.4751603", "0.4747596", "0.05", "0.05", "f"]], orientation: 1)
    check(centre.map { near($0.center, 0.5001603, 0.4997596) } == true, "camera JPEG, centre point: \(String(describing: centre))")
    let portrait = FocusPoint.area(exifAux: ["AFInfo": ["0.6847757", "0.3699519", "0.05", "0.05", "f"]], orientation: 8)
    check(portrait.map { near($0.center, 0.3949519, 1 - 0.7097757) } == true, "camera JPEG, portrait: \(String(describing: portrait))")
}

/// A JPEG that holds only an Exif block with a Fujifilm maker note carrying the given tags (type 3 or 4, inline values).
func fujiJPEG(_ tags: [(tag: Int, type: Int, value: Int)]) -> Data {
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16) }
    func be16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    // Maker note: "FUJIFILM", IFD offset 12, then the entries (little endian, offsets from the note's start).
    var note = Array("FUJIFILM".utf8) + le32(12) + le16(tags.count)
    for t in tags { note += le16(t.tag) + le16(t.type) + le32(1) + le32(t.value) }
    note += le32(0)
    // TIFF (big endian "MM"): IFD0 at 8 with the Exif pointer, the Exif IFD at 26 with the maker note.
    func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v & 0xFFFF) }
    var tiff: [UInt8] = [0x4D, 0x4D, 0, 0x2A] + be32(8)
    tiff += be16(1) + be16(0x8769) + be16(4) + be32(1) + be32(26) + be32(0)
    tiff += be16(1) + be16(0x927C) + be16(7) + be32(note.count) + be32(44) + be32(0)
    tiff += note
    let body: [UInt8] = Array("Exif".utf8) + [0, 0] + tiff
    return Data([0xFF, 0xD8, 0xFF, 0xE1] + be16(body.count + 2) + body + [0xFF, 0xD9])
}

test("focus trust: read from the Fujifilm maker note, never claiming more than the camera recorded") {
    func trust(_ tags: [(tag: Int, type: Int, value: Int)]) -> FocusTrust? { FujiMakerNote.context(from: fujiJPEG(tags))?.trust }
    check(trust([(0x1021, 3, 0), (0x102D, 4, 0x001)]) == .exact, "AF-S single point")
    check(trust([(0x1021, 3, 0), (0x102D, 4, 0x002)]) == .approximate, "AF-C")
    check(trust([(0x1021, 3, 0), (0x102D, 4, 0x101)]) == .approximate, "zone")
    check(trust([(0x1021, 3, 0), (0x102D, 4, 0x201)]) == .approximate, "wide/tracking")
    check(trust([(0x1021, 3, 0), (0x102D, 4, 0x001), (0x4100, 3, 1)]) == .approximate, "a face detected")
    check(trust([(0x1021, 3, 1), (0x102D, 4, 0x000)]) == .manual, "manual focus")
    check(trust([(0x102D, 4, 0x000)]) == .manual, "manual by the settings alone")
    check(trust([(0x1000, 3, 5)]) == .unknown, "no focus tags")
    check(FujiMakerNote.context(from: Data([0xFF, 0xD8, 0xFF, 0xD9])) == nil, "no Exif")
    check(FujiMakerNote.context(from: Data()) == nil, "empty")
    check(FujiMakerNote.context(from: Data(fujiJPEG([(0x1021, 3, 0)]).prefix(60))) == nil, "cut short")
    let c = FujiMakerNote.context(from: fujiJPEG([(0x1021, 3, 0), (0x102D, 4, 0x201)]))
    check(c?.summary == "AF-S, wide/tracking", "summary: \(String(describing: c?.summary))")
    check(FocusArea(center: .zero, size: nil, context: nil).trust == .unknown, "no context")
}

// MARK: - Sync summary and formatting

test("sync summary: text and worst state") {
    check(SyncSummary([]).text == "No photos", "empty")
    check(SyncSummary([.local, .local]).text == "Not in a cloud drive", "local")
    check(SyncSummary([.uploaded, .uploaded]).text == "Nextcloud: all uploaded", "all up")
    check(SyncSummary([.uploaded, .uploading, .waiting]).text == "Nextcloud: uploading 2 of 3", "pending")
    let e = SyncSummary([.uploaded, .uploading, .error("quota")])
    check(e.text == "Nextcloud: 1 upload error" && e.firstError == "quota", "error wins")
    check(SyncSummary([.uploaded, .missing]).total == 1, "missing not counted")
    check(SyncSummary.worst([.uploaded, .waiting]) == .waiting, "pending over uploaded")
    check(SyncSummary.worst([.uploading, .error("x")]) == .error("x"), "error over pending")
    check(SyncSummary.worst([]) == nil, "none")
    check(SyncSummary([.uploaded]).symbol == "checkmark.icloud" && SyncSummary([.uploaded]).short == "Uploaded", "up symbol")
    check(SyncSummary([.uploaded, .waiting]).symbol == "icloud.and.arrow.up"
          && SyncSummary([.uploaded, .waiting]).short == "1 of 2 uploaded · 50%", "pending: done, total and percent")
    let big = SyncSummary(Array(repeating: .uploaded, count: 411) + Array(repeating: .uploading, count: 794))
    check(big.percent == 34 && big.short.hasSuffix("uploaded · 34%"), "411 of 1205: \(big.short)")
    check(SyncSummary(Array(repeating: .uploaded, count: 999) + [.waiting]).percent == 99, "never 100% while one is pending")
    check(SyncSummary([.local, .uploaded, .waiting]).short == "1 of 2 uploaded · 50%", "local files aren't counted")
    check(SyncSummary([.uploaded, .uploaded, .uploaded, .waiting]).progress == 0.75, "progress: 3 of 4 up")
    check(SyncSummary([.uploaded]).progress == nil && SyncSummary([.waiting, .error("x")]).progress == nil, "no progress when done or failing")
    check(SyncSummary([.error("quota")]).symbol == "exclamationmark.icloud", "error symbol")
    check(SyncSummary([.local]).symbol == "icloud.slash" && SyncSummary([]).symbol == nil, "local, none")
}

test("shooting details are written as photographers read them") {
    check(ExifFormat.shutter(1.0 / 250) == "1/250 s", ExifFormat.shutter(1.0 / 250))
    check(ExifFormat.shutter(2) == "2 s" && ExifFormat.shutter(1.5) == "1.5 s", "long")
    check(ExifFormat.aperture(2.8) == "ƒ/2.8" && ExifFormat.aperture(8) == "ƒ/8", "aperture")
    check(ExifFormat.focal(23, equivalent: 35) == "23 mm (35 mm equiv.)", ExifFormat.focal(23, equivalent: 35))
    check(ExifFormat.focal(50, equivalent: nil) == "50 mm", "no equiv")
    check(ExifFormat.bias(0) == "0 EV" && ExifFormat.bias(-0.7) == "−0.7 EV" && ExifFormat.bias(1) == "+1 EV",
          "\(ExifFormat.bias(-0.7)) \(ExifFormat.bias(1))")
}

test("sharpest spot: the fallback for cameras that don't record a focus point") {
    var g = pattern(192, 128, blur: 3)
    let detail = pattern(192, 128, blur: 0)
    for y in 70..<118 { for x in 130..<178 { g[y * 192 + x] = detail[y * 192 + x] } }   // sharp bottom right
    let spot = Sharpness.sharpestSpot(gray: g, width: 192, height: 128, tile: 32)
    check(spot.map { $0.x > 0.6 && $0.y > 0.5 } == true, "found bottom right: \(String(describing: spot))")
    check(Sharpness.sharpestSpot(gray: [UInt8](repeating: 90, count: 64 * 64), width: 64, height: 64) == nil, "flat: none")
}

test("new and sorted photos: first-time baseline, progress, end of a pass, saved per folder") {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    func p(_ s: String, _ dt: Double) -> Photo { Photo(id: s.lowercased(), stem: s, jpeg: URL(fileURLWithPath: "/x/\(s).JPG"), raw: nil, date: t0.addingTimeInterval(dt)) }
    let photos = [p("A", 0), p("B", 10), p("C", 20), p("D", 30), p("E", 40)]
    // Nothing known: everything is new.
    check(Review.baseline(photos: photos, marks: [:], lastMove: nil).isEmpty, "no marks, no moves: all new")
    // Up to the newest marked photo, or the last move, whichever is later.
    check(Review.baseline(photos: photos, marks: ["b": .reject], lastMove: nil) == ["a", "b"], "up to the last mark")
    check(Review.baseline(photos: photos, marks: ["b": .reject], lastMove: t0.addingTimeInterval(25)) == ["a", "b", "c"], "up to the last move")
    // Progress counts new photos decided on: marked, or on To Edit. Looking at one is not a decision.
    var st = ReviewState(sorted: ["a", "b"], toEdit: ["d"])
    let pr = Review.progress(photos: photos.map(\.id), state: st, marks: ["e": .pick, "a": .reject])
    check(pr.done == 2 && pr.total == 3, "e marked, d on To Edit, c only looked at: \(pr)")
    // End of a pass: marked and To Edit photos join the sorted; gone photos are forgotten; undecided stay new.
    st = Review.finish(st, photos: ["a", "c", "d", "e"], marked: ["e", "b"])
    check(st.sorted == ["a", "d", "e"], "finished: \(st.sorted.sorted())")
    // Saved per folder, nil when never saved.
    let dir = tempDir("review")
    let store = ReviewStore(url: dir.appendingPathComponent("sorted.json"))
    let f1 = URL(fileURLWithPath: "/photos/one"), f2 = URL(fileURLWithPath: "/photos/two")
    check(store.load(for: f1) == nil, "never saved")
    try store.save(st, for: f1)
    try store.save(ReviewState(sorted: ["z"], toEdit: ["y"]), for: f2)
    check(store.load(for: f1) == st && store.load(for: f2)?.toEdit == ["y"], "both folders kept")
}

test("the last move to the Trash from a folder, from the trash log") {
    let dir = tempDir("log")
    let log = TrashLog(url: dir.appendingPathComponent("trash-log.jsonl"))
    let folder = URL(fileURLWithPath: "/photos/one")
    check(Review.lastMove(in: log, folder: folder) == nil, "no log")
    let t1 = Date(timeIntervalSince1970: 1_700_000_000), t2 = t1.addingTimeInterval(3600)
    try log.append([Trashed(original: folder.appendingPathComponent("A.JPG"), inTrash: nil)], date: t1)
    try log.append([Trashed(original: URL(fileURLWithPath: "/photos/other/B.JPG"), inTrash: nil)], date: t2)
    try log.append([Trashed(original: URL(fileURLWithPath: "/photos/one-more/C.JPG"), inTrash: nil)], date: t2)
    check(Review.lastMove(in: log, folder: folder) == t1, "only this folder's files: \(String(describing: Review.lastMove(in: log, folder: folder)))")
}

test("photos to edit: kept with the sorted state, edited once an edit file sits next to them") {
    var p = Photo(id: "dscf1", stem: "DSCF1", jpeg: URL(fileURLWithPath: "/x/DSCF1.JPG"), raw: nil, date: Date())
    check(!Review.isEdited(p), "nothing next to it")
    p.others = [URL(fileURLWithPath: "/x/DSCF1.xmp")]
    check(!Review.isEdited(p), "a sidecar isn't an edit")
    p.others.append(URL(fileURLWithPath: "/x/DSCF1.afphoto"))
    check(Review.isEdited(p), "Affinity document")
    // A file saved before the edit list existed still reads.
    let old = try JSONDecoder().decode(ReviewState.self, from: Data(#"{"sorted":["a"],"seen":["b"]}"#.utf8))
    check(old.sorted == ["a"] && old.toEdit.isEmpty, "older file, its list of looked-at photos ignored")
    let st = Review.finish(ReviewState(sorted: [], toEdit: ["a", "b"]), photos: ["a", "b"], marked: [])
    check(st.toEdit == ["a", "b"], "the end of a pass keeps the photos to edit")
}

test("a damaged sorted.json keeps what still reads, is copied aside, and the end of a pass drops gone To Edit photos") {
    let dir = tempDir("damaged")
    let url = dir.appendingPathComponent("sorted.json")
    try Data(#"{"/photos/one":{"sorted":["a"],"toEdit":["b"]},"/photos/two":{"sorted":42}}"#.utf8).write(to: url)
    let store = ReviewStore(url: url)
    let one = store.load(for: URL(fileURLWithPath: "/photos/one"))
    check(one?.sorted == ["a"] && one?.toEdit == ["b"], "the folder that reads is kept: \(String(describing: one))")
    check(store.load(for: URL(fileURLWithPath: "/photos/two")) == nil, "the damaged one starts over")
    let aside = (try? fm.contentsOfDirectory(atPath: dir.path))?.filter { $0.hasPrefix("sorted.json.damaged-") } ?? []
    check(aside.count == 1, "copied aside before anything is written: \(aside)")
    try Data("not json".utf8).write(to: url)
    check(store.load(for: URL(fileURLWithPath: "/photos/one")) == nil, "unreadable: nothing, not a crash")
    let st = Review.finish(ReviewState(sorted: [], toEdit: ["a", "gone"]), photos: ["a"], marked: [])
    check(st.toEdit == ["a"], "a To Edit photo no longer in the folder is dropped: \(st.toEdit)")
}

// MARK: - Several photos at once

test("marks on a selection are one step: one undo takes the whole batch back, To Edit ids listed") {
    let d = tempDir()
    for n in ["A", "B", "C"] { touch(d, "\(n).JPG"); touch(d, "\(n).RAF") }
    touch(d, "D.JPG")
    let s = try session(d)
    s.setMark(.pick, for: "a")
    let changed = s.setMarks([("a", .reject), ("b", .reject), ("c", .reject), ("d", .reject), ("a", .pick)])
    check(changed == ["a", "b", "c", "d"], "each photo once, in order, the first change wins: \(changed)")
    check(["a", "b", "c", "d"].allSatisfy { s.marks[$0] == .reject }, "all marked")
    _ = s.undo(trasher: FakeTrash())
    check(s.marks["a"] == .pick && s.marks["b"] == nil && s.marks["c"] == nil && s.marks["d"] == nil, "one undo, all back: \(s.marks)")
    check(s.lastUndoneMarkIDs == ["a", "b", "c", "d"] && s.lastUndoneMarkID == nil, "batch ids: \(s.lastUndoneMarkIDs)")
    _ = s.undo(trasher: FakeTrash())
    check(s.marks.isEmpty && s.lastUndoneMarkIDs == ["a"], "then the single mark before it")
    check(!s.canUndo, "nothing left")
}

test("a batch skips what doesn't apply, records no empty step, and moves nothing") {
    let d = tempDir()
    let aj = touch(d, "A.JPG"), ar = touch(d, "A.RAF"), bj = touch(d, "B.JPG"), cr = touch(d, "C.RAF")
    let s = try session(d)
    let changed = s.setMarks([("a", .rawOnly), ("b", .rawOnly), ("c", .jpegOnly), ("gone", .pick)])
    check(changed == ["a"], "keep-one-half only on the pair: \(changed)")
    check(s.marks == ["a": .rawOnly], "\(s.marks)")
    check(s.setMarks([("b", .rawOnly)]).isEmpty, "nothing applies")
    _ = s.undo(trasher: FakeTrash())
    check(s.marks.isEmpty && !s.canUndo, "the empty batch left no step of its own")
    _ = s.setMarks([("a", .reject), ("b", .reject), ("c", .reject)])
    check([aj, ar, bj, cr].allSatisfy(exists), "marking never moves a file")
    check(Set(s.plan().items.map(\.photoID)) == ["a", "b", "c"], "the Trash plan lists every one of them")
}

test("batch marks are saved like single ones and survive a reload") {
    let d = tempDir()
    touch(d, "A.JPG"); touch(d, "A.RAF"); touch(d, "B.JPG"); touch(d, "B.RAF")
    let s = try session(d)
    _ = s.setMarks([("a", .jpegOnly), ("b", .pick)])
    let again = Session(folder: d, saved: s.saved)
    try again.reload(importerHome: importerHome(pending: []))
    check(again.marks == ["a": .jpegOnly, "b": .pick], "\(again.marks)")
}

func ph(_ id: String, jpeg: Bool = true, raw: Bool = true) -> Photo {
    Photo(id: id, stem: id.uppercased(), jpeg: jpeg ? URL(fileURLWithPath: "/x/\(id).JPG") : nil,
          raw: raw ? URL(fileURLWithPath: "/x/\(id).RAF") : nil, date: Date())
}

test("bulk plan: sets the mark on all, clears it when all have it, skips lone files for J and R") {
    let ps = [ph("a"), ph("b"), ph("c", raw: false), ph("d", jpeg: false)]
    var p = Bulk.plan(.rawOnly, photos: ps, marks: ["a": .pick])
    check(p.changes == [.init(id: "a", mark: .rawOnly), .init(id: "b", mark: .rawOnly)] && !p.clears, "\(p.changes)")
    check(p.skipped == ["c", "d"], "lone JPEG and lone RAW are skipped: \(p.skipped)")
    p = Bulk.plan(.rawOnly, photos: ps, marks: ["a": .rawOnly, "b": .rawOnly])
    check(p.clears && p.changes == [.init(id: "a", mark: nil), .init(id: "b", mark: nil)], "same key again clears: \(p.changes)")
    p = Bulk.plan(.reject, photos: ps, marks: ["a": .reject])
    check(p.changes.map(\.id) == ["b", "c", "d"] && p.skipped.isEmpty && !p.clears, "only what changes: \(p.changes)")
    p = Bulk.plan(nil, photos: ps, marks: ["b": .pick, "d": .reject, "z": .pick])
    check(p.changes == [.init(id: "b", mark: nil), .init(id: "d", mark: nil)], "U clears only the selection's marks: \(p.changes)")
    p = Bulk.plan(.jpegOnly, photos: [ph("c", raw: false)], marks: [:])
    check(p.changes.isEmpty && p.skipped == ["c"] && !p.clears, "nothing to do: \(p)")
}

test("bulk selection: a closed stack stands for all its frames; open frames and covers that changed") {
    let entries: [Stacks.Entry] = [.photo("a"), .stack(cover: "c2", frames: ["c1", "c2", "c3"], key: "c1"), .photo("d"),
                                   .frame("e1", index: 0, count: 2, key: "e1"), .frame("e2", index: 1, count: 2, key: "e1")]
    check(Bulk.photos(selected: ["a", "c2"], entries: entries) == ["a", "c1", "c2", "c3"], "stack expands, grid order")
    check(Bulk.photos(selected: ["c1", "e2"], entries: entries) == ["c1", "c2", "c3", "e2"], "an old cover id still finds its stack; an open frame is itself")
    check(Bulk.photos(selected: [], entries: entries).isEmpty, "nothing selected")
    check(Bulk.normalized(["c1", "a", "gone"], entries: entries) == ["c2", "a"], "by entry id as it is now, gone ones dropped")
    let h = Bulk.hidden(selected: ["a", "c2"], entries: entries)
    check(h.frames == 2 && h.stacks == 1, "two frames hidden under one cover: \(h)")
}

test("bulk range: from the anchor to the clicked entry, either way") {
    let ids = ["a", "b", "c", "d", "e"]
    check(Bulk.range(from: "b", to: "d", in: ids) == ["b", "c", "d"], "forward")
    check(Bulk.range(from: "d", to: "a", in: ids) == ["a", "b", "c", "d"], "backward")
    check(Bulk.range(from: "c", to: "c", in: ids) == ["c"], "itself")
    check(Bulk.range(from: "gone", to: "c", in: ids) == ["c"], "anchor no longer shown")
    check(Bulk.range(from: "a", to: "gone", in: ids).isEmpty, "target not shown")
}

test("bulk E: adds what can be edited, removes when all are on it, leaves Delete both out") {
    var r = Bulk.edit(photos: ["a", "b", "c"], marks: ["c": .reject], toEdit: ["a"])
    check(r.add == ["b"] && r.remove.isEmpty && r.skipped == ["c"], "\(r)")
    r = Bulk.edit(photos: ["a", "b", "c"], marks: ["c": .reject], toEdit: ["a", "b"])
    check(r.add.isEmpty && r.remove == ["a", "b"] && r.skipped == ["c"], "\(r)")
    r = Bulk.edit(photos: ["c"], marks: ["c": .reject], toEdit: [])
    check(r.add.isEmpty && r.remove.isEmpty && r.skipped == ["c"], "only a deleted one: nothing")
}

test("To Edit follows a mark the same way for one photo and a batch") {
    check(EditFollow.after(target: .reject, previous: nil, editing: true, auto: false) == (false, false), "delete takes it off")
    check(EditFollow.after(target: .rawOnly, previous: nil, editing: false, auto: false) == (true, true), "RAW only adds it, as R's")
    check(EditFollow.after(target: .rawOnly, previous: nil, editing: true, auto: false) == (true, false), "already yours: stays yours")
    check(EditFollow.after(target: nil, previous: .rawOnly, editing: true, auto: true) == (false, false), "R going takes off what R added")
    check(EditFollow.after(target: nil, previous: .rawOnly, editing: true, auto: false) == (false, false), "clearing the mark takes To Edit off too: it is a flag on a kept photo")
    check(EditFollow.after(target: nil, previous: .pick, editing: true, auto: false) == (false, false), "so does clearing Keep Both")
    check(EditFollow.after(target: .jpegOnly, previous: .pick, editing: true, auto: false) == (true, false), "another keep leaves your To Edit")
    check(EditFollow.after(target: .pick, previous: nil, editing: false, auto: false) == (false, false), "pick: no change")
}

test("keep one of a burst: the frame becomes a pick, the others Delete both, earlier choices stay") {
    let burst = ["a", "b", "c", "d", "e"]
    var r = Bulk.keepOne("c", in: burst, marks: [:])
    check(r.changes == [.init(id: "c", mark: .pick), .init(id: "a", mark: .reject), .init(id: "b", mark: .reject),
                        .init(id: "d", mark: .reject), .init(id: "e", mark: .reject)], "\(r)")
    check(r.removing == ["a", "b", "d", "e"] && r.left.isEmpty, "\(r)")
    r = Bulk.keepOne("c", in: burst, marks: ["a": .pick, "b": .reject, "d": .jpegOnly, "e": .rawOnly, "c": .rawOnly])
    check(r.left == ["a", "d", "e"], "picks and Keep JPEG / RAW stay: \(r)")
    check(r.changes == [.init(id: "c", mark: .pick)] && r.removing == ["b"], "\(r)")
    r = Bulk.keepOne("c", in: burst, marks: [:], toEdit: ["b", "d"])
    check(r.left == ["b", "d"] && r.removing == ["a", "e"], "photos on To Edit stay: \(r)")
    check(r.changes == [.init(id: "c", mark: .pick), .init(id: "a", mark: .reject), .init(id: "e", mark: .reject)], "\(r)")
    r = Bulk.keepOne("c", in: burst, marks: ["c": .pick, "a": .reject, "b": .reject, "d": .reject, "e": .reject])
    check(r.changes.isEmpty && r.removing.count == 4, "nothing left to do: \(r)")
    check(Bulk.keepOne("c", in: ["c"], marks: [:]).changes == [.init(id: "c", mark: .pick)], "a lone frame")
}

test("keep one of a burst is one undo step in a session") {
    let d = tempDir()
    for n in ["A", "B", "C"] { touch(d, "\(n).JPG"); touch(d, "\(n).RAF") }
    let s = try session(d)
    let plan = Bulk.keepOne("b", in: ["a", "b", "c"], marks: s.marks)
    let changed = s.setMarks(plan.changes.map { (id: $0.id, mark: $0.mark) })
    check(changed.count == 3 && s.marks["b"] == .pick && s.marks["a"] == .reject && s.marks["c"] == .reject, "\(s.marks)")
    _ = s.undo(trasher: FakeTrash())
    check(s.marks.isEmpty, "one undo takes all three back: \(s.marks)")
}

test("only Delete both keeps nothing; adopting To Edit photos gives Keep Both, never a Trash mark, no undo step") {
    check(Mark.pick.keeps && Mark.jpegOnly.keeps && Mark.rawOnly.keeps && !Mark.reject.keeps, "keeps")
    let d = tempDir()
    for n in ["A", "B", "C"] { touch(d, "\(n).JPG"); touch(d, "\(n).RAF") }
    let s = try session(d)
    s.setMark(.reject, for: "c")
    let done = s.adoptKeeps(["a", "c", "gone"])
    check(done == ["a"] && s.marks["a"] == .pick && s.marks["c"] == .reject && s.marks["b"] == nil, "only the unmarked one: \(s.marks)")
    _ = s.undo(trasher: FakeTrash())
    check(s.marks["c"] == nil && s.marks["a"] == .pick, "the one undo step is the Delete both, not the adoption: \(s.marks)")
    check(s.saved.values.contains { $0.mark == .pick }, "saved with the others")
    check(!s.plan().items.contains { $0.photoID == "a" }, "Keep Both moves nothing")
}

test("keep keys: a full stop keeps whatever Shift says (AZERTY), only Shift-K and Shift-P keep one frame") {
    check(KeepKey.action(characters: "k", shift: false) == .keep && KeepKey.action(characters: "p", shift: false) == .keep, "K, P keep")
    check(KeepKey.action(characters: "K", shift: true) == .keepOnlyThisFrame && KeepKey.action(characters: "P", shift: true) == .keepOnlyThisFrame, "⇧K, ⇧P")
    check(KeepKey.action(characters: ".", shift: false) == .keep && KeepKey.action(characters: ".", shift: true) == .keep, "a full stop is always a plain keep")
    check(KeepKey.action(characters: "x", shift: false) == nil, "other keys are not this group's")
}

test("status names: a few, then how many more") {
    check(Bulk.names(["A"]) == "A" && Bulk.names(["A", "B"]) == "A and B", "\(Bulk.names(["A", "B"]))")
    check(Bulk.names(["A", "B", "C"]) == "A, B and C", Bulk.names(["A", "B", "C"]))
    check(Bulk.names(["A", "B", "C", "D", "E"]) == "A, B, C and 2 more", Bulk.names(["A", "B", "C", "D", "E"]))
}

test("cloud drives: CloudStorage providers and iCloud Drive count, other folders don't") {
    let h = "/Users/someone"
    check(CloudDrive.root("\(h)/Library/CloudStorage/Nextcloud-cloud.example.org/Photos/2026")
          == "\(h)/Library/CloudStorage/Nextcloud-cloud.example.org", "nextcloud root")
    check(CloudDrive.root("\(h)/Library/Mobile Documents/com~apple~CloudDocs/Photos")
          == "\(h)/Library/Mobile Documents/com~apple~CloudDocs", "icloud root")
    check(CloudDrive.contains("\(h)/Library/Mobile Documents/com~apple~CloudDocs/Photos/"), "trailing slash")
    check(!CloudDrive.contains("\(h)/Pictures/Fuji"), "plain folder")
    check(!CloudDrive.contains("\(h)/Library/CloudStorage"), "the CloudStorage folder itself is no drive")
    check(!CloudDrive.contains("/Volumes/CloudStorage/Photos"), "a folder merely named CloudStorage")
    check(CloudDrive.name("\(h)/Library/CloudStorage/Nextcloud-cloud.example.org/Photos") == "Nextcloud", "nextcloud name")
    check(CloudDrive.name("\(h)/Library/CloudStorage/GoogleDrive-a@b.c/My Drive/P") == "Google Drive", "google name")
    check(CloudDrive.name("\(h)/Library/CloudStorage/Dropbox/P") == "Dropbox", "dropbox name")
    check(CloudDrive.name("\(h)/Library/CloudStorage/OneDrive-Personal/P") == "OneDrive", "onedrive name")
    check(CloudDrive.name("\(h)/Library/Mobile Documents/com~apple~CloudDocs/P") == "iCloud Drive", "icloud name")
    check(CloudDrive.name("\(h)/Pictures") == nil, "no name outside")
}

test("scroll label: day, month or year by how long the library is") {
    let cal = Calendar(identifier: .gregorian)
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 14))!
    func d(_ y: Int, _ m: Int, _ day: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: day))! }
    let en = Locale(identifier: "en_US")
    check(ScrubLabel.grain(from: d(2026, 12, 1), to: d(2026, 12, 14)) == .day, "two weeks: days")
    check(ScrubLabel.grain(from: d(2026, 6, 1), to: d(2026, 12, 14)) == .month, "half a year: months")
    check(ScrubLabel.grain(from: d(2020, 1, 1), to: d(2026, 12, 14)) == .year, "six years: years")
    check(ScrubLabel.text(d(2026, 12, 3), grain: .day, now: now, calendar: cal, locale: en) == "Dec 3", ScrubLabel.text(d(2026, 12, 3), grain: .day, now: now, calendar: cal, locale: en))
    check(ScrubLabel.text(d(2025, 12, 3), grain: .day, now: now, calendar: cal, locale: en) == "Dec 3, 2025", "an older day names its year")
    check(ScrubLabel.text(d(2026, 3, 9), grain: .month, now: now, calendar: cal, locale: en) == "Mar 2026", ScrubLabel.text(d(2026, 3, 9), grain: .month, now: now, calendar: cal, locale: en))
    check(ScrubLabel.text(d(2021, 3, 9), grain: .year, now: now, calendar: cal, locale: en) == "2021", "year")
}

test("scroll index: the date at a share of the way down; headings take a neighbour's date") {
    let cal = Calendar(identifier: .gregorian)
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 14))!
    func d(_ day: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: day))! }
    let en = Locale(identifier: "en_US")
    let idx = ScrubIndex([(40, nil), (100, d(1)), (100, d(1)), (40, nil), (100, d(5)), (100, d(9))])
    check(idx.date(at: 0) == d(1), "top: the heading takes the next row's date")
    check(idx.date(at: 0.5) == d(5), "middle")
    check(idx.date(at: 1) == d(9), "bottom")
    check(idx.date(at: 7) == d(9) && idx.date(at: -3) == d(1), "outside 0...1 stays on the grid")
    check(idx.label(at: 0.5, now: now, calendar: cal, locale: en) == "Dec 5", idx.label(at: 0.5, now: now, calendar: cal, locale: en) ?? "nil")
    check(ScrubIndex([(100, d(2)), (100, d(2))]).label(at: 0.5, now: now, calendar: cal, locale: en) == nil, "one day: nothing to tell apart")
    check(ScrubIndex([]).label(at: 0.5) == nil && ScrubIndex([(10, nil)]).label(at: 0.5) == nil, "no rows or dates")
}

test("scroll thumb: position follows the offset and stays inside the view") {
    check(ScrollThumb.fraction(offset: 0, content: 4000, view: 800) == 0, "top")
    check(ScrollThumb.fraction(offset: 3200, content: 4000, view: 800) == 1, "bottom")
    check(ScrollThumb.fraction(offset: 9999, content: 4000, view: 800) == 1 && ScrollThumb.fraction(offset: -50, content: 4000, view: 800) == 0, "rubber band")
    check(ScrollThumb.fraction(offset: 10, content: 500, view: 800) == 0, "nothing to scroll")
    let top = ScrollThumb.center(offset: 0, content: 4000, view: 800), bottom = ScrollThumb.center(offset: 3200, content: 4000, view: 800)
    check(abs(top - 80) < 0.01 && abs(bottom - 720) < 0.01, "ends: \(top) \(bottom)")
    check(ScrollThumb.center(offset: 0, content: 400_000, view: 800) == 14, "minimum thumb length")
}

test("tone: steps stay in range, round cleanly, and a neutral tone isn't stored") {
    var t = Tone()
    check(t.isNeutral, "starts neutral")
    for _ in 0..<3 { t = t.nudged(.shadows, 1) }
    check(t.shadows == 0.3, "three steps are 0.3, got \(t.shadows)")
    for _ in 0..<30 { t = t.nudged(.shadows, 1) }
    check(t.shadows == 1, "capped at 1")
    check(Tone().nudged(.highlights, 1).isNeutral, "highlights can't go above neutral")
    check(Tone().nudged(.highlights, -1).highlights == -0.1, "highlights pull down")
    check(Tone().nudged(.exposure, -1).exposure == -0.25, "exposure steps a quarter EV")
    check(Tone().nudged(.exposure, -1).nudged(.exposure, 1).isNeutral, "up and down returns to neutral")
    check(Tone().nudged(.exposure, 1).describe(.exposure) == "Exposure +0.25 EV", Tone().nudged(.exposure, 1).describe(.exposure))
    check(Tone.presets.map { $0.name } == ["Night", "Underexposed", "Overexposed", "Backlit"], "four presets")
    for preset in Tone.presets {
        let (name, p) = (preset.name, preset.tone)
        check(!p.isNeutral && p.highlights <= 0, "\(name) is a real fix")
        check(Tone.Adjust.allCases.allSatisfy { Tone.range($0).contains(p.value($0)) }, "\(name) stays in range")
        check(p.presetName == name, "\(name) is recognised")
    }
    check(Tone.presets[0].tone.setting(.shadows, to: 0.3).presetName == nil, "a moved slider leaves the preset")
    check(Tone().setting(.exposure, to: 9).exposure == 2 && Tone().setting(.highlights, to: 0.5).isNeutral, "sliders stay in range")
    check(Tone().setting(.shadows, to: 0.123456).shadows == 0.12, "slider values round to hundredths")
}

/// A made-up picture of grey values for Auto: `n` pixels with the given darkest, middle and lightest values.
func lumaSet(dark: Double, mid: Double, bright: Double, n: Int = 1000) -> [UInt8] {
    (0..<n).map { i in
        let f = Double(i) / Double(n - 1)
        let v = f < 0.5 ? dark + (mid - dark) * f * 2 : mid + (bright - mid) * (f - 0.5) * 2
        return UInt8(min(max(v * 255, 0), 255).rounded())
    }
}

test("tone: auto brightens a dark frame, pulls a bright one down, leaves an even one alone") {
    let even = Tone.auto(luma: lumaSet(dark: 0.12, mid: 0.42, bright: 0.9))
    check(even.isNeutral, "an even frame needs nothing: \(even)")
    let dark = Tone.auto(luma: lumaSet(dark: 0.0, mid: 0.12, bright: 0.5))
    check(dark.exposure > 0.3 && dark.shadows > 0, "a dark frame is brightened and lifted: \(dark)")
    let bright = Tone.auto(luma: lumaSet(dark: 0.5, mid: 0.8, bright: 1.0))
    check(bright.exposure < 0 && bright.highlights < 0, "a bright frame comes down: \(bright)")
    let flat = Tone.auto(luma: lumaSet(dark: 0.35, mid: 0.45, bright: 0.6))
    check(flat.contrast > 0, "a flat frame gets contrast: \(flat)")
    check(Tone.auto(luma: []).isNeutral, "nothing to look at")
    check(Tone.Adjust.allCases.allSatisfy { Tone.range($0).contains(dark.value($0)) }, "inside the sliders' ranges")
}

test("viewfinder: the readout says what a camera's does") {
    check(Viewfinder.shutter(1.0 / 250) == "1/250" && Viewfinder.shutter(2) == "2\"" && Viewfinder.shutter(0.5) == "1/2" && Viewfinder.shutter(1.3) == "1.3\"", "shutter")
    check(Viewfinder.aperture(5.6) == "F5.6" && Viewfinder.aperture(8) == "F8", "aperture")
    check(Viewfinder.iso(400) == "ISO 400" && Viewfinder.focal(23.0) == "23MM" && Viewfinder.focal(15.9) == "16MM", "iso, focal length")
    check(Viewfinder.bias(0) == "±0" && Viewfinder.bias(0.67) == "+0.7" && Viewfinder.bias(-1.33) == "-1.3" && Viewfinder.bias(0.02) == "±0", "bias in thirds")
    check(Viewfinder.biasTick(0) == 9 && Viewfinder.biasTick(-3) == 0 && Viewfinder.biasTick(3) == 18 && Viewfinder.biasTick(4) == nil, "scale position")
    check(Viewfinder.exposure(ShotData(shutter: 0.004, aperture: 5.6, iso: 800)) == ["1/250", "F5.6", "ISO 800"], "order")
    check(Viewfinder.exposure(ShotData(aperture: 2)) == ["F2"] && ShotData().isEmpty, "missing values are left out")
    check(Viewfinder.focusMode(FocusContext()) == "AF-S", "single point")
    check(Viewfinder.focusMode(FocusContext(continuous: true, areaMode: 2)) == "AF-C WIDE", "wide tracking")
    check(Viewfinder.focusMode(FocusContext(manual: true)) == "MF", "manual")
    check(Viewfinder.focusMode(FocusContext(known: false)) == nil && Viewfinder.focusMode(nil) == nil, "unknown says nothing")
}

test("tone store: kept per folder in its own file, never in the marks file") {
    let dir = runRoot.appendingPathComponent("tone-test")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let store = ToneStore(url: dir.appendingPathComponent("tone.json"))
    let a = dir.appendingPathComponent("A"), b = dir.appendingPathComponent("B")
    try store.save(["x": Tone.presets[0].tone], for: a)
    try store.save(["y": Tone().nudged(.exposure, 1)], for: b)
    check(store.load(for: a)["x"] == Tone.presets[0].tone && store.load(for: a)["y"] == nil, "folder A")
    check(store.load(for: b)["y"]?.exposure == 0.25, "folder B")
    try store.save([:], for: a)
    check(store.load(for: a).isEmpty && !store.load(for: b).isEmpty, "clearing A leaves B")
    check(!fm.fileExists(atPath: dir.appendingPathComponent("marks.json").path), "no marks file touched")
    try Data("not json".utf8).write(to: store.url)
    var threw = false
    do { try store.save(["x": Tone.presets[0].tone], for: a) } catch { threw = true }
    check(threw, "a damaged file is not written over")
}

try? fm.removeItem(at: runRoot)
print("\n\(passed) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
