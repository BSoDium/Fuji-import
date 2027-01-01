// Changes tags in a JPEG and copies every other byte as it was. ImageIO's own way of doing this rebuilds the whole
// Exif block, and on a Fujifilm X-T4 file that drops 52 KB the camera keeps there without any tag pointing at it.
// Here nothing moves but what is changed: the maker's note, that data and all other tags stay at the same place in the
// block, since a maker's note may refer to them by position.
import Foundation

enum ExifError: Error, Equatable {
    /// Not a JPEG, or one whose tags don't follow the format.
    case malformed
    /// The Exif block (64 KB at most) has no room for what is added.
    case full
}

/// The tag directories Fuji Keep changes. A photo's main one points at the other two.
enum ExifDirectory: Hashable, Sendable { case main, exif, gps }

/// One tag to write, or to take away.
struct ExifEdit: Equatable, Sendable {
    let directory: ExifDirectory
    let tag: UInt16
    var value: ExifValue?
}

enum ExifValue: Equatable, Sendable {
    case text(String), short(Int), long(Int), bytes([UInt8])
    case fractions([Double])
    case signedFraction(Double)
}

/// The TIFF structure inside a JPEG's Exif segment.
struct ExifBlock {
    struct Entry: Equatable {
        let tag: UInt16
        var type: UInt16
        var count: Int
        var data: [UInt8]
        /// Where the value is in the block; nil when it sits in the directory itself (4 bytes or fewer).
        var at: Int?
    }
    struct Directory { var at: Int?; var entries: [Entry]; var next: Int; var grew = false }

