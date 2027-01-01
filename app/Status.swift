// Fuji Import's status window: where each card stands while it is copied and uploaded, in the importer's own words.
//
// The importer (fuji_import.py) writes status.json next to every notification it sends: the same headline and text,
// a phase, and progress numbers. This file only shows it. The phase is never worked out here from the numbers: a full
// bar is a full bar, a stage is ticked off only once the importer's phase has moved past it, and "safe to format" is
// shown only when the importer says safe, which it does only from the code that sends that notification.
//
// The window opens when a card starts copying, without taking the keyboard from what you are doing (it is ordered in
// front, not activated), and closes by itself a few seconds after everything is uploaded. Close it (⌘W, Esc) or send it behind other windows: the import goes on, and so do the notifications.
// The live activity (LiveActivity.swift) follows the same file.

import AppKit
import SwiftUI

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
    var phase: String               // inserted | waiting | copying | uploading | safe | uploaded | problem
    var title: String
    var detail: String
    var session: String
    var updated: Double
    var copied: Int?
    var copyTotal: Int?
    var uploaded: Int?
    var uploadTotal: Int?
    var note: String?               // the part of detail the window shows; "" for none (older importer: nil, detail shown)
    var drive: String?              // the cloud drive's name, for the upload row
    // Only for the one live activity that stands for several cards (Together.swift); never in status.json.
    var allDone: Int? = nil
    var allTotal: Int? = nil
    var cards: Int? = nil
    var lanes: ActivityLanes? = nil

    enum CodingKeys: String, CodingKey {
        case name, phase, title, detail, session, updated, copied, uploaded, note, drive
        case copyTotal = "copy_total", uploadTotal = "upload_total"
    }

    /// Whether the window has anything to say about this card: not one that was only put in, and a "safe" only for
    /// the first hour (after that it is old news, and the notification has said it).
    func shown(now: Double, preview: Bool) -> Bool {
        switch phase {
        case "copying", "uploading", "problem": return true
        // In line behind another card. The importer touches it with every file it copies; one nobody has touched
        // for a while was left by a run that ended.
        case "waiting": return preview || now - updated < 180
        case "safe", "uploaded": return preview || now - updated < 3600
        default: return false
        }
    }
}

