// Tests for cull/Core.swift. No XCTest (not in the Command Line Tools): build.sh test compiles this with Core.swift.
// Every test works in its own temporary folder; the real Trash and the real importer state are never used.
import CoreGraphics
import Foundation
import ImageIO

setvbuf(stdout, nil, _IOLBF, 0)     // so a crash still shows which test it was in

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

// MARK: - A rewritten photo keeps its date, and its marks

func modified(_ url: URL) -> Date? { (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }

test("a second turn during the first one's upload keeps the original date") {
    let dir = tempDir("keptdates")
    let url = dir.appendingPathComponent("PICT0001.JPG")
    makeJPEG(url)
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    try ExifTags.write(url, orientation: 6)
    // The Nextcloud folder gave the file the time of the edit; the next turn comes before anything puts it back.
    try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    try ExifTags.write(url, orientation: 3)
    check(ExifTags.read(url)?.orientation == 3, "turned again")
    check(abs((modified(url) ?? .distantPast).timeIntervalSince(when)) < 1, "date is still the original: \(String(describing: modified(url)))")
}

test("a date the folder changed after the write is put back, and the marks stay") {
    let dir = tempDir("keptdates-marks")
    let url = dir.appendingPathComponent("PICT0002.JPG")
    makeJPEG(url)
    let other = dir.appendingPathComponent("PICT0003.JPG"); makeJPEG(other)
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    try fm.setAttributes([.modificationDate: when.addingTimeInterval(60)], ofItemAtPath: other.path)
    let s = try session(dir)
    s.setMark(.reject, for: "pict0002"); s.setMark(.pick, for: "pict0003")
    try ExifTags.write(url, orientation: 6)
    try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)      // the upload changed it
    s.adoptEdited(["pict0002"])
    check(abs((modified(url) ?? .distantPast).timeIntervalSince(when)) < 1, "adopting put the date back")
    try fm.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)   // and again, later
    try s.reload(importerHome: importerHome(pending: nil))
    check(abs((modified(url) ?? .distantPast).timeIntervalSince(when)) < 1, "reloading put it back")
    check(s.marks["pict0002"] == .reject && s.marks["pict0003"] == .pick, "both marks kept: \(s.marks)")
    check(s.clearedAsChanged.isEmpty, "nothing cleared as changed")
    check(s.photos.first?.id == "pict0002", "still sorted by its original date")
}

test("a file changed by anything else is not given a date back") {
    let dir = tempDir("keptdates-other")
    let url = dir.appendingPathComponent("PICT0004.JPG")
    makeJPEG(url)
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    try ExifTags.write(url, orientation: 6)
    makeJPEG(url, width: 128, height: 64)              // replaced by something else: another size
    let later = Date(timeIntervalSince1970: 1_800_000_000)
    try fm.setAttributes([.modificationDate: later], ofItemAtPath: url.path)
    check(KeptDates.shared.reconcile(folder: dir).isEmpty, "nothing restored")
    check(abs((modified(url) ?? .distantPast).timeIntervalSince(later)) < 1, "its own date left alone")
}

test("a photo is written in place: the same file, its original kept aside until it reads back") {
    let dir = tempDir("inplace")
    let url = dir.appendingPathComponent("PICT0005.JPG")
    makeJPEG(url)
    let id = (try fm.attributesOfItem(atPath: url.path))[.systemFileNumber] as? Int
    try ExifTags.write(url, orientation: 6)
    let idAfter = (try fm.attributesOfItem(atPath: url.path))[.systemFileNumber] as? Int
    let beside = try fm.contentsOfDirectory(atPath: dir.path)
    check(idAfter == id, "same file, not a replacement")
    check(beside == ["PICT0005.JPG"], "nothing left beside it")
    check(ExifTags.read(url)?.orientation == 6, "turned")
}

test("a write stopped half way is put back; a photo changed elsewhere is left alone, with its copy kept") {
    let dir = tempDir("recover"), home = tempDir("recover-home"), scratch = tempDir("recover-new")
    let url = dir.appendingPathComponent("PICT0006.JPG")
    makeJPEG(url)
    let original = try Data(contentsOf: url)
    let newData = original + Data(repeating: 7, count: 66)
    let newFile = scratch.appendingPathComponent("new.jpg")
    try newData.write(to: newFile)
    WriteRecovery.dir = home
    defer { WriteRecovery.dir = nil }
    let later = Date().addingTimeInterval(60)
    func left() throws -> Int { try fm.contentsOfDirectory(atPath: home.path).count }

    _ = try WriteRecovery.keep(url, new: newFile)
    try newData.prefix(100).write(to: url)                  // cut off half way
    check(WriteRecovery.recover(launched: .distantPast).isEmpty, "a write of this launch is not touched")
    var n = try left()
    check(n == 3, "its copies stay")
    check(WriteRecovery.recover(launched: later) == ["PICT0006.JPG"], "put back")
    var now = try Data(contentsOf: url)
    check(now == original, "as it was")
    n = try left()
    check(n == 0, "copies and note removed once it is verified")

    _ = try WriteRecovery.keep(url, new: newFile)
    try Data().write(to: url)                               // emptied, nothing written yet
    check(WriteRecovery.recover(launched: later) == ["PICT0006.JPG"], "put back from empty")

    _ = try WriteRecovery.keep(url, new: newFile)
    try newData.write(to: url)                              // the write finished
    check(WriteRecovery.recover(launched: later).isEmpty, "a whole file is left as it is")
    now = try Data(contentsOf: url)
    check(now == newData, "and untouched")
    n = try left()
    check(n == 0, "and the copies let go")

    _ = try WriteRecovery.keep(url, new: newFile)
    let elsewhere = original + Data(repeating: 9, count: 30)     // a newer version synced in meanwhile
    try elsewhere.write(to: url)
    check(WriteRecovery.recover(launched: later).isEmpty, "a photo changed elsewhere is not overwritten")
    now = try Data(contentsOf: url)
    check(now == elsewhere, "it stays as it is")
    n = try left()
    check(n == 3, "and its copy is kept, in case it is needed")
}

test("the copy is let go only once the photo is verified back, and kept if it can't be put back") {
    let dir = tempDir("restore"), scratch = tempDir("restore-new")
    let url = dir.appendingPathComponent("PICT0007.JPG")
    makeJPEG(url)
    let original = try Data(contentsOf: url)
    let newFile = scratch.appendingPathComponent("new.jpg")
    try (original + Data(repeating: 7, count: 66)).write(to: newFile)
    let backup = try WriteRecovery.keep(url, new: newFile)
    try fm.removeItem(at: url)
    try fm.createDirectory(at: url, withIntermediateDirectories: false)       // something is in the way: it can't be written
    check(!WriteRecovery.restore(backup, to: url), "not put back")
    check(fm.fileExists(atPath: backup.path), "so the copy stays")
    try fm.removeItem(at: url)
    check(WriteRecovery.restore(backup, to: url), "put back")
    let now = try Data(contentsOf: url)
    check(now == original, "exactly as it was")
    check(!fm.fileExists(atPath: backup.path), "and now the copy goes")
}

test("a date set by someone else after our write is not overwritten") {
    let dir = tempDir("keptdates-repair")
    let url = dir.appendingPathComponent("PICT0008.JPG")
    makeJPEG(url)
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    try ExifTags.write(url, orientation: 6)
    let repaired = Date(timeIntervalSince1970: 1_650_000_000)      // set right outside Fuji Keep, older than our write
    try fm.setAttributes([.modificationDate: repaired], ofItemAtPath: url.path)
    check(KeptDates.shared.reconcile(folder: dir).isEmpty, "nothing restored")
    check(abs((modified(url) ?? .distantPast).timeIntervalSince(repaired)) < 1, "the repaired date stays")
}