    /// A JPEG segment holds 65535 bytes, its length and "Exif\0\0" included.
    static let limit = 65_527
    private static let sizes: [UInt16: Int] = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8]
    private static let pointers: [(tag: UInt16, to: ExifDirectory)] = [(0x8769, .exif), (0x8825, .gps)]
    private static let makerNote: UInt16 = 0x927C, version: UInt16 = 0x9000

    private(set) var bytes: [UInt8]
    private let little: Bool
    private(set) var directories: [ExifDirectory: Directory] = [:]
    /// How many tags (or directories) use each byte, and which unused bytes are known to be free: ones given up here, and
    /// gaps of nothing but zeros. Unused bytes that hold something are somebody's, and are left alone.
    private var users: [UInt8]
    private var free: [Bool]

    /// An empty block, for a photo with no tags.
    init() {
        bytes = [0x49, 0x49, 0x2A, 0, 0, 0, 0, 0]
        little = true
        users = [UInt8](repeating: 1, count: 8)
        free = [Bool](repeating: false, count: 8)
        directories[.main] = Directory(at: nil, entries: [], next: 0)
    }

    init(_ block: [UInt8]) throws {
        guard block.count >= 14, block.count <= Self.limit else { throw ExifError.malformed }
        bytes = block
        switch (block[0], block[1]) {
        case (0x49, 0x49): little = true
        case (0x4D, 0x4D): little = false
        default: throw ExifError.malformed
        }
        users = [UInt8](repeating: 0, count: block.count)
        free = [Bool](repeating: false, count: block.count)
        guard number(2, 2) == 42 else { throw ExifError.malformed }
        try use(0..<8)
        let main = try read(number(4, 4))
        directories[.main] = main
        for (tag, to) in Self.pointers {
            if let e = main.entries.first(where: { $0.tag == tag }) { directories[to] = try read(value(e)) }
        }
        // Read only to know which bytes they use: the interoperability directory, then the thumbnail's.
        if let e = directories[.exif]?.entries.first(where: { $0.tag == 0xA005 }) { _ = try read(value(e)) }
        if main.next != 0 {
            let thumb = try read(main.next)
            if let at = thumb.entries.first(where: { $0.tag == 0x0201 }), let n = thumb.entries.first(where: { $0.tag == 0x0202 }) {
                try use(value(at)..<(value(at) + value(n)))
            }
        }
        var i = 0
        while i < bytes.count {
            guard users[i] == 0 else { i += 1; continue }
            var end = i
            while end < bytes.count, users[end] == 0 { end += 1 }
            if bytes[i..<end].allSatisfy({ $0 == 0 }) { for j in i..<end { free[j] = true } }
            i = end
        }
    }

    // MARK: Reading

    private func number(_ at: Int, _ size: Int) -> Int {
        guard at >= 0, at + size <= bytes.count else { return 0 }
        return Self.number(bytes[at..<(at + size)], little)
    }
    private static func number(_ b: ArraySlice<UInt8>, _ little: Bool) -> Int {
        (little ? Array(b.reversed()) : Array(b)).reduce(0) { $0 << 8 | Int($1) }
    }
    private func pack(_ n: Int, _ size: Int) -> [UInt8] {
        let big = (0..<size).map { UInt8(truncatingIfNeeded: n >> (8 * (size - 1 - $0))) }
        return little ? big.reversed() : big
    }
    /// A pointer or a size: one short or long.
    private func value(_ e: Entry) -> Int { Self.number(e.data[...], little) }

    private mutating func use(_ r: Range<Int>) throws {
        guard r.lowerBound >= 0, r.upperBound <= bytes.count else { throw ExifError.malformed }
        for i in r { users[i] = min(users[i], 254) + 1; free[i] = false }
    }

    private mutating func read(_ at: Int) throws -> Directory {
        guard at >= 8, at + 2 <= bytes.count else { throw ExifError.malformed }
        let n = number(at, 2), end = at + 2 + 12 * n
        guard end + 4 <= bytes.count else { throw ExifError.malformed }
        try use(at..<(end + 4))
        var entries: [Entry] = []
        for i in 0..<n {
            let p = at + 2 + 12 * i
            let type = UInt16(number(p + 2, 2)), count = number(p + 4, 4)
            guard let unit = Self.sizes[type], count <= bytes.count else { throw ExifError.malformed }
            let size = unit * count
            if size <= 4 {
                entries.append(Entry(tag: UInt16(number(p, 2)), type: type, count: count, data: Array(bytes[(p + 8)..<(p + 8 + size)]), at: nil))
            } else {
                let v = number(p + 8, 4)
                guard v >= 8, v + size <= bytes.count else { throw ExifError.malformed }
                try use(v..<(v + size))
                entries.append(Entry(tag: UInt16(number(p, 2)), type: type, count: count, data: Array(bytes[v..<(v + size)]), at: v))
            }
        }
        return Directory(at: at, entries: entries, next: number(end, 4))
    }

    // MARK: Changing

    /// Nothing is left in it that says anything about the photo.
    var isEmpty: Bool { directories[.main]?.entries.isEmpty ?? true }

    mutating func apply(_ edits: [ExifEdit]) throws {
        let start = self
        do { try change(edits, shrinkingBlanks: false) } catch ExifError.full {
            // Cameras keep long blank fields for a copyright line and a comment (768 bytes on an X-T4): a blank says
            // the same in one byte, and only when the room is needed.
            self = start
            try change(edits, shrinkingBlanks: true)
        }
    }

    private mutating func change(_ edits: [ExifEdit], shrinkingBlanks: Bool) throws {
        var moved: [(dir: ExifDirectory, tag: UInt16)] = []
        func isBlank(_ e: Entry) -> Bool { (e.type == 2 || e.tag == 0x9286) && e.data.count > 16 && e.data.dropFirst(e.tag == 0x9286 ? 8 : 0).allSatisfy { $0 == 0 || $0 == 0x20 } }
        if shrinkingBlanks {
            for d in [ExifDirectory.main, .exif] {
                for (i, e) in (directories[d]?.entries ?? []).enumerated() where isBlank(e) {
                    release(e)
                    var small = e
                    small.data = e.tag == 0x9286 ? Array(e.data.prefix(8)) : [0]
                    small.count = small.data.count
                    small.at = nil
                    directories[d]!.entries[i] = small
                    if small.data.count > 4 { moved.append((d, e.tag)) }
                }
            }
        }
        for edit in edits { put(edit, &moved) }
        // A block made here gets the Exif directory with its version that the format asks for.
        if directories[.main]!.at == nil, directories[.exif] == nil { directories[.exif] = Self.newExif }
        dropEmptyDirectories()
        guard !isEmpty else { return }
        // The pointers come and go with the directories they point at; their values are filled in last.
        for (tag, to) in Self.pointers {
            let has = directories[.main]!.entries.contains { $0.tag == tag }
            if directories[to] != nil, !has { insert(Entry(tag: tag, type: 4, count: 1, data: pack(0, 4), at: nil), in: .main) }
        }
        // A directory with more or fewer tags than before needs a table of another size.
        var tables: [(dir: ExifDirectory, old: Int?, size: Int)] = []
        for (d, dir) in directories where dir.grew || dir.at == nil {
            if let at = dir.at { release(at..<(at + 6 + 12 * number(at, 2))) }
            tables.append((d, dir.at, 6 + 12 * dir.entries.count))
        }
        // Whatever fits where it was goes back there first; the rest is placed from the largest down.
        var waiting: [(size: Int, store: (inout ExifBlock, Int) -> Void)] = []
        for t in tables {
            let store: (inout ExifBlock, Int) -> Void = { $0.directories[t.dir]!.at = $1 }
            if let old = t.old, claim(old, t.size) { store(&self, old) } else { waiting.append((t.size, store)) }
        }
        for m in moved {
            guard let i = directories[m.dir]?.entries.firstIndex(where: { $0.tag == m.tag }) else { continue }
            let e = directories[m.dir]!.entries[i]
            guard e.data.count > 4 else { continue }
            let store: (inout ExifBlock, Int) -> Void = { $0.directories[m.dir]!.entries[i].at = $1 }
            if let old = e.at, claim(old, e.data.count) { store(&self, old) } else { waiting.append((e.data.count, store)) }
        }
        for w in waiting.sorted(by: { $0.size > $1.size }) { let at = try place(w.size); w.store(&self, at) }
        for (tag, to) in Self.pointers {
            if let at = directories[to]?.at, let i = directories[.main]!.entries.firstIndex(where: { $0.tag == tag }) {
                directories[.main]!.entries[i].data = pack(at, 4)
                directories[.main]!.entries[i].type = 4
            }
        }
        for dir in directories.values { write(dir) }
        for i in 0..<4 { bytes[4 + i] = pack(directories[.main]!.at!, 4)[i] }
    }

    private mutating func put(_ edit: ExifEdit, _ moved: inout [(dir: ExifDirectory, tag: UInt16)]) {
        let d = edit.directory
        let i = directories[d]?.entries.firstIndex { $0.tag == edit.tag }
        guard let v = edit.value else {
            if let i { release(directories[d]!.entries[i]); directories[d]!.entries.remove(at: i); directories[d]!.grew = true }
            return
        }
        if directories[d] == nil {
            directories[d] = d == .exif ? Self.newExif : Directory(at: nil, entries: [], next: 0)
            if d == .gps { insert(Entry(tag: 0, type: 1, count: 4, data: [2, 3, 0, 0], at: nil), in: d) }
        }
        var (type, count, data): (UInt16, Int, [UInt8])
        switch v {
        case .text(let s): (type, data) = (2, Array(s.utf8) + [0]); count = data.count
        case .short(let n): (type, count, data) = (3, 1, pack(n, 2))
        case .long(let n): (type, count, data) = (4, 1, pack(n, 4))
        case .bytes(let b): (type, count, data) = (1, b.count, b)
        case .fractions(let all): (type, count, data) = (5, all.count, all.flatMap(fraction))
        case .signedFraction(let n): (type, count, data) = (10, 1, fraction(n))
        }
        let entry = Entry(tag: edit.tag, type: type, count: count, data: data, at: i.flatMap { directories[d]!.entries[$0].at })
        if let i {
            release(directories[d]!.entries[i])
            directories[d]!.entries[i] = entry
        } else {
            insert(entry, in: d)
        }
        if data.count > 4 { moved.append((d, edit.tag)) } else if let j = directories[d]!.entries.firstIndex(where: { $0.tag == edit.tag }) {
            directories[d]!.entries[j].at = nil
        }
    }

    private static let newExif = Directory(at: nil, entries: [Entry(tag: version, type: 7, count: 4, data: Array("0232".utf8), at: nil)], next: 0, grew: true)

    /// Tags are kept in ascending order, as the format asks.
    private mutating func insert(_ e: Entry, in d: ExifDirectory) {
        let i = directories[d]!.entries.firstIndex { $0.tag > e.tag } ?? directories[d]!.entries.count
        directories[d]!.entries.insert(e, at: i)
        directories[d]!.grew = true
    }

    /// A directory that holds nothing but its own version number goes, and the pointer to it. The Exif one stays as long as
    /// the main one has tags.
    private mutating func dropEmptyDirectories() {
        for (tag, d) in Self.pointers.reversed() {
            if d == .exif, directories[.main]!.entries.contains(where: { $0.tag != tag }) { continue }
            guard let dir = directories[d], dir.entries.allSatisfy({ $0.tag == (d == .exif ? Self.version : 0) }) else { continue }
            for e in dir.entries { release(e) }
            if let at = dir.at { release(at..<(at + 6 + 12 * number(at, 2))) }
            directories[d] = nil
            if let i = directories[.main]!.entries.firstIndex(where: { $0.tag == tag }) {
                directories[.main]!.entries.remove(at: i)
                directories[.main]!.grew = true
            }
        }
    }

    /// A fraction close enough to read back as the number: 1/250, 28/10, 5123/1000.
    private func fraction(_ n: Double) -> [UInt8] {
        if n > 0, n < 1, abs((1 / n).rounded() - 1 / n) < 0.001 / n { return pack(1, 4) + pack(Int((1 / n).rounded()), 4) }
        var scale = 1.0
        while scale < 1_000_000, abs((n * scale).rounded() - n * scale) > 1e-6, abs(n) * scale * 10 < 2_000_000_000 { scale *= 10 }
        return pack(Int((n * scale).rounded()), 4) + pack(Int(scale), 4)
    }

    // MARK: Room

    private mutating func release(_ e: Entry) { if let at = e.at { release(at..<(at + e.data.count)) } }

    private mutating func release(_ r: Range<Int>) {
        for i in r where users[i] > 0 {
            users[i] -= 1
            if users[i] == 0 { free[i] = true; bytes[i] = 0 }
        }
    }

    private mutating func claim(_ at: Int, _ size: Int) -> Bool {
        // `at` can be one past the end, when the block has an odd length.
        for i in at..<(at + size) where i < bytes.count && !free[i] { return false }
        guard at + size <= Self.limit else { return false }
        if at + size > bytes.count {
            let more = at + size - bytes.count
            bytes += [UInt8](repeating: 0, count: more)
            users += [UInt8](repeating: 0, count: more)
            free += [Bool](repeating: true, count: more)
        }
        for i in at..<(at + size) { users[i] = 1; free[i] = false }
        return true
    }

    /// The smallest free stretch that is large enough; past the end of the block when there is none.
    private mutating func place(_ size: Int) throws -> Int {
        var best: Range<Int>?, i = 0
        while i < bytes.count {
            guard free[i] else { i += 1; continue }
            var end = i
            while end < bytes.count, free[end] { end += 1 }
            let start = i + i % 2      // values start on an even byte
            if end - start >= size, best.map({ end - start < $0.count }) ?? true { best = start..<end }
            i = end
        }
        if let best, claim(best.lowerBound, size) { return best.lowerBound }
        var end = bytes.count
        while end > 8, free[end - 1] { end -= 1 }
        end += end % 2
        guard claim(end, size) else { throw ExifError.full }
        return end
    }

    private mutating func write(_ dir: Directory) {
        guard let at = dir.at else { return }
        var table = pack(dir.entries.count, 2)
        for e in dir.entries {
            table += pack(Int(e.tag), 2) + pack(Int(e.type), 2) + pack(e.count, 4)
            if let v = e.at {
                bytes.replaceSubrange(v..<(v + e.data.count), with: e.data)
                table += pack(v, 4)
            } else {
                table += e.data + [UInt8](repeating: 0, count: 4 - e.data.count)
            }
        }
        table += pack(dir.next, 4)
        bytes.replaceSubrange(at..<(at + table.count), with: table)
    }

    // MARK: Checking

    /// Whether everything but the edited tags is as in `old`: the same tags with the same values, the maker's note at the
    /// same place, and every byte no tag points at.
    func keeps(_ old: ExifBlock, except edits: [ExifEdit]) -> Bool {
        func kept(_ b: ExifBlock) -> [ExifDirectory: [Entry]] {
            var out: [ExifDirectory: [Entry]] = [:]
            for (d, dir) in b.directories {
                out[d] = dir.entries.compactMap { e in
                    if edits.contains(where: { $0.directory == d && $0.tag == e.tag }) { return nil }
                    if d == .main, Self.pointers.contains(where: { $0.tag == e.tag }) { return nil }
                    if (d == .exif && e.tag == Self.version) || (d == .gps && e.tag == 0) { return nil }     // comes with a new directory
                    var f = e
                    if e.tag != Self.makerNote { f.at = nil }
                    // A blank may have been shortened to make room.
                    if e.type == 2 || e.tag == 0x9286 {
                        while let last = f.data.last, last == 0 || last == 0x20 { f.data.removeLast() }
                        f.count = f.data.count
                    }
                    return f
                }
                if out[d]!.isEmpty { out[d] = nil }
            }
            return out
        }
        guard kept(self) == kept(old), directories[.main]?.next == old.directories[.main]?.next else { return false }
        for i in old.bytes.indices where old.users[i] == 0 && !old.free[i] {
            if i >= bytes.count || bytes[i] != old.bytes[i] { return false }
        }
        return true
    }
}