/// Whether the window has nothing left to watch: every card in it is safe or uploaded, or there is none (the importer
/// took a card back to "inserted" when it looked at it again, or its verdict aged out). A card still being copied or
/// uploaded, one in line, or a problem keeps the window up.
func nothingLeftToWatch(_ shown: [CardStatus]) -> Bool {
    shown.allSatisfy { $0.phase == "safe" || $0.phase == "uploaded" }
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

// MARK: Window content

/// What the window says about a card under its headline: the importer's note (where the card is, what to do with it)
/// when it gave one, otherwise its whole text. The counts are left to the stage rows.
extension CardStatus {
    var stages: [ImportStage] {
        ImportStage.of(phase: phase, copied: copied, copyTotal: copyTotal, uploaded: uploaded, uploadTotal: uploadTotal, drive: drive)
    }
    var shownText: String { note ?? detail }
}

/// A card as the window has it on screen. The importer's word is never changed here, only held back a moment: when a
/// card is safe or uploaded, its stages are first seen ticking off (`finished`, under the headline it had), then the
/// verdict takes their place. A problem is never held back.
struct ShownCard: Identifiable, Equatable {
    var status: CardStatus
    var finished = false            // everything ticked off, the verdict comes next
    var handover = false            // its first stage has ended with this update
    var id: String { status.session }

    var stages: [ImportStage] {
        finished ? ImportStage.finished(copied: status.copyTotal, uploaded: status.uploadTotal, drive: status.drive) : status.stages
    }
}

final class StatusModel: ObservableObject {
    @Published private(set) var cards: [ShownCard] = []
    /// What the importer said last, about the same cards.
    private(set) var latest: [CardStatus] = []
    /// Called after the cards on screen have changed; animated or not.
    var changed: ((Bool) -> Void)?
    private var holds: [String: Date] = [:]         // session -> until when its stages stay up, ticked off
    private var next: Timer?

    init(_ cards: [ShownCard] = []) { self.cards = cards }

    func show(_ new: [CardStatus], animated: Bool) {
        latest = new
        next?.invalidate()
        let animated = animated && !Motion.reduced
        let cards = arrange(new).map { c in
            present(c, before: self.cards.first { $0.id == c.session }, animated: animated)
        }
        holds = holds.filter { h in new.contains { $0.session == h.key } }
        if cards != self.cards {
            if animated { withAnimation(Motion.fold) { self.cards = cards } } else { self.cards = cards }
            changed?(animated)
        }
        if let until = holds.values.filter({ $0 > Date() }).min() {
            let t = Timer(timeInterval: until.timeIntervalSinceNow + 0.01, repeats: false) { [weak self] _ in
                guard let self = self else { return }
                self.show(self.latest, animated: true)
            }
            RunLoop.main.add(t, forMode: .common)
            next = t
        }
    }

    /// Cards stay where they are while their numbers change; a new one comes in on top.
    private func arrange(_ new: [CardStatus]) -> [CardStatus] {
        let places = Dictionary(cards.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return new.sorted { a, b in
            switch (places[a.session], places[b.session]) {
            case let (i?, j?): return i < j
            case (nil, nil): return a.updated > b.updated
            case (let i, _): return i == nil
            }
        }
    }

    private func present(_ c: CardStatus, before: ShownCard?, animated: Bool) -> ShownCard {
        let copied = before?.stages.first.map { $0.progress != .done } ?? false
        if c.phase == "safe" || c.phase == "uploaded", animated, let before = before, !before.stages.isEmpty {
            let until = holds[c.session] ?? Date() + (Motion.hold + (copied ? Motion.wakes : 0)) * Motion.slow
            holds[c.session] = until
            if until > Date() {
                if before.finished { return before }
                return ShownCard(status: before.status, finished: true, handover: copied)
            }
        }
        holds[c.session] = nil
        return ShownCard(status: c, handover: copied && c.stages.first?.progress == .done)
    }
}

private struct StatusContent: View {
    @ObservedObject var model: StatusModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.cards.isEmpty {
                Text("Nothing is importing.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            ForEach(model.cards) { card in
                ImportCard(phase: card.status.phase, title: card.status.title, text: card.status.shownText, stages: card.stages,
                           handover: card.handover)
                    .transition(.asymmetric(insertion: .move(edge: .top), removal: .move(edge: .top).combined(with: .opacity)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, StatusContent.top)
        .padding(.bottom, 16)
        .frame(width: StatusContent.width, alignment: .leading)
        // Held to the top of the window, whose bottom edge moves with the cards (WindowSpring).
        .frame(maxHeight: .infinity, alignment: .top)
        // A card that comes in slides out from under the title bar, not over it.
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: StatusContent.top)
                Color.black
            }
        }
    }
    static let width: CGFloat = 400
    private static let top: CGFloat = 6
}

/// The window's content: the cards keep to its top, whatever its height is on the way.
private final class TopView: NSView {
    override var isFlipped: Bool { true }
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
    private var closing: Timer?                     // counting down to close a window with nothing left to do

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
            closeWhenUploaded()     // a window that was left with nothing in it (its cards aged out) goes too
        }
    }

    /// Before the app exits: reads what the importer wrote last, hands it to the live activity, and calls done once
    /// the activity has taken it (or after a few seconds). The importer's last word (safe, a problem) is not lost to a
    /// poll that had not come round yet.
    func finalSync(done: @escaping () -> Void) {
        apply(readStatus(), mayOpen: false)       // no window for a card that began copying as the app leaves
        LiveActivities.shared.drain(timeout: 9, done: done)       // long enough for a verdict's hold in the menu bar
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
        closeWhenUploaded()
    }

    /// Once every card in the window is uploaded there is nothing left to watch: it closes, after time to read the
    /// verdict (the notification and the live activity keep it). A problem, or anything still running, keeps it open.
    private func closeWhenUploaded() {
        let finished = isShowing && nothingLeftToWatch(model.latest)
        guard finished else {
            closing?.invalidate()
            closing = nil
            return
        }
        guard closing == nil else { return }
        let t = Timer(timeInterval: 6 * Motion.slow, repeats: false) { [weak self] _ in self?.window?.close() }
        RunLoop.main.add(t, forMode: .common)
        closing = t
    }

    /// A live activity may be started while the app is in the foreground, which macOS takes the window being up for.
    /// It takes a moment to count: tested, a request right after the window opens is refused ("visibility").
    private var canRequestActivity: Bool {
        enabled && isShowing && Date().timeIntervalSince(shownAt) > 1.5
    }

    private let model = StatusModel()
    private var host: NSHostingView<StatusContent>?
    private var spring: WindowSpring?

    private func fill(_ cards: [CardStatus]) {
        guard let window = window else { return }
        shownIDs = Set(last.filter { cards.contains($0.value) }.keys)
        if host == nil {
            let h = NSHostingView(rootView: StatusContent(model: model))
            #if compiler(>=5.7)     // the macOS 13 SDK
            if #available(macOS 13, *) { h.sizingOptions = [] }     // the window's size is set here, not by its content
            #endif
            let top = TopView()
            top.addSubview(h)
            window.contentView = top
            host = h
            spring = WindowSpring(window)
            model.changed = { [weak self] animated in self?.fit(animated: animated) }
        }
        let animated = window.isVisible
        model.show(cards, animated: animated)
        if !animated { fit(animated: false) }
    }

    /// The window takes the height of what is in it, its top left corner staying where it is.
    private func fit(animated: Bool) {
        guard let window = window, let host = host, let spring = spring else { return }
        // Measured on a copy that is not moving: the content itself is on its way from one size to the other.
        let height = NSHostingView(rootView: StatusContent(model: StatusModel(model.cards))).fittingSize.height
        let now = window.contentRect(forFrameRect: window.frame).size
        func settle() { host.frame = NSRect(x: 0, y: 0, width: StatusContent.width, height: height) }
        if animated && window.isVisible && now.width == StatusContent.width {
            guard height != now.height || height != host.frame.height else { return }
            host.frame = NSRect(x: 0, y: 0, width: StatusContent.width, height: max(height, host.frame.height))
            spring.go(to: height, then: settle)
        } else {
            spring.stop()
            let f = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: StatusContent.width, height: height))
            window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - f.height, width: f.width, height: f.height), display: true)
            settle()
        }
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
            let w = StatusWindow(contentRect: NSRect(x: 0, y: 0, width: StatusContent.width, height: 100),
                                 styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.animationBehavior = .documentWindow    // opens and closes as macOS's own windows do
            w.title = "Fuji Import"
            w.titlebarAppearsTransparent = true      // one surface, title bar and cards
            w.titlebarSeparatorStyle = .none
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
        closing?.invalidate()
        closing = nil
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

// MARK: Pictures

extension StatusCenter {
    /// For pictures (FUJI_IMPORT_SNAPSHOT): the window's content drawn by SwiftUI at 2x, and where it goes in the
    /// window, so a picture taken on a 1x screen is still sharp.
    @MainActor func sharpContent() -> (NSRect, CGImage)? {
        #if compiler(>=5.7)     // ImageRenderer: the macOS 13 SDK
        guard #available(macOS 13, *), let h = host, let w = window else { return nil }
        let dark = w.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let r = ImageRenderer(content: StatusContent(model: model).environment(\.colorScheme, dark ? .dark : .light))
        r.scale = 2
        guard let image = r.cgImage else { return nil }
        let size = NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
        return (h.convert(NSRect(origin: .zero, size: size), to: nil), image)
        #else
        return nil
        #endif
    }
}