test("a date is put back after a reconcile right after the write, and again after a re-stamp") {
    let dir = tempDir("keptdates-twice")
    let url = dir.appendingPathComponent("PICT0009.JPG")
    makeJPEG(url)
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    try ExifTags.write(url, orientation: 6)
    check(KeptDates.shared.reconcile(folder: dir).isEmpty, "right after the write the date is the kept one: nothing to do")
    try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)        // the File Provider stamps it
    check(KeptDates.shared.reconcile(folder: dir) == ["PICT0009.JPG"], "put back")
    check(abs((modified(url) ?? .distantPast).timeIntervalSince(when)) < 1, "the old date is back")
}

/// A JPEG with an MPF segment after SOI, as a camera with several pictures in one file writes it.
func jpegWithMPF(_ url: URL, entries: Bool, withoutExif: Bool = false) throws {
    makeJPEG(url)
    var d = try Data(contentsOf: url)
    if withoutExif {           // take every APP1 out (before the picture data), so the edit has to add the Exif segment
        var out = Data([0xFF, 0xD8]), p = 2
        while p + 4 <= d.count, d[p] == 0xFF, d[p + 1] != 0xDA {
            let n = Int(d[p + 2]) << 8 | Int(d[p + 3])
            if d[p + 1] != 0xE1 { out.append(d.subdata(in: p..<(p + 2 + n))) }
            p += 2 + n
        }
        out.append(d.subdata(in: p..<d.count))
        d = out
    }
    func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
    var b: [UInt8] = Array("MPF\0".utf8) + [0x49, 0x49, 0x2A, 0x00] + le(8, 4)
    if entries {
        b += le(3, 2)
        b += le(0xB000, 2) + le(7, 2) + le(4, 4) + Array("0100".utf8)
        b += le(0xB001, 2) + le(4, 2) + le(1, 4) + le(2, 4)
        b += le(0xB002, 2) + le(7, 2) + le(32, 4) + le(50, 4)
        b += le(0, 4)
        b += le(0x20000002, 4) + le(d.count + 100, 4) + le(0, 4) + le(0, 4)          // the first picture, and its size
        b += le(0, 4) + le(0, 4) + le(d.count + 100, 4) + le(0, 4)                  // the second
    } else {
        b += le(0, 2) + le(0, 4) + [UInt8](repeating: 0, count: 10)
    }
    let seg = [0xFF, 0xE2] + le(b.count + 2, 2).reversed() + b
    d.insert(contentsOf: seg.map { UInt8($0) }, at: 2)
    try d.write(to: url)
}

test("the length of the first picture in an MPF file follows the edit; an MPF that can't be followed is refused") {
    let dir = tempDir("mpf")
    let url = dir.appendingPathComponent("PICT0010.JPG")
    try jpegWithMPF(url, entries: true)
    let before = try Data(contentsOf: url)
    try ExifTags.write(url, orientation: 6)
    let after = try Data(contentsOf: url)
    func firstSize(_ d: Data) -> Int {
        // body "MPF\0", TIFF header 4 on, the MPEntry data 50 from there, the size 4 into it
        guard let m = d.range(of: Data("MPF\0".utf8)) else { return -1 }
        let at = m.lowerBound + 4 + 50 + 4
        return (0..<4).reduce(0) { $0 | Int(d[at + $1]) << (8 * $1) }
    }
    check(after.count > before.count, "the Exif block grew")
    check(firstSize(after) == firstSize(before) + (after.count - before.count), "the first picture's length follows: \(firstSize(before)) -> \(firstSize(after))")

    // The same with no Exif block yet: the edit adds a whole segment, marker and length included.
    let plain = dir.appendingPathComponent("PICT0012.JPG")
    try jpegWithMPF(plain, entries: true, withoutExif: true)
    let plainBefore = try Data(contentsOf: plain)
    try ExifTags.write(plain, orientation: 6)
    let plainAfter = try Data(contentsOf: plain)
    check(plainAfter.count > plainBefore.count, "an Exif block was added")
    check(firstSize(plainAfter) == firstSize(plainBefore) + (plainAfter.count - plainBefore.count),
          "the first picture's length follows an added segment: \(firstSize(plainBefore)) -> \(firstSize(plainAfter)), file \(plainBefore.count) -> \(plainAfter.count)")

    let bad = dir.appendingPathComponent("PICT0011.JPG")
    try jpegWithMPF(bad, entries: false)
    let kept = try Data(contentsOf: bad)
    do { try ExifTags.write(bad, orientation: 6); check(false, "must be refused") } catch { check(true, "refused") }
    let now = try Data(contentsOf: bad)
    check(now == kept, "and the photo is untouched")
}

// MARK: - Turning again while the first turn uploads