/// A JPEG as its header segments and the picture data after them.
struct JPEGFile {
    private struct Segment { let marker: UInt8; var body: [UInt8] }
    private var segments: [Segment] = []
    /// From the start of the picture data to the end of the file, whatever follows the picture included.
    private let picture: Data
    private static let exifMark = Array("Exif\0\0".utf8), xmpMark = Array("http://ns.adobe.com/xap/1.0/\0".utf8)

    init(_ d: Data) throws {
        let d = d.startIndex == 0 ? d : Data(d)
        guard d.count > 4, d[0] == 0xFF, d[1] == 0xD8 else { throw ExifError.malformed }
        var p = 2
        while true {
            guard p + 4 <= d.count, d[p] == 0xFF, d[p + 1] != 0xFF, d[p + 1] >= 0xC0 else { throw ExifError.malformed }
            if d[p + 1] == 0xDA { break }
            let n = Int(d[p + 2]) << 8 | Int(d[p + 3])
            guard n >= 2, p + 2 + n <= d.count else { throw ExifError.malformed }
            segments.append(Segment(marker: d[p + 1], body: [UInt8](d[(p + 4)..<(p + 2 + n)])))
            p += 2 + n
        }
        picture = d.subdata(in: p..<d.count)
    }

    private var exifIndex: Int? { segments.firstIndex { $0.marker == 0xE1 && $0.body.starts(with: Self.exifMark) } }

