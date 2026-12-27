// The photo properties Fuji Keep can edit: what each is called, how it is read from a JPEG, shown, typed and written.
// Only standard EXIF, TIFF and GPS tags that every reader knows. The maker's own note (Fujifilm's, for example) is not
// here: rewriting it can break it, so it is copied as it is (see ExifBlock.swift).
import Foundation
import ImageIO

/// What a property holds, as it is stored: equal values are equal tags.
enum PropertyValue: Equatable, Sendable {
    case text(String)
    case number(Double)
    /// "2026:12:24 16:02:11": the camera's clock, with no time zone, as EXIF keeps it.
    case date(String)
    case coordinates(latitude: Double, longitude: Double)

    /// The same value once written and read back: EXIF stores numbers as fractions, so not to the last digit.
    func matches(_ other: PropertyValue?) -> Bool {
        switch (self, other) {
        case let (.number(a), .number(b)?): return abs(a - b) <= max(abs(a) * 0.002, 0.000_001)
        case let (.coordinates(a, b), .coordinates(c, d)?): return abs(a - c) < 0.000_05 && abs(b - d) < 0.000_05
        default: return self == other
        }
    }
}

enum PhotoProperty: String, CaseIterable, Identifiable, Sendable {
    case make, model, lens
    case aperture, shutter, iso, bias, focal, focal35
    case taken
    case coordinates, altitude
    case artist, copyright, caption