test("a photo Fuji Keep just rewrote may be rewritten again while it uploads") {
    check(mayRewrite(.uploaded, onThisMac: true, importerWaiting: false, editedHere: false), "uploaded")
    check(mayRewrite(.local, onThisMac: true, importerWaiting: false, editedHere: false), "local")
    check(!mayRewrite(.uploading, onThisMac: true, importerWaiting: false, editedHere: false), "first upload left alone")
    check(!mayRewrite(.waiting, onThisMac: true, importerWaiting: false, editedHere: false), "first upload left alone, waiting")
    check(mayRewrite(.uploading, onThisMac: true, importerWaiting: false, editedHere: true), "our own change uploading")
    check(mayRewrite(.waiting, onThisMac: true, importerWaiting: false, editedHere: true), "our own change waiting")
    check(!mayRewrite(.uploading, onThisMac: true, importerWaiting: true, editedHere: true), "the importer still has it")
    check(!mayRewrite(.uploaded, onThisMac: false, importerWaiting: false, editedHere: true), "not on this Mac")
    check(!mayRewrite(.missing, onThisMac: true, importerWaiting: false, editedHere: true), "missing")
    check(!mayRewrite(.error("x"), onThisMac: true, importerWaiting: false, editedHere: true), "error")
    let u = tempDir().appendingPathComponent("A.JPG")
    check(!EditGenerations.shared.edited(u), "not edited yet")
    EditGenerations.shared.bump(u)
    check(EditGenerations.shared.edited(u), "edited after a write")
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

test("sharpness: judged where the subject is") {
    // A sharp left half and a soft right half: the region decides which one the score sees.
    let w = 160, h = 96
    let sharp = pattern(w, h, blur: 0), soft = pattern(w, h, blur: 3)
    var g = sharp
    for y in 0..<h { for x in 80..<w { g[y * w + x] = soft[y * w + x] } }
    let onSharp = Sharpness.score(gray: g, width: w, height: h, region: CGRect(x: 0.05, y: 0.1, width: 0.4, height: 0.8))
    let onSoft = Sharpness.score(gray: g, width: w, height: h, region: CGRect(x: 0.55, y: 0.1, width: 0.4, height: 0.8))
    check(onSharp > onSoft * 2, "the soft half scores low even though the other half is sharp: \(onSharp) \(onSoft)")
    check(Sharpness.score(gray: g, width: w, height: h, region: CGRect(x: 0, y: 0, width: 0.02, height: 0.02)) == Sharpness.score(gray: g, width: w, height: h), "a region too small for a tile falls back to the whole frame")
    let a = FocusArea(center: CGPoint(x: 0.7, y: 0.5), size: CGSize(width: 0.05, height: 0.05))
    let faces = [CGRect(x: 0.1, y: 0.2, width: 0.25, height: 0.35), CGRect(x: 0.6, y: 0.3, width: 0.2, height: 0.3)]
    let r = Sharpness.region(faces: faces, focus: a)!
    check(r.midX > 0.6 && r.midX < 0.8, "the face nearest the focus area")
    check(Sharpness.region(faces: faces, focus: nil)!.minX < 0.2, "no focus area: the largest face")
    let win = Sharpness.region(faces: [], focus: a)!
    check(abs(win.midX - 0.7) < 0.001 && win.width >= 0.12, "no face: a window around the focus area")
    check(Sharpness.region(faces: [], focus: nil) == nil, "nothing recorded: whole frame")
    check(Sharpness.region(faces: [], focus: FocusArea(center: CGPoint(x: 0.99, y: 0.5), size: nil))!.maxX <= 1, "the window stays inside the frame")
}

test("sharpness: one method per burst") {
    let whole = ["a": 10.0, "b": 50.0, "c": 20.0]
    let both = Sharpness.effective(whole: whole, subject: ["a": 90, "b": 30, "c": 60], bursts: [["a", "b", "c"]])
    check(both == ["a": 90, "b": 30, "c": 60], "every frame has a subject score: all judged on it")
    let some = Sharpness.effective(whole: whole, subject: ["a": 90, "b": 30], bursts: [["a", "b", "c"]])
    check(some == whole, "one frame without a subject: the whole burst by whole-frame scores")
    check(Sharpness.effective(whole: whole, subject: ["a": 90, "b": 30], bursts: [["a", "b"], ["c"]])["c"] == 20, "other bursts are separate")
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
    check(FocusPoint.normalised(makerFuji: ["4145": "3120 2080"], width: 6240, height: 4160, orientation: 1) == CGPoint(x: 0.5, y: 0.5), "by number, as text")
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

/// A minimal little-endian TIFF laid out as a Sony ARW's start: IFD0 (Make, Model, Exif pointer), the Exif IFD
/// (MakerNote), and the Sony maker note IFD with the given tags. Offsets are from the TIFF header, as in the camera's
/// files. The values used below are the ones read from CC0 samples on raw.pixls.us (see SonyFocus).
func sonyTiff(make: String = "SONY", model: String, location: [Int]?, frame: [UInt8]? = nil, focusMode: UInt8? = 2,
              header: Bool = true) -> [UInt8] {
    typealias Tag = (tag: Int, type: Int, count: Int, data: [UInt8])
    func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
    func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }
    func padded(_ d: [UInt8]) -> [UInt8] { d.count % 2 == 1 ? d + [0] : d }
    /// An IFD that will sit at `start` (from the TIFF header), its values over 4 bytes right after it.
    func ifd(_ tags: [Tag], at start: Int) -> [UInt8] {
        var body = le16(tags.count), data: [UInt8] = []
        let dataStart = start + 2 + 12 * tags.count + 4
        for t in tags.sorted(by: { $0.tag < $1.tag }) {
            body += le16(t.tag) + le16(t.type) + le32(t.count)
            if t.data.count <= 4 { body += t.data + [UInt8](repeating: 0, count: 4 - t.data.count) }
            else { body += le32(dataStart + data.count); data += padded(t.data) }
        }
        return body + le32(0) + data
    }
    let makeBytes = Array(make.utf8) + [0], modelBytes = Array(model.utf8) + [0]
    let stringsAt = 8 + 2 + 3 * 12 + 4
    let modelAt = stringsAt + padded(makeBytes).count
    let exifAt = modelAt + padded(modelBytes).count
    let noteAt = exifAt + 2 + 12 + 4
    let prefix: [UInt8] = header ? Array("SONY DSC ".utf8) + [0, 0, 0] : []
    var maker: [Tag] = [(0x2000, 7, 1, [0])]
    if let m = focusMode { maker.append((0x201B, 1, 1, [m])) }
    if let l = location { maker.append((0x2027, 3, 4, l.flatMap(le16))) }
    if let f = frame { maker.append((0x2037, 7, f.count, f)) }
    let note = prefix + ifd(maker, at: noteAt + prefix.count)
    var out: [UInt8] = Array("II".utf8) + le16(42) + le32(8)
    out += le16(3)
    out += le16(0x010F) + le16(2) + le32(makeBytes.count) + (makeBytes.count <= 4 ? padded(makeBytes) + [UInt8](repeating: 0, count: 4 - padded(makeBytes).count) : le32(stringsAt))
    out += le16(0x0110) + le16(2) + le32(modelBytes.count) + le32(modelAt)
    out += le16(0x8769) + le16(4) + le32(1) + le32(exifAt) + le32(0)
    out += padded(makeBytes) + padded(modelBytes)
    precondition(out.count == exifAt, "layout")
    out += le16(1) + le16(0x927C) + le16(7) + le32(note.count) + le32(noteAt) + le32(0)
    precondition(out.count == noteAt, "layout")
    return out + note
}

func jpegWrapping(_ tiff: [UInt8]) -> [UInt8] {
    let len = tiff.count + 8
    return [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0x4A, 0x46,               // a small APP0 first, as cameras write
            0xFF, 0xE1, UInt8(len >> 8), UInt8(len & 0xFF)] + Array("Exif".utf8) + [0, 0] + tiff + [0xFF, 0xD9]
}

test("Sony focus point from the maker note (FocusLocation 0x2027, FocusFrameSize 0x2037), as CC0 samples hold it") {
    let near = { (a: CGFloat, b: Double) in abs(Double(a) - b) < 1e-6 }
    // ZV-E10M2 DSC00696.ARW: 6192 x 4128, focus 2767, 2064, frame 135 x 138 (valid), AF-S. The point is on the lantern.
    let zv = sonyTiff(model: "ZV-E10M2", location: [6192, 4128, 2767, 2064], frame: [135, 0, 138, 0, 1, 1])
    let a = SonyFocus.area(head: Data(zv), orientation: 1, width: 6192, height: 4128)
    check(a.map { near($0.center.x, 2767.0 / 6192) && near($0.center.y, 2064.0 / 4128) } == true, "ARW point: \(String(describing: a))")
    check(a?.size.map { near($0.width, 135.0 / 6192) && near($0.height, 138.0 / 4128) } == true, "frame size")
    check(SonyFocus.area(head: Data(jpegWrapping(zv)), orientation: 1) == a, "the same from a camera JPEG's Exif segment")
    // DSC-RX100M7A RX700064.ARW: maker note without the "SONY DSC" header, no frame size.
    let rx = SonyFocus.area(head: Data(sonyTiff(model: "DSC-RX100M7A", location: [5472, 3080, 3249, 1540], header: false)),
                            orientation: 1, width: 5472, height: 3080)
    check(rx.map { near($0.center.x, 3249.0 / 5472) && near($0.center.y, 1540.0 / 3080) && $0.size == nil } == true,
          "no header, no frame: \(String(describing: rx))")
    // ILCE-1M2: the exact centre with the frame marked not valid: what the camera writes when it doesn't know.
    check(SonyFocus.area(head: Data(sonyTiff(model: "ILCE-1M2", location: [8640, 5760, 4320, 2880], frame: [85, 8, 0, 6, 0, 0])),
                         orientation: 1) == nil, "centre without a valid frame is not recorded")
    // ILCE-7M5: the centre, with a valid frame (centre AF area): shown.
    let c = SonyFocus.area(head: Data(sonyTiff(model: "ILCE-7M5", location: [7008, 4672, 3504, 2336], frame: [233, 2, 82, 2, 1, 1])),
                           orientation: 1)
    check(c.map { near($0.center.x, 0.5) && near($0.center.y, 0.5) && $0.size != nil } == true, "centre with a frame: \(String(describing: c))")
}

test("Sony focus point: nothing when it can't be trusted, and never a crash on damaged files") {
    let good = sonyTiff(model: "ZV-E10M2", location: [6192, 4128, 2767, 2064], frame: [135, 0, 138, 0, 1, 1])
    check(SonyFocus.area(head: Data(good), orientation: 1) != nil, "the good file reads")
    check(SonyFocus.area(head: Data(good), orientation: 6) == nil, "rotated: not checked on a sample yet, so not shown")
    check(SonyFocus.area(head: Data(good), orientation: 1, width: 4000, height: 4000) == nil, "image of another shape")
    check(SonyFocus.area(head: Data(good), orientation: 1, width: 1616, height: 1080) != nil, "a smaller image of the same shape")
    check(SonyFocus.area(head: Data(sonyTiff(model: "ILCE-6400A", location: [6000, 4000, 2053, 2658], focusMode: 0)),
                         orientation: 1) == nil, "manual focus")
    check(SonyFocus.area(head: Data(sonyTiff(model: "DSC-RX100M7A", location: [5472, 3080, 3249, 1540], focusMode: 0)),
                         orientation: 1) != nil, "compacts always write 0 there: not read as manual")
    check(SonyFocus.area(head: Data(sonyTiff(model: "ZV-E10M2", location: [6192, 4128, 7000, 2064])), orientation: 1) == nil, "outside")
    check(SonyFocus.area(head: Data(sonyTiff(model: "ZV-E10M2", location: [0, 0, 1, 1])), orientation: 1) == nil, "no size")
    check(SonyFocus.area(head: Data(sonyTiff(model: "ZV-E10M2", location: nil)), orientation: 1) == nil, "no FocusLocation")
    check(SonyFocus.area(head: Data(sonyTiff(make: "Canon", model: "EOS R6", location: [6000, 4000, 100, 100])),
                         orientation: 1) == nil, "another make's file, even laid out the same")
    check(SonyFocus.area(head: Data(), orientation: 1) == nil, "empty")
    check(SonyFocus.area(head: Data("not a photo at all".utf8), orientation: 1) == nil, "not TIFF or JPEG")
    // Every truncation and every single damaged byte: any answer but a crash. A damaged value may still read as a
    // point, but never one outside the image.
    var inside = true
    for n in 0..<good.count { if let a = SonyFocus.area(head: Data(good[..<n]), orientation: 1),
                                 !(0...1).contains(a.center.x) || !(0...1).contains(a.center.y) { inside = false } }
    for i in 0..<good.count {
        for v: UInt8 in [0x00, 0xFF, 0x80] {
            var d = good; d[i] = v
            if let a = SonyFocus.area(head: Data(d), orientation: 1), !(0...1).contains(a.center.x) || !(0...1).contains(a.center.y) {
                inside = false
            }
        }
    }
    check(inside, "truncated or damaged files never give a point outside the image")
}

test("focus area by maker: Fujifilm through ImageIO, Sony from its maker note, any other maker nothing") {
    let n = { (d: Double) in NSNumber(value: d) }
    let afInfo: [String: Any] = ["AFInfo": [n(0.5450634), n(0.475034), n(0.04981884), n(0.04993207), "f"] as [Any]]
    var asked = false
    let fuji = FocusPoint.area(make: "FUJIFILM", model: "X-T4", exifAux: afInfo, makerFuji: nil, width: 6240, height: 4160,
                               orientation: 1) { asked = true; return nil }
    check(fuji == FocusPoint.area(exifAux: afInfo, orientation: 1) && fuji != nil, "Fujifilm: AFInfo as before")
    check(!asked, "a Fujifilm file is not read again for a Sony maker note")
    let fujiPixel = FocusPoint.area(make: "FUJIFILM ", model: nil, exifAux: nil, makerFuji: ["FocusPixel": [3120, 2080]],
                                    width: 6240, height: 4160, orientation: 1) { nil }
    check(fujiPixel?.center == CGPoint(x: 0.5, y: 0.5), "Fujifilm without AFInfo: FocusPixel")
    // ImageIO could expose an AFInfo for another maker, with another meaning: it must not be drawn.
    for make in ["Canon", "NIKON CORPORATION", "OM Digital Solutions", "Panasonic", "", "Leica Camera AG"] {
        check(FocusPoint.area(make: make, model: nil, exifAux: afInfo, makerFuji: ["FocusPixel": [3120, 2080]],
                              width: 6240, height: 4160, orientation: 1) { asked = true; return nil } == nil, "\(make): nothing")
    }
    check(FocusPoint.area(make: nil, model: nil, exifAux: afInfo, makerFuji: nil, width: 1, height: 1, orientation: 1) { nil } == nil,
          "no make: nothing")
    check(!asked, "other makers' files are not read")
    let sonyHead = Data(sonyTiff(model: "ZV-E10M2", location: [6192, 4128, 2767, 2064], frame: [135, 0, 138, 0, 1, 1]))
    let sony = FocusPoint.area(make: "SONY", model: "ZV-E10M2", exifAux: afInfo, makerFuji: nil, width: 6192, height: 4128,
                               orientation: 1) { sonyHead }
    check(sony == SonyFocus.area(head: sonyHead, orientation: 1) && sony != nil, "Sony: its maker note, not AFInfo")
    check(FocusPoint.area(make: "SONY", model: "ZV-E10M2", exifAux: afInfo, makerFuji: nil, width: 6192, height: 4128,
                          orientation: 1) { nil } == nil, "Sony file that can't be read: nothing")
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
    check(Bulk.keepOne("c", in: burst, marks: [:], as: .jpegOnly).changes.first == .init(id: "c", mark: .jpegOnly), "⇧J: the kept frame becomes Keep JPEG only")
    check(Bulk.keepOne("c", in: burst, marks: ["c": .rawOnly], as: .rawOnly).changes.contains { $0.id == "c" } == false, "⇧R on a frame already RAW only changes nothing for it")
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
    let pair = Photo(id: "p", stem: "p", jpeg: URL(fileURLWithPath: "/x/p.JPG"), raw: URL(fileURLWithPath: "/x/p.RAF"), date: Date())
    let lone = Photo(id: "l", stem: "l", jpeg: URL(fileURLWithPath: "/x/l.JPG"), raw: nil, date: Date())
    let mixed = [pair, lone]
    let kp = Bulk.plan(.jpegOnly, photos: mixed, marks: [:], loneAs: .pick)
    check(kp.changes == [.init(id: "p", mark: .jpegOnly), .init(id: "l", mark: .pick)] && kp.skipped.isEmpty, "K on a selection: pairs per the setting, a lone file kept")
    check(Bulk.plan(.jpegOnly, photos: mixed, marks: ["p": .jpegOnly, "l": .pick], loneAs: .pick).clears, "K again clears them all")
    check(Bulk.plan(.jpegOnly, photos: mixed, marks: [:]).skipped == ["l"], "J on a selection still skips a lone file")
    check(KeepKey.action(characters: "j", shift: true) == nil && KeepKey.action(characters: "r", shift: false) == nil, "J and R are marks, not this group's (⇧J, ⇧R are handled beside them)")
    check(KeepKind.both.mark(for: pair) == .pick && KeepKind.jpeg.mark(for: pair) == .jpegOnly && KeepKind.raw.mark(for: pair) == .rawOnly, "K keeps what the setting says for a pair")
    check(KeepKind.jpeg.mark(for: lone) == .pick && KeepKind.raw.mark(for: lone) == .pick, "a lone file is simply kept")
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

test("Bulk.dragFiles") {
    func ph(_ s: String, jpeg: Bool, raw: Bool) -> Photo {
        Photo(id: s, stem: s, jpeg: jpeg ? URL(fileURLWithPath: "/x/\(s).JPG") : nil, raw: raw ? URL(fileURLWithPath: "/x/\(s).RAF") : nil, date: Date())
    }
    let photos = ["a": ph("a", jpeg: true, raw: true), "b": ph("b", jpeg: false, raw: true), "c1": ph("c1", jpeg: true, raw: true),
                  "c2": ph("c2", jpeg: true, raw: false), "d": ph("d", jpeg: true, raw: false)]
    let entries: [Stacks.Entry] = [.photo("a"), .photo("b"), .stack(cover: "c1", frames: ["c1", "c2"], key: "c1"), .photo("d")]
    func names(_ sel: Set<String>, raw: Bool = false) -> [String] {
        Bulk.dragFiles(selected: sel, entries: entries, preferRaw: raw) { photos[$0] }.map(\.lastPathComponent)
    }
    check(names(["a"]) == ["a.JPG"], "a pair drags its JPEG")
    check(names(["a"], raw: true) == ["a.RAF"], "with the option key, its RAW")
    check(names(["b"]) == ["b.RAF"], "a lone RAW drags the RAW")
    check(names(["c2"]) == ["c1.JPG", "c2.JPG"], "a closed stack drags all its frames, even when a hidden frame is the one selected")
    check(names(["d", "a", "b", "c1"]) == ["a.JPG", "b.RAF", "c1.JPG", "c2.JPG", "d.JPG"], "several: grid order, one file each, a stack's frames together")
    check(names([]).isEmpty, "nothing selected, nothing dragged")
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

/// A small gradient JPEG with no orientation and no camera, like the Charmera's.
func makeJPEG(_ url: URL, width w: Int = 96, height h: Int = 64) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let g = CGGradient(colorsSpace: cs, colors: [CGColor(red: 1, green: 0.2, blue: 0.1, alpha: 1), CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 10, y: 10, width: 20, height: 12))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

/// The decoded picture, not its orientation: to see that a tag edit left every pixel as it was.
func pixels(_ url: URL) -> [UInt8] {
    let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    var data = [UInt8](repeating: 0, count: img.width * img.height * 4)
    data.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    }
    return data
}

test("orientation: quarter turns compose and cycle") {
    check(Orientation.turned(1, clockwise: 1) == 6 && Orientation.turned(6, clockwise: 1) == 3, "right turns")
    check(Orientation.turned(1, clockwise: -1) == 8 && Orientation.turned(8, clockwise: 1) == 1, "left turn and back")
    check(Orientation.turned(1, clockwise: 4) == 1 && Orientation.turned(1, clockwise: 2) == 3, "four and two")
    check(Orientation.turned(2, clockwise: 1) == 7 && Orientation.turned(7, clockwise: 3) == 2, "mirrored")
    check(Orientation.turned(0, clockwise: 1) == 6 && Orientation.turned(99, clockwise: 1) == 6, "no or odd tag counts as 1")
    for o in 1...8 { check(Orientation.turned(Orientation.turned(o, clockwise: 1), clockwise: -1) == o, "round trip \(o)") }
    check(Orientation.split(camera: "Kodak Charmera") == ("Kodak", "Charmera") && Orientation.split(camera: "Charmera") == ("Charmera", "Charmera"), "make and model")
}

test("exif tags: written without touching the picture, undone, modification time kept") {
    let dir = tempDir("exif")
    let url = dir.appendingPathComponent("IMG_0001.JPG")
    makeJPEG(url)
    let when = Date(timeIntervalSince1970: 1_700_000_000)
    try fm.setAttributes([.modificationDate: when], ofItemAtPath: url.path)
    let pixelsBefore = pixels(url)
    let start = ExifTags.read(url)
    check(start?.hasCamera == false && start?.orientation == nil || start?.orientation == 1, "starts with no camera: \(String(describing: start))")
    let before = try ExifTags.write(url, orientation: 6, set: [.make: .text("Kodak"), .model: .text("Charmera"), .lens: .text("Fixed 6mm f/2.8")])
    check(before.make == nil, "returns the old tags")
    let after = ExifTags.read(url)
    check(after?.orientation == 6 && after?.make == "Kodak" && after?.model == "Charmera" && after?.lens == "Fixed 6mm f/2.8", "tags written: \(String(describing: after))")
    check(pixels(url) == pixelsBefore, "the picture is byte-for-byte what it was")
    let mt = (try fm.attributesOfItem(atPath: url.path))[.modificationDate] as? Date
    check(mt != nil && abs(mt!.timeIntervalSince(when)) < 1, "modification time kept")
    let left = try fm.contentsOfDirectory(atPath: dir.path)
    check(left.count == 1, "no temp file left: \(left)")
    try ExifTags.restore(url, to: before, touched: [.make, .model, .lens], turned: true)
    let back = ExifTags.read(url)
    check(back?.make == nil && back?.model == nil && back?.lens == nil && (back?.orientation ?? 1) == 1, "undo: \(String(describing: back))")
    check(pixels(url) == pixelsBefore, "still the same picture")
    try ExifTags.write(url, set: [.make: .text("Kodak"), .model: .text("Charmera")])
    let first = ExifTags.read(url)
    try ExifTags.write(url, set: [.make: .text("Ricoh"), .model: .text("GR II")])
    check(ExifTags.read(url)?.model == "GR II" && ExifTags.read(url)?.make == "Ricoh", "a name already there is replaced")
    try ExifTags.restore(url, to: first!, touched: [.make, .model], turned: false)
    check(ExifTags.read(url)?.model == "Charmera", "and restored")
    let notJPEG = dir.appendingPathComponent("a.JPG"); try "not a picture".write(to: notJPEG, atomically: true, encoding: .utf8)
    do { try ExifTags.write(notJPEG, orientation: 6); check(false, "a non-JPEG must be refused") } catch { check(true, "refused") }
    let kept = try String(contentsOf: notJPEG, encoding: .utf8)
    check(kept == "not a picture", "and left as it was")
}

test("properties: what is typed becomes a value, and what can't be one is refused") {
    func num(_ p: PhotoProperty, _ s: String) -> Double? { if case .number(let n)? = p.parse(s) { return n }; return nil }
    check(num(.aperture, "2.8") == 2.8 && num(.aperture, "f/2,8") == 2.8 && num(.aperture, "ƒ/2.8") == 2.8, "aperture, with or without f/, comma or point")
    check(num(.aperture, "wide") == nil && num(.aperture, "0") == nil && num(.aperture, "nan") == nil, "not an aperture")
    check(num(.shutter, "1/250") == 0.004 && num(.shutter, "1/250 s") == 0.004 && num(.shutter, "2 s") == 2 && num(.shutter, "0,5") == 0.5, "shutter")
    check(num(.shutter, "1/0") == nil && num(.shutter, "1/") == nil && num(.shutter, "1/2/3") == nil && num(.shutter, "-1") == nil, "not a shutter speed")
    check(num(.iso, "ISO 400") == 400 && num(.iso, "12.5") == nil && num(.iso, "70000") == nil, "ISO")
    check(num(.bias, "−0.7 EV") == -0.7 && num(.bias, "+1") == 1, "exposure compensation")
    check(num(.focal, "35mm") == 35 && num(.focal, "6 mm") == 6 && num(.focal35, "52.5") == nil, "focal length")
    check(num(.altitude, "-12 m") == -12, "altitude")
    check(PhotoProperty.coordinates.parse("48.8584, 2.2945") == .coordinates(latitude: 48.8584, longitude: 2.2945), "coordinates")
    check(PhotoProperty.coordinates.parse("33.8568° S, 151.2153° E") == .coordinates(latitude: -33.8568, longitude: 151.2153), "as Maps copies them")
    check(PhotoProperty.coordinates.parse("91, 0") == nil && PhotoProperty.coordinates.parse("48.8") == nil && PhotoProperty.coordinates.parse("a, b") == nil, "not coordinates")
    check(PhotoProperty.taken.parse("2026-12-24 16:02:11") == .date("2026:12:24 16:02:11"), "a date")
    check(PhotoProperty.taken.parse("yesterday") == nil && PhotoProperty.taken.parse("2026-13-40 10:00") == nil, "not a date")
    check(PhotoProperty.make.parse("  Kodak ") == .text("Kodak") && PhotoProperty.make.parse("  ") == nil, "text is trimmed")
}

test("properties: the text shown reads back as the same value") {
    let samples: [(PhotoProperty, PropertyValue)] = [
        (.aperture, .number(2.8)), (.aperture, .number(8)), (.shutter, .number(1.0 / 250)), (.shutter, .number(2)), (.shutter, .number(0.5)),
        (.iso, .number(12800)), (.bias, .number(-0.7)), (.bias, .number(0)), (.focal, .number(5.6)), (.focal35, .number(53)),
        (.taken, .date("2026:12:24 16:02:11")), (.taken, .date("2026:03:29 02:30:00")), (.coordinates, .coordinates(latitude: -33.8568, longitude: 151.2153)),
        (.altitude, .number(-12)), (.artist, .text("Élodie"))]
    check((PhotoProperty.dateText("2026:12:24 16:02:11") ?? "").count <= 23, "the date fits its field: \(PhotoProperty.dateText("2026:12:24 16:02:11") ?? "nil")")
    for (p, v) in samples { check(p.parse(p.typed(v))?.matches(v) == true && (p.unit.after.isEmpty || !p.typed(v).hasSuffix(p.unit.after)), "\(p) without its unit: \(p.typed(v))") }
    for (p, v) in samples { check(p.parse(p.display(v))?.matches(v) == true, "\(p): \(p.display(v))") }
}

test("properties: search finds by name, group and other words") {
    func ids(_ q: String) -> [PhotoProperty] { PhotoProperty.allCases.filter { $0.found(by: q) } }
    check(ids("loc") == [.coordinates, .altitude] && ids("GPS lat") == [.coordinates], "location: \(ids("loc"))")
    check(ids("focal") == [.focal, .focal35] && ids("photographer") == [.artist], "focal, photographer")
    check(ids("").count == PhotoProperty.allCases.count && ids("zzz").isEmpty, "all, none")
}

test("properties: every one is written, read back, removed and undone, the picture untouched") {
    let url = tempDir("props").appendingPathComponent("IMG_0003.JPG")
    makeJPEG(url)
    let picture = pixels(url)
    let first: [PhotoProperty: PropertyValue] = [
        .make: .text("Kodak"), .model: .text("Charmera"), .lens: .text("Fixed 6 mm"), .aperture: .number(2.8), .shutter: .number(1.0 / 250),
        .iso: .number(400), .bias: .number(-0.7), .focal: .number(5.6), .focal35: .number(35), .taken: .date("2026:12:24 16:02:11"),
        .coordinates: .coordinates(latitude: -33.8568, longitude: 151.2153), .altitude: .number(-12), .artist: .text("Élodie"),
        .copyright: .text("© Élodie"), .caption: .text("By the sea")]
    check(first.count == PhotoProperty.allCases.count, "the test covers every property")
    for p in PhotoProperty.allCases {       // one by one, so a failure says which
        let v = first[p]!
        do { try ExifTags.write(url, set: [p: v]); check(true, "\(p)") } catch { check(false, "\(p) not written: \(error.localizedDescription)") }
    }
    let second: [PhotoProperty: PropertyValue] = [
        .make: .text("Ricoh"), .model: .text("GR II"), .lens: .text("GR 18.3 mm"), .aperture: .number(8), .shutter: .number(2),
        .iso: .number(100), .bias: .number(1), .focal: .number(18.3), .focal35: .number(28), .taken: .date("2025:01:02 03:04:05"),
        .coordinates: .coordinates(latitude: 48.8584, longitude: -2.2945), .altitude: .number(35.5), .artist: .text("Sam"),
        .copyright: .text("CC BY"), .caption: .text("On the hill")]
    for (p, v) in second {
        do {
            let before = try ExifTags.write(url, set: [p: v])
            check(ExifTags.read(url)?.values[p].map(v.matches) == true, "\(p) replaced")
            try ExifTags.restore(url, to: before, touched: [p], turned: false)
            check(first[p]!.matches(ExifTags.read(url)?.values[p]), "\(p) undone")
        } catch { check(false, "\(p) not replaced: \(error.localizedDescription)") }
    }
    for p in PhotoProperty.allCases {
        do {
            let before = try ExifTags.write(url, remove: [p])
            check(ExifTags.read(url)?.values[p] == nil, "\(p) removed")
            try ExifTags.restore(url, to: before, touched: [p], turned: false)
            check(first[p]!.matches(ExifTags.read(url)?.values[p]), "\(p) put back")
        } catch {
            check(false, "\(p) not removed: \(error.localizedDescription)")
        }
    }
    check(pixels(url) == picture, "the picture is byte-for-byte what it was")
}

test("properties: credit goes into a photo that has no tags at all") {
    for (p, v) in [(PhotoProperty.artist, "Élodie"), (.copyright, "© Élodie"), (.caption, "Été")] {
        let url = tempDir("bare").appendingPathComponent("IMG_0004.JPG")
        makeJPEG(url)
        let before = try ExifTags.write(url, set: [p: .text(v)])
        check(ExifTags.read(url)?.values[p] == .text(v), "\(p) written")
        try ExifTags.restore(url, to: before, touched: [p], turned: false)
        check(ExifTags.read(url)?.values[p] == nil, "\(p) undone")
    }
}

/// An Exif block laid out as an X-T4 writes it: nearly full, a maker's note, a long blank copyright line, a thumbnail and,
/// after it, data that no tag points at.
func cameraBlock(size: Int = 65_460) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: size)
    func put(_ at: Int, _ n: Int, _ bytes: Int) { for i in 0..<bytes { b[at + i] = UInt8(truncatingIfNeeded: n >> (8 * i)) } }
    func text(_ at: Int, _ s: String) { for (i, c) in s.utf8.enumerated() { b[at + i] = c } }
    func table(_ at: Int, _ entries: [(Int, Int, Int, Int)], next: Int = 0) {
        put(at, entries.count, 2)
        for (i, e) in entries.enumerated() {
            let p = at + 2 + 12 * i
            put(p, e.0, 2); put(p + 2, e.1, 2); put(p + 4, e.2, 4); put(p + 8, e.3, 4)
        }
        put(at + 2 + 12 * entries.count, next, 4)
    }
    text(0, "II*"); put(4, 8, 4)
    table(8, [(0x010F, 2, 9, 200), (0x0110, 2, 5, 210), (0x0112, 3, 1, 1), (0x8298, 2, 512, 300), (0x8769, 4, 1, 900)], next: 2400)
    text(200, "FUJIFILM"); text(210, "X-T4"); for i in 300..<811 { b[i] = 0x20 }
    table(900, [(0x829A, 5, 1, 1000), (0x829D, 5, 1, 1008), (0x8827, 3, 1, 160), (0x9003, 2, 20, 1016), (0x927C, 7, 1180, 1200)])
    put(1000, 1, 4); put(1004, 250, 4); put(1008, 28, 4); put(1012, 10, 4); text(1016, "2026:12:24 16:02:11")
    for i in 1200..<2380 { b[i] = UInt8(truncatingIfNeeded: i &* 31 | 1) }; text(1200, "FUJIFILM")
    table(2400, [(0x0201, 4, 1, 2500), (0x0202, 4, 1, 3000)])
    for i in 2500..<size { b[i] = UInt8(truncatingIfNeeded: (i &* 7919) >> 3) }
    return b
}