    /// The photographer's name as written in the file.
    var artist: String? {
        let e = (try? exif())??.directories[.main]?.entries.first { $0.tag == 0x013B && $0.type == 2 }
        return e.flatMap { String(bytes: $0.data.prefix { $0 != 0 }, encoding: .utf8) }
    }

    func exif() throws -> ExifBlock? { try exifIndex.map { try ExifBlock(Array(segments[$0].body.dropFirst(6))) } }

    /// Applies the edits. `xmpNames` are the same properties in the file's XMP text, if it has any: taken out there, so the
    /// photo doesn't say two things.
    mutating func apply(_ edits: [ExifEdit], xmpNames: [String]) throws {
        var block = try exif() ?? ExifBlock()
        // Whole segments (marker and length too), as a segment added or taken away changes the file by more than its body.
        let before = segments.reduce(0) { $0 + $1.body.count + 4 }
        try block.apply(edits)
        if let i = exifIndex {
            if block.isEmpty { segments.remove(at: i) } else { segments[i].body = Self.exifMark + block.bytes }
        } else if !block.isEmpty {
            // First, as Exif asks, or right after the JFIF header when there is one.
            segments.insert(Segment(marker: 0xE1, body: Self.exifMark + block.bytes), at: segments.first?.marker == 0xE0 ? 1 : 0)
        }
        for i in segments.indices where segments[i].marker == 0xE1 && segments[i].body.starts(with: Self.xmpMark) {
            segments[i].body = Self.xmpMark + Self.strip(xmpNames, from: Array(segments[i].body.dropFirst(Self.xmpMark.count)))
        }
        // A file with several pictures in it (MPF) records how long the first is.
        let delta = segments.reduce(0) { $0 + $1.body.count + 4 } - before
        if delta != 0 { try fixFirstPictureSize(by: delta) }
    }

