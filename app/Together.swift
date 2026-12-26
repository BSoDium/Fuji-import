// One live activity for every card being imported. The menu bar has room for one pill, and two cards in a row (the first
// uploading while the second is copied, or a dock with several slots) must not make two.
//
// This only words what status.json says, as a single card the activity can show; it never works out a verdict. A
// "safe" is claimed here only when every card it speaks for is "safe" in status.json, and a problem on any card is shown
// as that problem. One card on its own, with nothing else running or waiting, is passed through unchanged, so the
// activity of a single card is what it always was.
//
//   problem on any card   that card's problem (several: one line saying to check the cards)
//   cards running         by stage (ActivityLanes): what is being copied, what is being uploaded, how many cards wait.
//                         "Copying and uploading", a two-ring glyph (outer: upload, inner: copy), a row per stage.
//                         allDone/allTotal count every file of every card, copying and uploading both, cards in line and
//                         cards finished since the batch began included, so a ring over all of it only goes forward
//   everything finished   "Your 2 cards are safe to format" (all safe) or "… fully uploaded"; a card waiting for its turn
//                         with nothing running is not shown
// since: when the activity began. A card finished before that belongs to an earlier import and is left out.

import Foundation

func together(_ cards: [CardStatus], now: Double, since: Double) -> CardStatus? {
    let seen = cards.filter { $0.phase != "waiting" && $0.shown(now: now, preview: false) }
    let waiting = cards.filter { $0.phase == "waiting" && $0.shown(now: now, preview: false) }
    let problems = seen.filter { $0.phase == "problem" }
    let copying = seen.filter { $0.phase == "copying" }
    let uploading = seen.filter { $0.phase == "uploading" }
    let finished = seen.filter { ($0.phase == "safe" || $0.phase == "uploaded") && $0.updated >= since }
    let running = copying + uploading

    if let first = problems.first {
        if problems.count == 1 { return first }
        var c = first
        c.title = "Check before formatting your cards"
        c.detail = "\(problems.count) cards need a look. See each card's notification."
        c.note = nil
        c.name = "\(problems.count) cards"
        return c
    }

    if !running.isEmpty {
        if running.count == 1, waiting.isEmpty { return running[0] }
        func lane(_ group: [CardStatus], done: KeyPath<CardStatus, Int?>, total: KeyPath<CardStatus, Int?>) -> ActivityLanes.Lane? {
            guard !group.isEmpty else { return nil }
            return ActivityLanes.Lane(done: group.reduce(0) { $0 + ($1[keyPath: done] ?? 0) },
                                      total: group.reduce(0) { $0 + ($1[keyPath: total] ?? 0) },
                                      cards: group.count, name: group.count == 1 ? group[0].name : "\(group.count) cards")
        }
        let lanes = ActivityLanes(copy: lane(copying, done: \.copied, total: \.copyTotal),
                                  upload: lane(uploading, done: \.uploaded, total: \.uploadTotal),
                                  queued: waiting.count, queuedFiles: waiting.reduce(0) { $0 + ($1.copyTotal ?? 0) },
                                  queuedName: waiting.count == 1 ? waiting[0].name : nil)
        var done = 0, total = 0
        for c in running + waiting {
            done += (c.copied ?? 0) + (c.uploaded ?? 0)
            total += (c.copyTotal ?? 0) + (c.uploadTotal ?? 0)
        }
        for c in finished {         // done and counted in full, so the ring never steps back when a card is finished
            let n = (c.copyTotal ?? 0) + (c.uploadTotal ?? 0)
            done += n
            total += n
        }
        var c = copying.first ?? uploading[0]
        c.phase = copying.isEmpty ? "uploading" : "copying"
        switch (copying.count, uploading.count) {
        case (_, 0) where copying.count == 1: c.title = "Copying your \(copying[0].name)"
        case (0, _) where uploading.count == 1: c.title = "Uploading your \(uploading[0].name)"
        case (_, 0): c.title = "Copying \(copying.count) cards"
        case (0, _): c.title = "Uploading \(uploading.count) cards"
        default: c.title = "Copying and uploading"
        }
        c.detail = c.title
        c.note = nil
        c.name = "\(running.count + waiting.count) cards"
        c.allDone = done
        c.allTotal = total
        c.cards = running.count + waiting.count
        c.lanes = lanes
        return c
    }

    guard let first = finished.first else { return nil }
    if finished.count == 1 { return first }
    let allSafe = finished.allSatisfy { $0.phase == "safe" }
    var c = first
    c.phase = allSafe ? "safe" : "uploaded"
    c.title = allSafe ? "Your \(finished.count) cards are safe to format" : "Your \(finished.count) cards are fully uploaded"
    c.detail = ""
    c.note = ""
    c.name = "\(finished.count) cards"
    c.updated = finished.map { $0.updated }.max() ?? first.updated
    return c
}