func cameraJPEG(_ url: URL) throws {
    makeJPEG(url)
    let plain = try Data(contentsOf: url), body = Array("Exif\0\0".utf8) + cameraBlock(), n = body.count + 2
    var d = Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8(n >> 8), UInt8(n & 0xFF)])
    d.append(contentsOf: body)
    // What makeJPEG wrote, without tags of its own.
    var p = 2
    while plain[p + 1] == 0xE1 || plain[p + 1] == 0xE0 { p += 2 + Int(plain[p + 2]) << 8 + Int(plain[p + 3]) }
    d.append(plain.subdata(in: p..<plain.count))
    try d.write(to: url)
}

test("exif block: a nearly full camera file keeps its maker's note and the data no tag points at") {
    let url = tempDir("camera").appendingPathComponent("DSCF0001.JPG")
    try cameraJPEG(url)
    let original = try Data(contentsOf: url), picture = pixels(url)
    check(ExifTags.read(url)?.model == "X-T4" && ExifTags.read(url)?.values[.aperture] == .number(2.8), "read: \(String(describing: ExifTags.read(url)))")
    let blob = original.subdata(in: (12 + 5500)..<(12 + 65_460)), note = original.subdata(in: (12 + 1200)..<(12 + 2380))
    let all: [PhotoProperty: PropertyValue] = [
        .make: .text("Kodak"), .model: .text("Charmera, a much longer name"), .lens: .text("Fixed 6 mm"), .aperture: .number(5.6), .shutter: .number(2),
        .iso: .number(800), .bias: .number(-0.7), .focal: .number(18.3), .focal35: .number(28), .taken: .date("2025:01:02 03:04:05"),
        .coordinates: .coordinates(latitude: -33.8568, longitude: 151.2153), .altitude: .number(35.5), .artist: .text("Élodie"),
        .copyright: .text("© Élodie"), .caption: .text("Test")]
    let before = try ExifTags.write(url, orientation: 6, set: all)
    let after = ExifTags.read(url)
    check(after?.orientation == 6 && all.allSatisfy { $0.value.matches(after?.values[$0.key]) }, "every property written at once: \(String(describing: after))")
    let now = try Data(contentsOf: url)
    check(now.subdata(in: (12 + 5500)..<(12 + 65_460)) == blob && now.subdata(in: (12 + 1200)..<(12 + 2380)) == note, "same bytes at the same place")
    check(pixels(url) == picture && now.count - original.count <= 67, "same picture, \(now.count - original.count) bytes more")
    try ExifTags.restore(url, to: before, touched: Set(all.keys), turned: true)
    let back = ExifTags.read(url)
    check(PhotoProperty.allCases.allSatisfy { p in before.values[p].map { $0.matches(back?.values[p]) } ?? (back?.values[p] == nil) } && back?.orientation == 1, "undone")
    let first = try Data(contentsOf: url)
    check(first.subdata(in: (12 + 5500)..<(12 + 65_460)) == blob, "still the same bytes")
    for _ in 0..<20 {       // room is reused, not used up
        let b = try ExifTags.write(url, set: all)
        try ExifTags.restore(url, to: b, touched: Set(all.keys), turned: false)
    }
    let bytes1 = try Data(contentsOf: url)
    check(bytes1.count == first.count, "twenty more rounds don't grow the file")
}

