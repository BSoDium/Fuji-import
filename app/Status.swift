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
    var phase: String               // inserted | copying | uploading | safe | problem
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

    enum CodingKeys: String, CodingKey {
        case name, phase, title, detail, session, updated, copied, uploaded, note, drive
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

/// The symbol beside a card's headline: the card while it is being imported, then the importer's verdict.
private struct VerdictIcon: View {
    let phase: String
    var body: some View {
        let (name, color): (String, Color) = {
            switch phase {
            case "safe": return ("checkmark.circle.fill", .green)
            case "uploaded": return ("checkmark.icloud.fill", .green)     // fully uploaded: not the check mark of "safe"
            case "problem": return ("exclamationmark.triangle.fill", .orange)
            default: return ("sdcard", .secondary)
            }
        }()
        Image(systemName: name)
            .font(.system(size: 22, weight: .regular))
            .foregroundColor(color)
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)      // the headline says it in words
    }
}

/// One card: its headline (the importer's verdict) with what to do, then the two stages, copy and upload.
private struct CardView: View {
    let card: CardStatus
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VerdictIcon(phase: card.phase)
                VStack(alignment: .leading, spacing: 3) {
                    Text(card.title)
                        .font(.system(size: 15, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !card.shownText.isEmpty {
                        Text(card.shownText)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 4)
            }
            let stages = card.stages
            if !stages.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                        StageRow(stage: stage, last: i == stages.count - 1)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

final class StatusModel: ObservableObject {
    @Published var cards: [CardStatus] = []
}

private struct StatusContent: View {
    @ObservedObject var model: StatusModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.cards.isEmpty {
                Text("Nothing is importing.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            ForEach(Array(model.cards.enumerated()), id: \.element.session) { i, card in
                if i > 0 { Divider().padding(.vertical, 18) }
                CardView(card: card)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 20)
        .frame(width: 400, alignment: .leading)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: model.cards)
    }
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

    private let model = StatusModel()
    private var host: NSHostingView<StatusContent>?

    private func fill(_ cards: [CardStatus]) {
        guard let window = window else { return }
        model.cards = cards.sorted { $0.updated > $1.updated }
        if host == nil {
            let h = NSHostingView(rootView: StatusContent(model: model))
            window.contentView = h
            host = h
        }
        shownIDs = Set(last.filter { cards.contains($0.value) }.keys)
        // Keep the top left corner where it is as the window grows or shrinks.
        guard let h = host else { return }
        h.layoutSubtreeIfNeeded()
        let size = h.fittingSize
        guard size != window.contentRect(forFrameRect: window.frame).size else { return }
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        let top = window.frame.maxY
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(NSRect(x: window.frame.minX, y: top - frame.height, width: frame.width, height: frame.height),
                        display: true, animate: window.isVisible && !reduce)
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
