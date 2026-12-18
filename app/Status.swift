// Fuji Import's status window: where each card stands while it is copied and uploaded, in the importer's own words.
//
// The importer (fuji_import.py) writes status.json next to every notification it sends: the same headline and text,
// a phase, and progress numbers. This file only shows it. The phase is never worked out here from the numbers: a full
// ring is a full ring, and "safe to format" is shown only when the importer says safe, which it does only from the
// code that sends the "safe to format" notification.
//
// The window opens when a card starts copying, without taking the keyboard from what you are doing (it is ordered in
// front, not activated). Close it or send it behind other windows: the import goes on, and so do the notifications.
// The live activity (LiveActivity.swift) follows the same file.

import AppKit

// FUJI_IMPORT_STATUS / FUJI_IMPORT_HOME (development only): another file or data folder, e.g. a test's.
let statusURL: URL = {
    let env = ProcessInfo.processInfo.environment
    if let f = env["FUJI_IMPORT_STATUS"] { return URL(fileURLWithPath: f) }
    if let h = env["FUJI_IMPORT_HOME"] { return URL(fileURLWithPath: h).appendingPathComponent("status.json") }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FujiImport/status.json")
}()

/// One card's entry in status.json.
struct CardStatus: Decodable, Equatable {
    var name: String
    var phase: String               // inserted | copying | uploading | safe | problem
    var title: String
    var detail: String
    var session: String
    var updated: Double
    var copied: Int?
    var copyTotal: Int?
    var uploaded: Int?
    var uploadTotal: Int?

    enum CodingKeys: String, CodingKey {
        case name, phase, title, detail, session, updated, copied, uploaded
        case copyTotal = "copy_total", uploadTotal = "upload_total"
    }

    /// Whether the window has anything to say about this card: not one that was only put in, and a "safe" only for
    /// the first hour (after that it is old news, and the notification has said it).
    func shown(now: Double, preview: Bool) -> Bool {
        switch phase {
        case "copying", "uploading", "problem": return true
        case "safe", "uploaded": return preview || now - updated < 3600
        default: return false
        }
    }

    /// How far the stage the card is in has come, 0...1; nil when there is no count to go by.
    var fraction: Double? {
        let (done, total) = phase == "copying" ? (copied, copyTotal) : (uploaded, uploadTotal)
        guard let done = done, let total = total, total > 0 else { return nil }
        return min(1, Double(done) / Double(total))
    }

    /// The numbers under the text, for the stage the card is in.
    var counts: String? {
        func n(_ v: Int?) -> Int { v ?? 0 }
        switch phase {
        case "copying":
            return copyTotal.map { "Copying \(n(copied)) of \($0)" }
        case "uploading":     // not for a problem: the last count says nothing about what could not be confirmed
            guard let up = uploadTotal, up > 0 else { return nil }
            let copiedAll = copyTotal.map { n(copied) >= $0 } ?? true
            return (copiedAll ? "\(up) copied · " : "\(n(copied)) copied · ") + "\(n(uploaded)) of \(up) uploaded"
        case "safe", "uploaded":
            return uploadTotal.flatMap { $0 > 0 ? ($0 == 1 ? "1 file copied and uploaded" : "\($0) files copied and uploaded") : nil }
        default:
            return nil
        }
    }
}

func readStatus(_ url: URL = statusURL) -> [String: CardStatus] {
    guard let data = try? Data(contentsOf: url),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cards = root["cards"] as? [String: Any] else { return [:] }
    var out: [String: CardStatus] = [:]
    for (id, raw) in cards {
        guard let d = try? JSONSerialization.data(withJSONObject: raw),
              let c = try? JSONDecoder().decode(CardStatus.self, from: d) else { continue }
        out[id] = c
    }
    return out
}

// MARK: Ring

/// A progress ring with what it stands for in the middle: the percentage while something is in progress, a check
/// mark once the importer says safe, an exclamation mark for a problem.
final class RingView: NSView {
    static let size: CGFloat = 44
    private let status: CardStatus