test("exif block: no room means no change, and a damaged block is refused") {
    let url = tempDir("full").appendingPathComponent("DSCF0002.JPG")
    try cameraJPEG(url)
    let original = try Data(contentsOf: url)
    do { try ExifTags.write(url, set: [.caption: .text(String(repeating: "long ", count: 400))]); check(false, "2 KB can't fit") }
    catch { check("\(error.localizedDescription)".contains("no room"), "\(error.localizedDescription)") }
    let bytes2 = try Data(contentsOf: url)
    check(bytes2 == original, "the file is as it was")
    var bad = cameraBlock(); bad[4] = 0xFF; bad[5] = 0xFF
    check((try? ExifBlock(bad)) == nil, "a directory outside the block")
    bad = cameraBlock(); bad[8 + 2 + 8] = 0xFF; bad[8 + 2 + 9] = 0xFF
    check((try? ExifBlock(bad)) == nil, "a value outside the block")
    check((try? JPEGFile(Data([0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF, 0]))) == nil && (try? JPEGFile(Data())) == nil, "a cut file")
}

test("exif block: a photo with no tags gets them, and undo gives back the very same file") {
    let url = tempDir("none").appendingPathComponent("PICT0000.JPG")
    try cameraJPEG(url)
    var d = try Data(contentsOf: url)
    d.removeSubrange(2..<(4 + Int(d[4]) << 8 + Int(d[5])))      // as the Kodak Charmera writes: no Exif at all
    try d.write(to: url)
    let set: [PhotoProperty: PropertyValue] = [.make: .text("Kodak"), .model: .text("Charmera"), .focal: .number(6), .coordinates: .coordinates(latitude: 48.8584, longitude: 2.2945)]
    let before = try ExifTags.write(url, orientation: 6, set: set)
    let after = ExifTags.read(url)
    check(after?.orientation == 6 && set.allSatisfy { $0.value.matches(after?.values[$0.key]) }, "written")
    try ExifTags.restore(url, to: before, touched: Set(set.keys), turned: true)
    let bytes3 = try Data(contentsOf: url)
    check(bytes3 == d, "byte for byte the file it was")
}