    /// Takes properties out of an XMP packet, whether written as attributes or as elements. Works on the bytes in one pass
    /// per name: a camera's packet is mostly spaces (12 KB on an X-T4), where a regular expression takes minutes.
    private static func strip(_ names: [String], from packet: [UInt8]) -> [UInt8] {
        var b = packet
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) }
        func skipSpaces(_ from: Int) -> Int {
            var i = from
            while i < b.count, isSpace(b[i]) { i += 1 }
            return i
        }
        func find(_ what: [UInt8], from: Int) -> Int? {
            guard from >= 0, b.count >= what.count, from <= b.count - what.count else { return nil }
            return (from...(b.count - what.count)).first { i in b[i] == what[0] && b[i..<(i + what.count)].elementsEqual(what) }
        }
        /// Where the attribute whose name ends at `end` ends, its value included.
        func attribute(_ end: Int) -> Int? {
            var i = skipSpaces(end)
            guard i < b.count, b[i] == UInt8(ascii: "=") else { return nil }
            i = skipSpaces(i + 1)
            guard i < b.count, b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") else { return nil }
            return b[(i + 1)...].firstIndex(of: b[i]).map { $0 + 1 }
        }
        /// Where the element whose name ends at `end` ends, its closing tag included.
        func element(_ end: Int, _ name: [UInt8]) -> Int? {
            guard end < b.count, isSpace(b[end]) || b[end] == UInt8(ascii: "/") || b[end] == UInt8(ascii: ">") else { return nil }
            var i = end, quote: UInt8?
            while i < b.count {
                if let q = quote { if b[i] == q { quote = nil } }
                else if b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") { quote = b[i] }
                else if b[i] == UInt8(ascii: ">") { break }
                i += 1
            }
            guard i < b.count else { return nil }
            if b[i - 1] == UInt8(ascii: "/") { return i + 1 }
            guard let close = find(Array("</".utf8) + name, from: i) else { return nil }
            let last = skipSpaces(close + 2 + name.count)
            return last < b.count && b[last] == UInt8(ascii: ">") ? last + 1 : nil
        }
        for name in names.map({ Array($0.utf8) }) {
            var from = 1
            while let at = find(name, from: from) {
                from = at + name.count
                if b[at - 1] == UInt8(ascii: "<"), let end = element(from, name) {
                    b.removeSubrange((at - 1)..<end)
                    from = max(1, at - 1)
                } else if isSpace(b[at - 1]), let end = attribute(from) {
                    var start = at - 1
                    while start > 0, isSpace(b[start - 1]) { start -= 1 }
                    b.removeSubrange(start..<end)
                    from = max(1, start)
                }
            }
        }
        // The packet keeps its length, with spaces before its end mark, where XMP keeps its spare room.
        let mark = Array("<?xpacket end".utf8)
        if b.count < packet.count, var end = find(mark, from: 0) {
            while let next = find(mark, from: end + 1) { end = next }
            b.insert(contentsOf: [UInt8](repeating: 0x20, count: packet.count - b.count), at: end)
        }
        return b
    }

    /// A file with several pictures (MPF) says how long the first one is, and that grew or shrank with the edit: the
    /// number is corrected, and when it can't be found or doesn't make sense the write is refused rather than
    /// leaving a file whose second picture is out of step.
    private mutating func fixFirstPictureSize(by delta: Int) throws {
        guard let i = segments.firstIndex(where: { $0.marker == 0xE2 && $0.body.starts(with: Array("MPF\0".utf8)) }) else { return }
        var b = segments[i].body
        let t = 4
        guard b.count > t + 14 else { throw ExifError.malformed }
        let little = b[t] == 0x49
        func read(_ at: Int, _ size: Int) -> Int {
            guard at >= 0, at + size <= b.count else { return 0 }
            let s = Array(b[at..<(at + size)])
            return (little ? s.reversed() : s).reduce(0) { $0 << 8 | Int($1) }
        }
        let dir = t + read(t + 4, 4), n = read(dir, 2)
        var fixed = false
        for k in 0..<n where read(dir + 2 + 12 * k, 2) == 0xB002 {
            let at = t + read(dir + 2 + 12 * k + 8, 4) + 4
            let size = read(at, 4) + delta
            guard at + 4 <= b.count, size > delta, size > 0 else { throw ExifError.malformed }
            for j in 0..<4 { b[at + j] = UInt8(truncatingIfNeeded: size >> (little ? 8 * j : 8 * (3 - j))) }
            fixed = true
        }
        guard fixed else { throw ExifError.malformed }
        segments[i].body = b
    }

    var data: Data {
        var out = Data([0xFF, 0xD8])
        for s in segments {
            let n = s.body.count + 2
            out.append(contentsOf: [0xFF, s.marker, UInt8(n >> 8), UInt8(n & 0xFF)])
            out.append(contentsOf: s.body)
        }
        out.append(picture)
        return out
    }

    /// Whether only the edited tags differ from `old`: the picture, every other segment and the rest of the Exif block are
    /// the same bytes.
    func keeps(_ old: JPEGFile, except edits: [ExifEdit]) -> Bool {
        func others(_ f: JPEGFile) -> [[UInt8]] {
            f.segments.filter { s in
                !(s.marker == 0xE1 && (s.body.starts(with: Self.exifMark) || s.body.starts(with: Self.xmpMark)))
                    && !(s.marker == 0xE2 && s.body.starts(with: Array("MPF\0".utf8)))
            }.map { [$0.marker] + $0.body }
        }
        guard picture == old.picture, others(self) == others(old) else { return false }
        guard let new = try? exif() ?? ExifBlock(), let was = try? old.exif() ?? ExifBlock() else { return false }
        return new.keeps(was, except: edits)
    }
}
