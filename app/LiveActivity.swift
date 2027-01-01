// The live activity: Fuji Import's progress in the menu bar, on macOS 27.3 and later. It follows status.json, as the
// status window does, and does nothing on older systems or when this was built without ActivityKit.
//
// macOS only lets an app start a live activity while it is in the foreground, which for Fuji Import means while its
// status window is up (ordered in front; it does not have to be the active app, which was tested). Updating and ending
// an activity are allowed from the background, so a later run, started by the LaunchAgent, carries on with the
// activity an earlier one started.
//
//   copying, uploading   an activity is started (if none) and updated
//   safe, uploaded       updated, held for a few seconds so the verdict is seen, then ended ("uploaded": fully uploaded,
//                        the card out of the reader, which the importer words differently from "safe to format"). macOS
//                        takes an ended activity off the menu bar at once, hence the hold. If the card says something
//                        else during the hold (a problem), the hold ends and the activity shows that instead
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
    private var wanted: [String: A.ContentState] = [:]         // session -> the latest state the importer gave
    /// How long a verdict stays in the menu bar before the activity ends (macOS removes an ended one at once).
    static let hold: UInt64 = 4
    private var queue: Task<Void, Never>?                       // updates in the order they were asked for

    private func later(_ work: @escaping () async -> Void) {
        let before = queue
        queue = Task { await before?.value; await work() }
    }

    private func state(_ c: CardStatus) -> A.ContentState? {
        guard let phase = A.ContentState.Phase(rawValue: c.phase) else { return nil }
        let (done, total) = c.allTotal != nil ? (c.allDone, c.allTotal)       // several cards: over all of them
            : phase == .copying ? (c.copied, c.copyTotal) : (c.uploaded, c.uploadTotal)
        return A.ContentState(phase: phase, headline: c.title, done: done ?? 0, total: total ?? 0,
                              copied: c.copied, copyTotal: c.copyTotal, uploaded: c.uploaded, uploadTotal: c.uploadTotal,
                              drive: c.drive, note: phase == .copying || phase == .uploading ? nil : c.shownText,
                              cards: c.cards, lanes: c.lanes)
    }

    func endAll() async {
        for a in Activity<A>.activities { await a.end(nil, dismissalPolicy: .immediate) }
    }

    /// Everything asked of the activity so far has been done.
    func drain() async { await queue?.value }

    func describe() -> String {
        let all = Activity<A>.activities
        return "\(all.count) live activities" + all.map { "\n  \($0.attributes.cardName) \($0.activityState) \($0.content.state.phase.rawValue) \($0.content.state.done)/\($0.content.state.total): \($0.content.state.headline)" }.joined()
    }

    /// The one activity's id: it stands for every card (Together.swift), and its session lasts from the first card's
    /// import until the last card's verdict, whichever cards come and go meanwhile.
    static let id = "together"
    private var minted: String?

    private func session(for c: CardStatus, among mine: [Activity<A>]) -> String {
        if let live = mine.first(where: { $0.activityState == .active }) { minted = nil; return live.attributes.session }
        if c.phase == "safe" || c.phase == "uploaded", let ended = mine.first { return ended.attributes.session }
        if let m = minted { return m }
        let s = "together@\(Int(Date().timeIntervalSince1970))"
        minted = s
        return s
    }

    /// When the running activity began (its session says), else now: cards finished before that are not part of it.
    private func began(_ mine: [Activity<A>]) -> Double {
        let live = mine.first { $0.activityState == .active }
        return live.flatMap { Double($0.attributes.session.split(separator: "@").last ?? "") } ?? Date().timeIntervalSince1970
    }

    func sync(_ cards: [String: CardStatus], canRequest: Bool) {
        let all = Activity<A>.activities
        for old in all where old.attributes.card != Engine.id {     // one per card, from an earlier build: over
            later { await old.end(nil, dismissalPolicy: .immediate) }
        }
        let mine = all.filter { $0.attributes.card == Engine.id }
        let now = Date().timeIntervalSince1970
        guard var merged = together(Array(cards.values), now: now, since: began(mine)) else {
            for a in mine where a.activityState == .active {        // nothing to show any more (a card put in again)
                later { await a.end(nil, dismissalPolicy: .immediate) }
            }
            return
        }
        merged.session = session(for: merged, among: mine)
        syncOne([Engine.id: merged], canRequest: canRequest)
    }

    private func syncOne(_ cards: [String: CardStatus], canRequest: Bool) {
        let all = Activity<A>.activities
        for (id, c) in cards {
            let mine = all.filter { $0.attributes.card == id }
            // An activity of an earlier session of this card, or of a card put in again: over.
            for old in mine where old.attributes.session != c.session || c.phase == "inserted" {
                later { await old.end(nil, dismissalPolicy: .immediate) }
            }
            guard let now = state(c) else { continue }
            if let current = mine.first(where: { $0.attributes.session == c.session }) {
                guard current.activityState == .active else {
                    // Ended on a verdict (an earlier run's). If the card says something else now (safe, then a problem),
                    // a check mark must not stay up: take it off at once.
                    if current.content.state != now { later { await current.end(nil, dismissalPolicy: .immediate) } }
                    continue
                }
                wanted[c.session] = now
                guard pushed[c.session] != now else { continue }
                pushed[c.session] = now
                let content = ActivityContent(state: now, staleDate: nil)
                if now.phase == .safe || now.phase == .uploaded {
                    let session = c.session
                    later {
                        await current.update(content)
                        try? await Task.sleep(nanoseconds: Engine.hold * 1_000_000_000)
                        // Still a verdict after the hold? Then it is over. A problem that came meanwhile is shown
                        // instead: a check mark never outlives the importer's word.
                        let latest = await MainActor.run { self.wanted[session] }
                        if let latest = latest, latest.phase != .safe, latest.phase != .uploaded {
                            await current.update(ActivityContent(state: latest, staleDate: nil))
                        } else {
                            await current.end(content, dismissalPolicy: .immediate)
                        }
                    }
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

    /// Calls done once the live activity has taken everything it was given, or after timeout seconds: the app is about to
    /// exit, which would drop an update still in flight.
    func drain(timeout: Double, done: @escaping () -> Void) {
        var called = false
        let once = { if !called { called = true; done() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once() }
        #if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
        if #available(macOS 27.3, *), let e = engine as? Engine {
            Task { await e.drain(); await MainActor.run { once() } }
            return
        }
        #endif
        DispatchQueue.main.async { once() }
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