test("exif block: a second copy in XMP goes, the rest of the XMP stays") {
    let url = tempDir("xmp").appendingPathComponent("IMG_0005.JPG")
    try cameraJPEG(url)
    let xmp = "http://ns.adobe.com/xap/1.0/\0<?xpacket begin=\"\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:tiff=\"http://ns.adobe.com/tiff/1.0/\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" tiff:Make=\"Old\" xmp:Rating=\"3\"><tiff:Model>Older</tiff:Model><dc:creator xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><rdf:Seq><rdf:li>Someone</rdf:li></rdf:Seq></dc:creator><exif:FNumber xmlns:exif='http://ns.adobe.com/exif/1.0/'/><tiff:ModelNote xmlns:n=\"a>b\">kept</tiff:ModelNote></rdf:Description></rdf:RDF></x:xmpmeta>" + String(repeating: String(repeating: " ", count: 99) + "\n", count: 118) + "<?xpacket end=\"w\"?>"     // spare room, as an X-T4 leaves
    var d = try Data(contentsOf: url)
    let n = xmp.utf8.count + 2, at = 4 + Int(d[4]) << 8 + Int(d[5])
    d.insert(contentsOf: [0xFF, 0xE1, UInt8(n >> 8), UInt8(n & 0xFF)] + Array(xmp.utf8), at: at)
    try d.write(to: url)
    let size = d.count, start = Date()
    try ExifTags.write(url, set: [.make: .text("Kodak"), .model: .text("Charmera"), .artist: .text("Ann"), .aperture: .number(4)])
    check(Date().timeIntervalSince(start) < 2, "the spare room doesn't slow it down: \(Date().timeIntervalSince(start)) s")
    let now = try Data(contentsOf: url)
    check(["Someone", "dc:creator", "exif:FNumber"].allSatisfy { now.range(of: Data($0.utf8)) == nil } && now.range(of: Data("kept</tiff:ModelNote>".utf8)) != nil, "whole elements go, one with a longer name stays")
    check(now.count - size < 200, "the packet keeps its length: \(now.count - size) bytes more")
    check(ExifTags.read(url)?.make == "Kodak" && ExifTags.read(url)?.model == "Charmera", "the new names are read")
    check(now.range(of: Data("tiff:Make=".utf8)) == nil && now.range(of: Data("Older".utf8)) == nil && now.range(of: Data("xmp:Rating=\"3\"".utf8)) != nil, "only those names went")
}

