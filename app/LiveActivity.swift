// The live activity: Fuji Import's progress in the menu bar, on macOS 27.3 and later. It follows status.json, as the
// status window does, and does nothing on older systems or when this was built without ActivityKit.
//
// macOS only lets an app start a live activity while it is in the foreground, which for Fuji Import means while its
// status window is up (ordered in front; it does not have to be the active app, which was tested). Updating and ending
// an activity are allowed from the background, so a later run, started by the LaunchAgent, carries on with the
// activity an earlier one started.
//
//   copying, uploading   an activity is started (if none) and updated
//   safe                 updated, then ended: it stays for 20 minutes and goes
//   problem              updated; stays until the card is safe or put in again
//   card put in again    the old activity ends at once (an old "safe" must not outlive the card's insertion)

import Foundation

#if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
import ActivityKit

@available(macOS 27.3, *)
private final class Engine {
    typealias A = ImportActivityAttributes
    private var tries: [String: Int] = [:]                      // session -> requests made; macOS may need a moment to
    private let triesAllowed = 8                                // count a window that just came up as the foreground
    private var pushed: [String: A.ContentState] = [:]          // session -> what the activity shows
    private var queue: Task<Void, Never>?                       // updates in the order they were asked for

    private func later(_ work: @escaping () async -> Void) {
        let before = queue
        queue = Task { await before?.value; await work() }
    }

    private func state(_ c: CardStatus) -> A.ContentState? {
        guard let phase = A.ContentState.Phase(rawValue: c.phase) else { return nil }
        let (done, total) = phase == .copying ? (c.copied, c.copyTotal) : (c.uploaded, c.uploadTotal)
        return A.ContentState(phase: phase, headline: c.title, done: done ?? 0, total: total ?? 0)
    }

    func endAll() async {
        for a in Activity<A>.activities { await a.end(nil, dismissalPolicy: .immediate) }
    }

    func describe() -> String {
        let all = Activity<A>.activities
        return "\(all.count) live activities" + all.map { "\n  \($0.attributes.cardName) \($0.activityState) \($0.content.state.phase.rawValue) \($0.content.state.done)/\($0.content.state.total): \($0.content.state.headline)" }.joined()
    }

    func sync(_ cards: [String: CardStatus], canRequest: Bool) {
        let all = Activity<A>.activities
        for (id, c) in cards {
            let mine = all.filter { $0.attributes.card == id }
            // An activity of an earlier session of this card, or of a card put in again: over.
            for old in mine where old.attributes.session != c.session || c.phase == "inserted" {
                later { await old.end(nil, dismissalPolicy: .immediate) }
            }
            guard let now = state(c) else { continue }
            if let current = mine.first(where: { $0.attributes.session == c.session }) {
                guard current.activityState == .active, pushed[c.session] != now else { continue }
                pushed[c.session] = now
                let content = ActivityContent(state: now, staleDate: nil)
                if now.phase == .safe {
                    later { await current.end(content, dismissalPolicy: .after(Date().addingTimeInterval(20 * 60))) }
                } else {
                    later { await current.update(content) }
                }
            } else if canRequest, (now.phase == .copying || now.phase == .uploading), tries[c.session, default: 0] < triesAllowed {
                tries[c.session, default: 0] += 1
                pushed[c.session] = now
                let attributes = A(card: id, cardName: c.name, session: c.session)
                later {
                    do {
                        _ = try Activity.request(attributes: attributes, content: ActivityContent(state: now, staleDate: nil), pushType: nil)
                    } catch {
                        FileHandle.standardError.write("live activity not started: \(error)\n".data(using: .utf8)!)
                        await MainActor.run { self.pushed[c.session] = nil }
                    }
                }
            }
        }
    }
}
#endif

final class LiveActivities {
    static let shared = LiveActivities()
    #if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
    private var engine: Any?
    #endif

    /// "Fuji Import activities": what is on screen now, for checking by hand. Only an app opened through Launch Services
    /// (open -g -n, as the LaunchAgent does) sees them.
    func describe() -> String {
        #if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
        if #available(macOS 27.3, *) { return (engine as? Engine ?? Engine()).describe() }
        #endif
        return "no live activities on this Mac"
    }

    /// "Fuji Import activities end": takes every one off the screen at once (for tests).
    func endAll() async {
        #if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
        if #available(macOS 27.3, *) { await (engine as? Engine ?? Engine()).endAll() }
        #endif
    }

    func sync(_ cards: [String: CardStatus], canRequest: Bool) {
        #if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
        if #available(macOS 27.3, *) {
            if engine == nil { engine = Engine() }
            (engine as? Engine)?.sync(cards, canRequest: canRequest)
        }
        #endif
    }
}
