// The demo library: generated X-T4-style photos to see every screen of Fuji Keep without a card or a real folder.
// Help ▸ Open Demo Library, or `open -a "Fuji Keep" --args --demo`. Everything lives in Fuji Keep's own folder
// (Application Support/FujiCull/Demo): its own photos, its own marks file, a pretend Trash folder and pretend
// Nextcloud states. Nothing outside that folder is ever read, marked or moved.
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum Demo {
    static var root: URL { AppSupport.dir.appendingPathComponent("Demo") }
    static var library: URL { root.appendingPathComponent("Demo Library") }
    static var trash: URL { root.appendingPathComponent("Trash") }
    static var marks: MarkStore { MarkStore(url: root.appendingPathComponent("marks.json")) }
    static var trashLog: TrashLog { TrashLog(url: root.appendingPathComponent("trash-log.jsonl")) }
    static var review: ReviewStore { ReviewStore(url: root.appendingPathComponent("sorted.json")) }
    /// 1,500 photos; FUJI_CULL_DEMO_COUNT makes a bigger one (the benchmarks, to look like a real library).
    static let photoCount = Int(ProcessInfo.processInfo.environment["FUJI_CULL_DEMO_COUNT"] ?? "") ?? 1500
    static let firstFrame = 2001
    /// Written last, so a library cut short (the app quit while making it) is made again. Hidden: never listed.
    private static let readyMarker = ".fuji-cull-demo-ready"
    private static let rootPath = root.standardizedFileURL.path + "/"

    static func isDemo(_ url: URL) -> Bool { url.standardizedFileURL.path.hasPrefix(rootPath) }
    static var isReady: Bool { FileManager.default.fileExists(atPath: library.appendingPathComponent(readyMarker).path) }

    // MARK: The pretend world

    enum Upload: String, CaseIterable, Identifiable {
        case uploaded = "All Uploaded", uploading = "Uploading", errors = "Upload Errors", local = "Not in a Cloud Folder"
        var id: String { rawValue }
    }

    /// What the demo pretends, read from any thread (the upload states are asked for off the main thread).
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var upload_ = Upload.uploaded
        private var since_ = Date()
        private var refuse_ = false
        private var ask_ = false
        var upload: Upload {
            get { lock.withLock { upload_ } }
            set { lock.withLock { upload_ = newValue; since_ = Date() } }
        }
        var since: Date { lock.withLock { since_ } }
        /// Every move is refused as macOS refuses one without permission.
        var refuseMoves: Bool {
            get { lock.withLock { refuse_ } }
            set { lock.withLock { refuse_ = newValue } }
        }
        /// The next move first asks for the folder, as the first move in a Nextcloud folder does.
        var askAccess: Bool {
            get { lock.withLock { ask_ } }
            set { lock.withLock { ask_ = newValue } }
        }
    }
    static let state = State()

    /// The pretend Nextcloud state of a demo file (nil for any other file: the real state is asked for). While
    /// "uploading", the newest frames are still going up and the share left shrinks to nothing over two minutes.
    static func cloudState(_ url: URL) -> CloudState? {
        guard url.path.hasPrefix(rootPath) || isDemo(url) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let i = frame(url) - firstFrame
        switch state.upload {
        case .uploaded: return .uploaded
        case .local: return .local
        case .errors: return i % 97 == 13 ? .error("The server refused the file (demo)") : .uploaded
        case .uploading:
            let left = max(0, 0.45 * (1 - Date().timeIntervalSince(state.since) / 120))
            let cutoff = Int(Double(photoCount) * (1 - left))
            return i >= cutoff ? (i % 3 == 0 ? .uploading : .waiting) : .uploaded
        }
    }

    private static func frame(_ url: URL) -> Int {
        Int(url.deletingPathExtension().lastPathComponent.filter(\.isNumber)) ?? 0
    }

    // MARK: Making the library

    /// One photo of the library: its name, when it was taken, which files it has, and how it looks.
    private struct Shot {
        let stem: String
        let date: Date
        var jpeg = true, raw = true, edit = false
        let hue: Double
        let portrait: Bool
        let blur: Int
        let subject: CGPoint
        /// The picture it shows: the frames of a burst share one, every other photo has its own.
        var scene = 0
    }

    /// Real sample photos for the demo (any JPEG, PNG or HEIC in this folder, such as free ones from pexels.com),
    /// so screenshots show a believable library. FUJI_CULL_DEMO_PHOTOS names another folder. Without photos the
    /// demo draws simple generated scenes. Never inside Demo/, which is wiped when the library is made again.
    static var photosFolder: URL {
        if let p = ProcessInfo.processInfo.environment["FUJI_CULL_DEMO_PHOTOS"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return AppSupport.dir.appendingPathComponent("DemoPhotos")
    }

    /// Whether real sample photos are given (otherwise the scenes are generated).
    static var usesSamplePhotos: Bool { !pool.isEmpty }

    /// The sample photos, decoded once at most 1800 px on the long side, in a fixed shuffled order.
    private static let pool: [CGImage] = {
        let exts: Set<String> = ["jpg", "jpeg", "png", "heic"]
        let urls = ((try? FileManager.default.contentsOfDirectory(at: photosFolder, includingPropertiesForKeys: nil)) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var images: [CGImage] = urls.compactMap { u in
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800] as CFDictionary)
        }
        var rng = SeededRandom(seed: 11)
        images.shuffle(using: &rng)
        return images
    }()

    /// Five days of shooting ending today: each day a few outings (a colour each), mostly single frames some seconds
    /// apart and a burst now and then (3 to 10 frames a second apart, one of them sharp, the rest softer). A few
    /// photos are JPEG or RAW only, and a few have an Affinity file beside them, as a real card and folder do.
    private static func shots(_ count: Int) -> [Shot] {
        var rng = SeededRandom(seed: 6)
        var out: [Shot] = []
        let cal = Calendar.current
        let days = 5
        let perDay = count / days
        for d in 0..<days {
            let day = cal.startOfDay(for: Date().addingTimeInterval(-Double(days - 1 - d) * 86_400))
            var t = day.addingTimeInterval(Double.random(in: 8...10, using: &rng) * 3600)
            let n = d == days - 1 ? count - perDay * (days - 1) : perDay
            var made = 0
            var hue = Double.random(in: 0...1, using: &rng)
            var scene = d * 1000
            while made < n {
                if made % 60 == 0 && made > 0 {     // a new outing: another place, another colour, an hour later
                    hue = (hue + Double.random(in: 0.15...0.4, using: &rng)).truncatingRemainder(dividingBy: 1)
                    t += Double.random(in: 1800...5400, using: &rng)
                }
                let burst = Double.random(in: 0...1, using: &rng) < 0.12
                let frames = burst ? min(n - made, Int.random(in: 3...10, using: &rng)) : 1
                let sharp = Int.random(in: 0..<frames, using: &rng)
                let subject = CGPoint(x: Double.random(in: 0.25...0.75, using: &rng), y: Double.random(in: 0.3...0.7, using: &rng))
                let portrait = !burst && Double.random(in: 0...1, using: &rng) < 0.12
                for f in 0..<frames {
                    let number = firstFrame + out.count
                    var s = Shot(stem: String(format: "DSCF%04d", number), date: t, hue: hue, portrait: portrait,
                                 blur: burst && f != sharp ? Int.random(in: 2...6, using: &rng) : 1,
                                 subject: CGPoint(x: subject.x + Double(f) * 0.01, y: subject.y), scene: scene)
                    let kind = Double.random(in: 0...1, using: &rng)
                    if kind < 0.01 { s.jpeg = false } else if kind < 0.03 { s.raw = false } else if kind < 0.04 { s.edit = true }
                    out.append(s)
                    // Frames of a burst a second apart; after its last frame a pause, so the next photo isn't stacked with it.
                    t += burst && f < frames - 1 ? 1 : Double.random(in: burst ? 20...90 : 6...75, using: &rng)
                }
                made += frames
                scene += 1
            }
        }
        return out
    }

    /// Makes the library from scratch (only ever Demo/, Fuji Keep's own folder), a few photos at a time on every
    /// core. `progress` is called now and then with how many photos are done.
    static func generate(count: Int = photoCount, progress: @escaping @Sendable (Int) -> Void) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let all = shots(count)
        let done = Tally()
        DispatchQueue.concurrentPerform(iterations: all.count) { i in
            do { try write(all[i]) } catch { done.fail(error) }
            let n = done.add()
            if n % 20 == 0 || n == all.count { progress(n) }
        }
        if let e = done.error { throw e }
        try Data().write(to: library.appendingPathComponent(readyMarker))
    }

    private static func write(_ s: Shot) throws {
        var files: [URL] = []
        if s.jpeg {
            let u = library.appendingPathComponent(s.stem + ".JPG")
            try jpeg(s, to: u)
            files.append(u)
        }
        if s.raw {
            // Not real RAW data. With a JPEG next to it the RAF is filler (the grid never opens it); alone, it holds
            // the picture as JPEG bytes, which ImageIO reads like the preview embedded in a real RAF.
            let u = library.appendingPathComponent(s.stem + ".RAF")
            if s.jpeg {
                try (Data("FUJIFILMCCD-RAW 0201FF383501".utf8) + Data(repeating: 0xA5, count: 16 * 1024)).write(to: u)
            } else {
                try jpeg(s, to: u)
            }
            files.append(u)
        }
        if s.edit {
            let u = library.appendingPathComponent(s.stem + ".afphoto")
            try Data("demo edit".utf8).write(to: u)
            files.append(u)
        }
        for u in files { try FileManager.default.setAttributes([.modificationDate: s.date], ofItemAtPath: u.path) }
    }

    /// A simple scene in the outing's colour: sky, a hill line, a bright subject, the frame number in a corner.
    private static func jpeg(_ s: Shot, to url: URL) throws {
        let photo = pool.isEmpty ? nil : pool[abs(s.scene) % pool.count]
        let portrait = photo.map { $0.height > $0.width } ?? s.portrait
        let (w, h) = portrait ? (800, 1200) : (1200, 800)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
        func color(_ hue: Double, _ sat: Double, _ bri: Double) -> CGColor {
            NSColor(hue: hue.truncatingRemainder(dividingBy: 1), saturation: sat, brightness: bri, alpha: 1).cgColor
        }
        if let photo {
            // A real picture, filled into the frame. A scene seen again is cropped differently, and the frames of a
            // burst drift a little, as a hand-held burst does.
            var rng = SeededRandom(seed: UInt64(truncatingIfNeeded: s.scene) &* 7919 &+ 3)
            let zoom = Double.random(in: 1.08...1.45, using: &rng)
            let fx = Double.random(in: 0...1, using: &rng), fy = Double.random(in: 0...1, using: &rng)
            let scale = max(Double(w) / Double(photo.width), Double(h) / Double(photo.height)) * zoom
            let dw = Double(photo.width) * scale, dh = Double(photo.height) * scale
            let drift = (s.subject.x - 0.5) * 30
            ctx.interpolationQuality = .high
            let x = min(0, max(Double(w) - dw, (Double(w) - dw) * fx + drift))      // never a gap at the edge
            ctx.draw(photo, in: CGRect(x: x, y: (Double(h) - dh) * fy, width: dw, height: dh))
        } else {
        let sky = CGGradient(colorsSpace: cs, colors: [color(s.hue, 0.35, 0.95), color(s.hue + 0.05, 0.55, 0.7)] as CFArray,
                             locations: [0, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h / 3), options: [.drawsAfterEndLocation])
        let ground = CGMutablePath()
        ground.move(to: .zero)
        let horizon = Double(h) * 0.38
        for x in stride(from: 0, through: w, by: 40) {
            ground.addLine(to: CGPoint(x: Double(x), y: horizon + sin(Double(x) / 170 + s.hue * 9) * 40 + cos(Double(x) / 61) * 12))
        }
        ground.addLine(to: CGPoint(x: w, y: 0))
        ground.closeSubpath()
        ctx.addPath(ground)
        ctx.setFillColor(color(s.hue + 0.35, 0.6, 0.35))
        ctx.fillPath()
        let r = Double(min(w, h)) * 0.13
        ctx.setFillColor(color(s.hue + 0.5, 0.25, 0.98))
        ctx.fillEllipse(in: CGRect(x: s.subject.x * Double(w) - r, y: s.subject.y * Double(h) - r, width: 2 * r, height: 2 * r))
        let label = NSAttributedString(string: s.stem, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 34, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85)])
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        label.draw(at: CGPoint(x: Double(w) - label.size().width - 28, y: 24))
        NSGraphicsContext.restoreGraphicsState()
        }
        guard var image = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        if s.blur > 1 {     // out of focus: down to 1/blur and back up, smoothly
            guard let small = CGContext(data: nil, width: w / s.blur, height: h / s.blur, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
            small.interpolationQuality = .high
            small.draw(image, in: CGRect(x: 0, y: 0, width: w / s.blur, height: h / s.blur))
            ctx.interpolationQuality = .high
            if let soft = small.makeImage() { ctx.draw(soft, in: CGRect(x: 0, y: 0, width: w, height: h)) }
            image = ctx.makeImage() ?? image
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Counts finished photos across threads, and keeps the first error.
    private final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private(set) var error: Error?
        func add() -> Int { lock.withLock { n += 1; return n } }
        func fail(_ e: Error) { lock.withLock { if error == nil { error = e } } }
    }
}

/// The demo's Trash: moves demo files into Demo/Trash, a little slowly, as moving into a cloud folder's trash is,
/// so the progress can be seen. Refuses anything outside the demo library, and refuses everything when the demo
/// pretends macOS does.
struct DemoTrash: Trasher {
    func trash(_ url: URL) throws -> URL? {
        usleep(12_000)
        if Demo.state.refuseMoves {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                          userInfo: [NSFilePathErrorKey: url.path,
                                     NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))])
        }
        guard Demo.isDemo(url) else { throw CocoaError(.fileWriteNoPermission) }
        let to = Demo.trash.appendingPathComponent(String(UUID().uuidString.prefix(8)) + "-" + url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: to)
        return to
    }
    func restore(_ trashed: URL, to original: URL) throws {
        try FileManager.default.moveItem(at: trashed, to: original)    // fails if original exists: never overwrites
    }
}

/// SplitMix64: the same demo library on every Mac and every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