test("draft: only real changes count, and a selection's differing values stay until replaced") {
    let one = SharedProperties.of([[.make: .text("Kodak"), .aperture: .number(2.8)]])
    var d = PropertyDraft(folder: "/f", ids: ["a"])
    d.type("Kodak", for: .make, recorded: one)
    check(d.isEmpty, "the recorded text is no change")
    d.type("4", for: .aperture, recorded: one); d.tidy(.aperture, recorded: one)
    check(d.texts[.aperture] == "4" && d.changes(from: one) == [.aperture], "tidied when the field is left")
    d.type("2.8", for: .aperture, recorded: one); d.tidy(.aperture, recorded: one)
    check(d.isEmpty, "the same value typed another way is no change")
    d.type("", for: .make, recorded: one)
    check(d.edit(from: one)?.remove == [.make], "an emptied field removes the property")
    d.type("x", for: .shutter, recorded: one)
    check(d.isInvalid(.shutter) && d.edit(from: one) == nil, "nothing is written while a field is wrong")
    d.revert(.shutter); d.revert(.make); d.add(.iso)
    check(!d.isEmpty && d.changes(from: one).isEmpty, "an added row left empty is not a change")
    let both = SharedProperties.of([[.make: .text("Kodak"), .iso: .number(100)], [.make: .text("Kodak")]])
    check(both.values[.make] == .one(.text("Kodak")) && both.values[.iso] == .several && both.values[.lens] == nil, "shared, several, none")
    var m = PropertyDraft(folder: "/f", ids: ["a", "b"])
    m.type("", for: .iso, recorded: both); m.tidy(.iso, recorded: both)
    check(m.edit(from: both)?.remove.isEmpty == true, "leaving a several-values field empty keeps them")
    m.type("200", for: .iso, recorded: both)
    check(m.edit(from: both)?.set == [.iso: .number(200)], "one value for all")
    m.remove(.iso, recorded: both)
    check(m.edit(from: both)?.remove == [.iso] && m.edit(from: both)?.set.isEmpty == true, "different values can be deleted too")
}