    init(_ status: CardStatus) {
        self.status = status
        super.init(frame: NSRect(x: 0, y: 0, width: RingView.size, height: RingView.size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: RingView.size).isActive = true
        heightAnchor.constraint(equalToConstant: RingView.size).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel(status.name)
        if let f = status.fraction, status.phase == "copying" || status.phase == "uploading" {
            setAccessibilityValue("\(Int((f * 100).rounded())) percent")
        } else {
            // "Fully uploaded" is not "safe to format": the importer words a card that is out of the reader differently.
            setAccessibilityValue(status.phase == "safe" ? "Safe to format" : status.phase == "uploaded" ? "Fully uploaded"
                                  : status.phase == "problem" ? "Needs checking" : "In progress")
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var tint: NSColor {
        switch status.phase {
        case "safe", "uploaded": return .systemGreen
        case "problem": return .systemOrange
        default: return .controlAccentColor
        }
    }

    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)) else { return nil }
        let image = base.copy() as! NSImage
        image.lockFocus()
        tint.set()
        NSRect(origin: .zero, size: image.size).fill(using: .sourceAtop)
        image.unlockFocus()
        image.isTemplate = false
        return image
    }

    override func draw(_ dirtyRect: NSRect) {
        let line: CGFloat = 4.5
        let rect = bounds.insetBy(dx: line / 2, dy: line / 2)
        let center = NSPoint(x: bounds.midX, y: bounds.midY), radius = rect.width / 2
        // The ring is full, and tinted, only for a state the importer has called safe or a problem; otherwise it is a
        // track with an arc on it.
        let terminal = status.phase == "safe" || status.phase == "uploaded" || status.phase == "problem"
        let track = NSBezierPath(ovalIn: rect)
        track.lineWidth = line
        (terminal ? tint.withAlphaComponent(0.9) : NSColor.quaternaryLabelColor).setStroke()
        track.stroke()
        if !terminal, let f = status.fraction, f > 0 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: 90 - 360 * CGFloat(f), clockwise: true)
            arc.lineWidth = line
            arc.lineCapStyle = .round
            tint.setStroke()
            arc.stroke()
        }
        let glyph: NSImage?
        switch status.phase {
        case "safe": glyph = symbol("checkmark", size: 17)
        case "uploaded": glyph = symbol("checkmark.icloud", size: 15)       // not the check mark of "safe to format"
        case "problem": glyph = symbol("exclamationmark", size: 17)
        default: glyph = nil
        }
        if let glyph = glyph {
            glyph.draw(in: NSRect(x: bounds.midX - glyph.size.width / 2, y: bounds.midY - glyph.size.height / 2,
                                  width: glyph.size.width, height: glyph.size.height))
        } else if let f = status.fraction {
            let text = NSAttributedString(string: "\(Int((f * 100).rounded()))%", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.labelColor])
            let s = text.size()
            text.draw(at: NSPoint(x: bounds.midX - s.width / 2, y: bounds.midY - s.height / 2))
        }
    }
}

// MARK: Window

private func label(_ text: String, font: NSFont, color: NSColor = .labelColor, width: CGFloat) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: text)
    l.font = font
    l.textColor = color
    l.preferredMaxLayoutWidth = width
    l.isSelectable = false
    return l
}

/// One card: ring on the left; on the right the importer's headline, its text, and the numbers.
private func row(_ c: CardStatus) -> NSView {
    let textWidth: CGFloat = 290
    var views: [NSView] = [label(c.title, font: .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold), width: textWidth)]
    if !c.detail.isEmpty { views.append(label(c.detail, font: .systemFont(ofSize: 12), color: .secondaryLabelColor, width: textWidth)) }
    if let counts = c.counts {
        views.append(label(counts, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: .tertiaryLabelColor, width: textWidth))
    }
    let text = NSStackView(views: views)
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 3
    let ring = RingView(c)
    let line = NSStackView(views: [ring, text])
    line.orientation = .horizontal
    line.alignment = .top
    line.spacing = 14
    return line
}

final class StatusWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }     // Esc
}

final class StatusCenter: NSObject, NSWindowDelegate {
    static let shared = StatusCenter()

    private(set) var window: NSWindow?
    var isShowing: Bool { window?.isVisible == true || window?.isMiniaturized == true }     // a minimized window is still up
    /// Called when the window is closed, so a run that was only waiting for it can end.
    var onClose: (() -> Void)?

    private var enabled = true
    private var timer: Timer?
    private var stamp: Date?
    private var seen: [String: String] = [:]        // card id -> the session shown at start, which never opens a window
    private var dismissed = Set<String>()           // sessions whose window was closed: it stays closed for them
    private var last: [String: CardStatus] = [:]
    private var shownAt = Date.distantFuture
    private var shownIDs = Set<String>()            // the cards in the window, to redraw it when one ages out