    enum Group: String, CaseIterable, Identifiable, Sendable {
        case camera = "Camera", exposure = "Exposure", photo = "Photo", location = "Location", credit = "Credit"
        var id: String { rawValue }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .make, .model, .lens: return .camera
        case .aperture, .shutter, .iso, .bias, .focal, .focal35: return .exposure
        case .taken: return .photo
        case .coordinates, .altitude: return .location
        case .artist, .copyright, .caption: return .credit
        }
    }

    /// Always listed, recorded or not: the ones a camera like the Kodak Charmera leaves out.
    var isDefault: Bool { group == .camera }

    var label: String {
        switch self {
        case .make: return "Make"
        case .model: return "Model"
        case .lens: return "Lens"
        case .aperture: return "Aperture"
        case .shutter: return "Shutter"
        case .iso: return "ISO"
        case .bias: return "Exposure"
        case .focal: return "Focal length"
        case .focal35: return "35 mm equiv."
        case .taken: return "Taken"
        case .coordinates: return "Coordinates"
        case .altitude: return "Altitude"
        case .artist: return "Artist"
        case .copyright: return "Copyright"
        case .caption: return "Description"
        }
    }

    /// The name in the Add Property list, where there is room for all of it.
    var title: String {
        switch self {
        case .bias: return "Exposure compensation"
        case .focal35: return "Focal length in 35 mm"
        case .taken: return "Date taken"
        default: return label
        }
    }

    /// Other words someone may search for.
    private var keywords: String {
        switch self {
        case .make: return "brand manufacturer"
        case .model: return "camera"
        case .lens: return "objective"
        case .aperture: return "f-number fnumber f-stop"
        case .shutter: return "exposure time speed"
        case .iso: return "sensitivity"
        case .bias: return "ev bias"
        case .focal: return "mm zoom"
        case .focal35: return "equivalent full frame crop"
        case .taken: return "time original"
        case .coordinates: return "gps location latitude longitude place map"
        case .altitude: return "gps location height elevation"
        case .artist: return "author photographer creator credit"
        case .copyright: return "rights credit licence license"
        case .caption: return "caption comment"
        }
    }

    /// Every word typed starts a word of the name, the group or the keywords.
    func found(by query: String) -> Bool {
        func words(_ s: String) -> [String] {
            s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let mine = words("\(title) \(label) \(group.rawValue) \(keywords)")
        return words(query).allSatisfy { q in mine.contains { $0.hasPrefix(q) } }
    }

    /// Shown under a field whose text can't be used.
    var hint: String {
        switch self {
        case .aperture: return "A number, like 2.8"
        case .shutter: return "Seconds, like 1/250 or 2"
        case .iso: return "A whole number up to 65535"
        case .bias: return "A number, like −0.7"
        case .focal: return "Millimetres, like 35"
        case .focal35: return "Whole millimetres, like 53"
        case .taken: return "Like \(PhotoProperty.dateText("2026:12:24 16:02:11") ?? "2026-12-24 16:02:11")"
        case .coordinates: return "Like 48.8584, 2.2945"
        case .altitude: return "Metres, like 35"
        default: return ""
        }
    }

    // MARK: Showing and typing

    func display(_ v: PropertyValue) -> String {
        func short(_ n: Double, _ places: Int) -> String {
            var s = String(format: "%.\(places)f", n)
            if s.contains(".") { while s.hasSuffix("0") { s.removeLast() }; if s.hasSuffix(".") { s.removeLast() } }
            return s == "-0" ? "0" : s
        }
        switch v {
        case .text(let s): return s
        case .date(let d): return PhotoProperty.dateText(d) ?? d
        case let .coordinates(lat, lon): return String(format: "%.5f, %.5f", lat, lon)
        case .number(let n):
            switch self {
            case .aperture: return ExifFormat.aperture(n)
            // A third of a second is 0.3 s on every camera, not 1/3; under that, a fraction.
            case .shutter: return n > 0.26 && n < 1 ? "\(short(n, 2)) s" : ExifFormat.shutter(n)
            case .bias: return ExifFormat.bias(n)
            case .focal, .focal35: return "\(short(n, 1)) mm"
            case .altitude: return "\(short(n, 1)) m"
            default: return short(n, 0)
            }
        }
    }

    /// What stands before and after the number: part of the row, not of what is typed.
    var unit: (before: String, after: String) {
        switch self {
        case .aperture: return ("ƒ/", "")
        case .shutter: return ("", "s")
        case .bias: return ("", "EV")
        case .focal, .focal35: return ("", "mm")
        case .altitude: return ("", "m")
        default: return ("", "")
        }
    }

    /// The value as its field holds it: `display` without the unit.
    func typed(_ v: PropertyValue) -> String {
        var s = display(v)
        if s.hasPrefix(unit.before) { s.removeFirst(unit.before.count) }
        if !unit.after.isEmpty, s.hasSuffix(" " + unit.after) { s.removeLast(unit.after.count + 1) }
        return s
    }

    /// Shown in a field with nothing in it yet.
    var example: String {
        switch self {
        case .aperture: return "2.8"
        case .shutter: return "1/250"
        case .iso: return "400"
        case .bias: return "−0.7"
        case .focal: return "35"
        case .focal35: return "53"
        case .taken: return PhotoProperty.dateText("2026:12:24 16:02:11") ?? ""
        case .coordinates: return "48.8584, 2.2945"
        case .altitude: return "35"
        case .artist: return "Name"
        case .copyright: return "© Name"
        case .make, .model, .lens, .caption: return "None"
        }
    }

    /// What was typed, as a value to write. nil: it can't be one (see `hint`). Units and a decimal comma are fine.
    func parse(_ typed: String) -> PropertyValue? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        func number(dropping units: [String] = [], in range: ClosedRange<Double>, whole: Bool = false) -> PropertyValue? {
            var s = t.lowercased().replacingOccurrences(of: "−", with: "-")
            for u in units where s.hasPrefix(u) { s.removeFirst(u.count); break }
            for u in units where s.hasSuffix(u) { s.removeLast(u.count); break }
            guard let n = PhotoProperty.plain(s), range.contains(n), !whole || n == n.rounded() else { return nil }
            return .number(n)
        }
        switch self {
        case .make, .model, .lens, .artist, .copyright, .caption: return .text(t)
        case .aperture: return number(dropping: ["ƒ/", "f/", "ƒ", "f"], in: 0.5...256)
        case .iso: return number(dropping: ["iso"], in: 1...65535, whole: true)
        case .bias: return number(dropping: ["ev"], in: -20...20)
        case .focal: return number(dropping: ["mm"], in: 0.1...10_000)
        case .focal35: return number(dropping: ["mm"], in: 1...65535, whole: true)
        case .altitude: return number(dropping: ["m"], in: -12_000...100_000)
        case .shutter:
            var s = t.lowercased()
            for u in ["seconds", "second", "sec", "s", "\""] where s.hasSuffix(u) { s.removeLast(u.count); break }
            let parts = s.split(separator: "/", omittingEmptySubsequences: false).map { PhotoProperty.plain(String($0)) }
            guard let top = parts.first ?? nil else { return nil }
            if parts.count == 1 { return top > 0 && top <= 86_400 ? .number(top) : nil }
            guard parts.count == 2, let bottom = parts[1], bottom > 0, top > 0, top / bottom <= 86_400 else { return nil }
            return .number(top / bottom)
        case .taken: return PhotoProperty.exifDate(t).map { .date($0) }
        case .coordinates: return PhotoProperty.coordinates(t)
        }
    }

    /// A number as typed, with a point or a comma; nothing Double would read that a person wouldn't write ("nan", "0x1").
    private static func plain(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty, t.allSatisfy({ ("0"..."9").contains($0) || $0 == "." || $0 == "-" || $0 == "+" }) else { return nil }
        return Double(t)
    }

    /// "48.8584, 2.2945" or, as Maps copies it, "48.8584° N, 2.2945° E".
    private static func coordinates(_ s: String) -> PropertyValue? {
        let halves = s.uppercased().replacingOccurrences(of: "−", with: "-").split(separator: ",", omittingEmptySubsequences: false)
        guard halves.count == 2 else { return nil }
        func degrees(_ h: Substring, _ positive: Character, _ negative: Character, _ limit: Double) -> Double? {
            var t = h.trimmingCharacters(in: .whitespaces)
            var sign = 1.0
            if let last = t.last, last == positive || last == negative { sign = last == negative ? -1 : 1; t.removeLast() }
            t = t.trimmingCharacters(in: CharacterSet(charactersIn: "° "))
            guard let n = plain(t), abs(n) <= limit else { return nil }
            return n * sign
        }
        guard let lat = degrees(halves[0], "N", "S", 90), let lon = degrees(halves[1], "E", "W", 180) else { return nil }
        return .coordinates(latitude: lat, longitude: lon)
    }

    /// EXIF dates have no time zone: read and shown in one fixed zone, so no clock change moves them.
    private static func formatter(_ set: (DateFormatter) -> Void) -> DateFormatter {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        set(f)
        return f
    }
    private static func fixed(_ format: String) -> DateFormatter {
        formatter { $0.locale = Locale(identifier: "en_US_POSIX"); $0.calendar = Calendar(identifier: .gregorian); $0.dateFormat = format }
    }

    /// The person's own order and clock, in digits so the whole of it fits the field: 12/24/2026, 4:02:11 PM.
    private static var shown: DateFormatter { formatter { $0.setLocalizedDateFormatFromTemplate("yyyyMMddjmmss") } }

    static func dateText(_ exif: String) -> String? {
        guard let d = fixed("yyyy:MM:dd HH:mm:ss").date(from: exif) else { return nil }
        return shown.string(from: d)
            .replacingOccurrences(of: "\u{202F}", with: " ")
    }

    private static func exifDate(_ typed: String) -> String? {
        let styles: [DateFormatter.Style] = [.medium, .short]
        var all = ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy:MM:dd HH:mm:ss"].map(fixed) + [shown]
        for d in styles { for t in styles { all.append(formatter { $0.dateStyle = d; $0.timeStyle = t }) } }
        // The system writes a narrow space before PM; a person types a plain one.
        let narrow = typed.replacingOccurrences(of: " (?=[AaPp]\\.?[Mm])", with: "\u{202F}", options: .regularExpression)
        for f in all {
            for t in [typed, narrow] {
                guard let d = f.date(from: t) else { continue }
                let exif = fixed("yyyy:MM:dd HH:mm:ss").string(from: d)
                // "24/12/26" read by a pattern with a four-digit year is the year 26.
                guard let year = Int(exif.prefix(4)), year >= 1826, year < 2200 else { continue }
                return exif
            }
        }
        return nil
    }

    // MARK: Reading and writing

    /// From what ImageIO reads in a file; nil when it isn't recorded (or is blank, as cameras leave Artist).
    func read(_ p: [CFString: Any]) -> PropertyValue? {
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let gps = p[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        func text(_ v: Any?) -> PropertyValue? {
            let t = (v as? String)?.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            return t?.isEmpty == false ? .text(t!) : nil
        }
        // A photo with no camera tags at all: ImageIO gives a name or a caption only under IPTC's words for them.
        let iptc = p[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        func num(_ v: Any?) -> Double? {
            let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
            return n?.isFinite == true ? n : nil
        }
        func number(_ v: Any?) -> PropertyValue? { num(v).map { .number($0) } }
        switch self {
        case .make: return text(tiff[kCGImagePropertyTIFFMake])
        case .model: return text(tiff[kCGImagePropertyTIFFModel])
        case .lens: return text(exif[kCGImagePropertyExifLensModel])
        case .aperture: return number(exif[kCGImagePropertyExifFNumber])
        case .shutter: return number(exif[kCGImagePropertyExifExposureTime])
        case .iso: return number((exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first)
        case .bias: return number(exif[kCGImagePropertyExifExposureBiasValue])
        case .focal: return number(exif[kCGImagePropertyExifFocalLength])
        case .focal35: return number(exif[kCGImagePropertyExifFocalLenIn35mmFilm])
        case .taken:
            guard case .text(let d)? = text(exif[kCGImagePropertyExifDateTimeOriginal]) else { return nil }
            return .date(d)
        case .coordinates:
            guard let lat = num(gps[kCGImagePropertyGPSLatitude]), let lon = num(gps[kCGImagePropertyGPSLongitude]) else { return nil }
            let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S", west = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W"
            return .coordinates(latitude: south ? -abs(lat) : lat, longitude: west ? -abs(lon) : lon)
        case .altitude:
            guard let m = num(gps[kCGImagePropertyGPSAltitude]) else { return nil }
            return .number(num(gps[kCGImagePropertyGPSAltitudeRef]) == 1 ? -abs(m) : m)
        case .artist: return text(tiff[kCGImagePropertyTIFFArtist]) ?? text((iptc[kCGImagePropertyIPTCByline] as? [Any])?.first ?? iptc[kCGImagePropertyIPTCByline])
        case .copyright: return text(tiff[kCGImagePropertyTIFFCopyright])
        case .caption: return text(tiff[kCGImagePropertyTIFFImageDescription]) ?? text(iptc[kCGImagePropertyIPTCCaptionAbstract])
        }
    }

    /// The tags to change in the file for a value, or to take away for nil. `has` says whether the file has a tag, for
    /// the second one some settings are also kept in: kept in step, never added.
    func edits(_ v: PropertyValue?, has: (ExifDirectory, UInt16) -> Bool) -> [ExifEdit] {
        func edit(_ d: ExifDirectory, _ tag: UInt16, _ value: ExifValue?) -> ExifEdit { ExifEdit(directory: d, tag: tag, value: value) }
        func also(_ d: ExifDirectory, _ tag: UInt16, _ value: ExifValue?) -> [ExifEdit] { has(d, tag) ? [edit(d, tag, value)] : [] }
        var text: String?, n: Double?
        switch v {
        case .text(let s)?, .date(let s)?: text = s
        case .number(let x)?: n = x
        default: break
        }
        let string = text.map { ExifValue.text($0) }, whole = n.map { ExifValue.short(Int($0)) }
        switch self {
        case .make: return [edit(.main, 0x010F, string)]
        case .model: return [edit(.main, 0x0110, string)]
        case .caption: return [edit(.main, 0x010E, string)]
        case .artist: return [edit(.main, 0x013B, string)]
        case .copyright: return [edit(.main, 0x8298, string)]
        case .lens: return [edit(.exif, 0xA434, string)]
        case .taken: return [edit(.exif, 0x9003, string)]
        // The same setting on EXIF's logarithmic scale comes second.
        case .aperture: return [edit(.exif, 0x829D, n.map { .fractions([$0]) })] + also(.exif, 0x9202, n.map { .fractions([max(0, 2 * log2($0))]) })
        case .shutter: return [edit(.exif, 0x829A, n.map { .fractions([$0]) })] + also(.exif, 0x9201, n.map { .signedFraction(-log2($0)) })
        case .iso:
            let long = n.map { ExifValue.long(Int($0)) }
            return [edit(.exif, 0x8827, whole)] + also(.exif, 0x8831, long) + also(.exif, 0x8832, long)
        case .bias: return [edit(.exif, 0x9204, n.map { .signedFraction($0) })]
        case .focal: return [edit(.exif, 0x920A, n.map { .fractions([$0]) })]
        case .focal35: return [edit(.exif, 0xA405, whole)]
        case .coordinates:
            var lat: Double?, lon: Double?
            if case let .coordinates(a, b)? = v { lat = a; lon = b }
            // Degrees, minutes and seconds, the seconds to a ten-thousandth: about 3 mm on the ground.
            func dms(_ x: Double) -> ExifValue {
                let total = (abs(x) * 36_000_000).rounded()
                return .fractions([(total / 36_000_000).rounded(.down), (total / 600_000).rounded(.down).truncatingRemainder(dividingBy: 60),
                                   total.truncatingRemainder(dividingBy: 600_000) / 10_000])
            }
            return [edit(.gps, 1, lat.map { .text($0 < 0 ? "S" : "N") }), edit(.gps, 2, lat.map(dms)),
                    edit(.gps, 3, lon.map { .text($0 < 0 ? "W" : "E") }), edit(.gps, 4, lon.map(dms))]
        case .altitude: return [edit(.gps, 5, n.map { .bytes([$0 < 0 ? 1 : 0]) }), edit(.gps, 6, n.map { .fractions([abs($0)]) })]
        }
    }

    /// Its names in XMP, where other apps keep a second copy.
    var xmpNames: [String] {
        switch self {
        case .make: return ["tiff:Make"]
        case .model: return ["tiff:Model"]
        case .lens: return ["exifEX:LensModel", "aux:Lens"]
        case .aperture: return ["exif:FNumber", "exif:ApertureValue"]
        case .shutter: return ["exif:ExposureTime", "exif:ShutterSpeedValue"]
        case .iso: return ["exif:ISOSpeedRatings", "exifEX:PhotographicSensitivity", "exifEX:RecommendedExposureIndex"]
        case .bias: return ["exif:ExposureBiasValue"]
        case .focal: return ["exif:FocalLength"]
        case .focal35: return ["exif:FocalLengthIn35mmFilm"]
        case .taken: return ["exif:DateTimeOriginal", "photoshop:DateCreated"]
        case .coordinates: return ["exif:GPSLatitude", "exif:GPSLongitude"]
        case .altitude: return ["exif:GPSAltitude", "exif:GPSAltitudeRef"]
        case .artist: return ["dc:creator", "tiff:Artist"]
        case .copyright: return ["dc:rights", "tiff:Copyright"]
        case .caption: return ["dc:description", "tiff:ImageDescription"]
        }
    }
}

// MARK: - Changes not saved yet

/// What the selected photos have for each property: one value, or several different ones.
struct SharedProperties: Equatable, Sendable {
    enum Value: Equatable, Sendable { case one(PropertyValue), several }
    var values: [PhotoProperty: Value] = [:]

    /// A property only some of the photos have counts as several values.
    static func of(_ photos: [[PhotoProperty: PropertyValue]]) -> SharedProperties {
        guard let first = photos.first else { return SharedProperties() }
        var out = SharedProperties()
        for p in PhotoProperty.allCases {
            let all = photos.map { $0[p] }
            guard all.contains(where: { $0 != nil }) else { continue }
            if let v = first[p], all.allSatisfy({ v.matches($0) }) { out.values[p] = .one(v) } else { out.values[p] = .several }
        }
        return out
    }

    /// The text its field starts from.
    func text(_ p: PhotoProperty) -> String {
        if case .one(let v)? = values[p] { return p.typed(v) }
        return ""
    }
}

/// What was typed for one photo (or one selection) and not written yet.
struct PropertyDraft: Equatable, Sendable {
    let folder: String
    let ids: [String]
    private(set) var texts: [PhotoProperty: String] = [:]
    /// Rows added with Add Property, listed even while empty.
    private(set) var added: Set<PhotoProperty> = []
    /// Recorded properties to take out of the file. Their rows stay listed, struck through, until that is saved.
    private(set) var removed: Set<PhotoProperty> = []

    init(folder: String, ids: [String]) { self.folder = folder; self.ids = ids }

    var isEmpty: Bool { added.isEmpty && !hasEdits }
    /// More than a row added and left empty.
    var hasEdits: Bool { !texts.isEmpty || !removed.isEmpty }

    mutating func add(_ p: PhotoProperty) { added.insert(p) }

    /// Deletes a property: a row that was only added goes at once, a recorded value when it is saved.
    mutating func remove(_ p: PhotoProperty, recorded: SharedProperties) {
        revert(p)
        if recorded.values[p] != nil { removed.insert(p) }
    }

    /// Typing the recorded value back is no change.
    mutating func type(_ text: String, for p: PhotoProperty, recorded: SharedProperties) {
        removed.remove(p)
        if recorded.values[p] != .several, text == recorded.text(p) { texts[p] = nil } else { texts[p] = text }
    }

    mutating func revert(_ p: PhotoProperty) { texts[p] = nil; added.remove(p); removed.remove(p) }

    /// When a field is left: the text as Fuji Keep writes it ("f/2.80" becomes "2.8"). An empty field over several
    /// different values means they stay; an emptied field over one value deletes it.
    mutating func tidy(_ p: PhotoProperty, recorded: SharedProperties) {
        guard let t = texts[p] else { return }
        if blank(t) {
            texts[p] = nil
            if case .one? = recorded.values[p] { removed.insert(p) }
        } else if let v = p.parse(t) {
            type(p.typed(v), for: p, recorded: recorded)
        }
    }

    private func blank(_ t: String) -> Bool { t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The text can't be a value of this property.
    func isInvalid(_ p: PhotoProperty) -> Bool { texts[p].map { !blank($0) && p.parse($0) == nil } ?? false }

    /// The properties Save would change.
    func changes(from recorded: SharedProperties) -> [PhotoProperty] {
        PhotoProperty.allCases.filter { p in
            if removed.contains(p) { return recorded.values[p] != nil }
            guard let t = texts[p] else { return false }
            if blank(t) { return recorded.values[p] != nil && recorded.values[p] != .several }
            return true
        }
    }

    /// What to write and what to take away; nil while a field holds something that can't be written.
    func edit(from recorded: SharedProperties) -> (set: [PhotoProperty: PropertyValue], remove: Set<PhotoProperty>)? {
        var set: [PhotoProperty: PropertyValue] = [:], remove: Set<PhotoProperty> = []
        for p in changes(from: recorded) {
            if removed.contains(p) || blank(texts[p] ?? "") { remove.insert(p); continue }
            guard let v = p.parse(texts[p] ?? "") else { return nil }
            set[p] = v
        }
        return (set, remove)
    }
}