test("draft: deleting a property, and taking that back") {
    let one = SharedProperties.of([[.make: .text("Kodak"), .aperture: .number(2.8)]])
    var d = PropertyDraft(folder: "/f", ids: ["a"])
    d.remove(.aperture, recorded: one)
    check(d.hasEdits && d.changes(from: one) == [.aperture] && d.edit(from: one)?.remove == [.aperture], "deleted when saved")
    d.revert(.aperture)
    check(d.isEmpty, "taken back")
    d.type("", for: .make, recorded: one); d.tidy(.make, recorded: one)
    check(d.removed == [.make] && d.texts.isEmpty, "an emptied field, once left, is a deleted property")
    d.type("Kodak", for: .make, recorded: one)
    check(d.isEmpty, "typing it again keeps it")
    d.add(.iso); d.type("200", for: .iso, recorded: one); d.remove(.iso, recorded: one)
    check(d.isEmpty, "a row added by mistake goes, with what was typed in it")
}

test("adoptEdited: a mark survives Fuji Keep's own tag edit, and a foreign edit still clears it") {
    let dir = tempDir("adopt")
    let url = dir.appendingPathComponent("IMG_0002.JPG"); makeJPEG(url)
    let s = Session(folder: dir)
    try s.reload(importerHome: tempDir("imp"))
    check(s.setMark(.pick, for: "img_0002"), "marked")
    try ExifTags.write(url, orientation: 6)
    s.adoptEdited(["img_0002"])
    try s.reload(importerHome: tempDir("imp"))
    check(s.marks["img_0002"] == .pick, "mark kept after Fuji Keep's edit")
    makeJPEG(url, width: 64, height: 48)           // someone else replaced the file
    try s.reload(importerHome: tempDir("imp"))
    check(s.marks["img_0002"] == nil, "a different file clears it")
}

// FUJI_KEEP_TEST_PHOTO=/path/to/a.JPG: the same on a copy of a camera's own JPEG, for its maker's note (which generated
// photos don't have). The photo itself is only read, to make the copy.
if let path = ProcessInfo.processInfo.environment["FUJI_KEEP_TEST_PHOTO"] {
    test("a copy of \((path as NSString).lastPathComponent): every property written and undone") {
        let url = tempDir("photo").appendingPathComponent("COPY.JPG")
        try fm.copyItem(at: URL(fileURLWithPath: path), to: url)
        func all() -> [CFString: Any] {
            let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
            return CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]
        }
        func notes() -> [String: NSObject] {
            Dictionary(uniqueKeysWithValues: all().filter { ($0.key as String).hasPrefix("{Maker") }.map { ($0.key as String, $0.value as! NSObject) })
        }
        let picture = pixels(url), note = notes(), start = ExifTags.read(url)
        print("     maker's notes: \(note.keys.sorted()), properties: \(start?.values.count ?? 0)")
        let new: [PhotoProperty: PropertyValue] = [.make: .text("Kodak"), .model: .text("Charmera"), .lens: .text("Test"), .aperture: .number(5.6),
            .shutter: .number(1.0 / 30), .iso: .number(800), .bias: .number(-0.7), .focal: .number(18.3), .focal35: .number(28),
            .taken: .date("2025:01:02 03:04:05"), .coordinates: .coordinates(latitude: 48.8584, longitude: 2.2945), .altitude: .number(35.5),
            .artist: .text("Élodie"), .copyright: .text("©"), .caption: .text("Test")]
        let before = try ExifTags.write(url, orientation: 6, set: new)
        check(new.allSatisfy { $0.value.matches(ExifTags.read(url)?.values[$0.key]) }, "all written in one go")
        check(notes() == note && pixels(url) == picture, "maker's note and picture as they were")
        try ExifTags.restore(url, to: before, touched: Set(new.keys), turned: true)
        let back = ExifTags.read(url)
        check(PhotoProperty.allCases.allSatisfy { p in start?.values[p].map { $0.matches(back?.values[p]) } ?? (back?.values[p] == nil) }, "all undone")
        check(notes() == note && pixels(url) == picture, "and still as they were")
    }
}

try? fm.removeItem(at: runRoot)
print("\n\(passed) checks passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