    /// enabled: the "Progress window" setting. Starts watching status.json.
    func start(enabled: Bool) {
        self.enabled = enabled
        seen = readStatus().mapValues { $0.session }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)       // also while the settings window runs modally
        timer = t
        poll()
    }

    private func poll() {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: statusURL.path)[.modificationDate]) as? Date
        if mtime != stamp || stamp == nil {
            stamp = mtime
            apply(readStatus())
        } else {
            // Nothing new in the file; a live activity that could not start yet (macOS wants the window up for a moment
            // first) is tried again.
            LiveActivities.shared.sync(last, canRequest: canRequestActivity)
            // A "safe" is old news after an hour even if nothing has been written since.
            let now = Date().timeIntervalSince1970
            if isShowing, Set(last.filter { $0.value.shown(now: now, preview: false) }.keys) != shownIDs {
                fill(last.values.filter { $0.shown(now: now, preview: false) })
            }
        }
    }

    /// Before the app exits: reads what the importer wrote last, hands it to the live activity, and calls done once
    /// the activity has taken it (or after a few seconds). The importer's last word (safe, a problem) is not lost to a
    /// poll that had not come round yet.
    func finalSync(done: @escaping () -> Void) {
        apply(readStatus(), mayOpen: false)       // no window for a card that began copying as the app leaves
        LiveActivities.shared.drain(timeout: 5, done: done)
    }

    func apply(_ cards: [String: CardStatus], mayOpen: Bool = true) {
        last = cards
        let now = Date().timeIntervalSince1970
        // A card that started copying since this run began, and whose window wasn't closed: show the window.
        if enabled, mayOpen, !isShowing {
            for (id, c) in cards where c.phase == "copying" && seen[id] != c.session && !dismissed.contains(c.session) {
                show()
                break
            }
        }
        if isShowing { fill(cards.values.filter { $0.shown(now: now, preview: false) }) }
        LiveActivities.shared.sync(cards, canRequest: canRequestActivity && mayOpen)
    }

    /// A live activity may be started while the app is in the foreground, which macOS takes the window being up for.
    /// It takes a moment to count: tested, a request right after the window opens is refused ("visibility").
    private var canRequestActivity: Bool {
        enabled && isShowing && Date().timeIntervalSince(shownAt) > 1.5
    }

    private func fill(_ cards: [CardStatus]) {
        guard let window = window else { return }
        let sorted = cards.sorted { $0.updated > $1.updated }
        var views: [NSView] = sorted.map(row)
        if views.isEmpty { views = [label("Nothing is importing.", font: .systemFont(ofSize: 12), color: .secondaryLabelColor, width: 340)] }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 22
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = stack
        shownIDs = Set(last.filter { cards.contains($0.value) }.keys)
        // Keep the top left corner where it is as the window grows or shrinks.
        let top = window.frame.maxY
        window.setContentSize(stack.fittingSize)
        window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
    }

    /// The Dock icon of the app while the window is up: brings the window back, from the Dock if it was minimized.
    func bringForward() {
        guard let w = window, isShowing else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.orderFrontRegardless()
    }

    /// Opens the window in front of the other windows without making Fuji Import the active app, so what you are typing
    /// into keeps the keyboard. A Dock icon (and a place to find a minimized window) comes with it until it is closed.
    func show() {
        if window == nil {
            let w = StatusWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 100),
                                 styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Fuji Import"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            window = w
        }
        if !isShowing { shownAt = Date() }
        NSApp.setActivationPolicy(.regular)
        fill(last.values.filter { $0.shown(now: Date().timeIntervalSince1970, preview: false) })
        window?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        dismissed.formUnion(last.values.map { $0.session })
        if !(settingsWindow?.isVisible ?? false) { NSApp.setActivationPolicy(.accessory) }
        DispatchQueue.main.async { self.onClose?() }       // once the window is gone: isShowing is still true until then
    }

    /// A window from a status file, for pictures (FUJI_IMPORT_SNAPSHOT) and for looking at every state by hand.
    func preview(_ cards: [String: CardStatus]) -> NSWindow {
        last = cards
        show()
        fill(cards.values.filter { $0.shown(now: Date().timeIntervalSince1970, preview: true) })
        return window!
    }
}
