// One live activity for every card being imported. The menu bar has room for one pill, and two cards in a row (the first
// uploading while the second is copied, or a dock with several slots) must not make two.
//
// This only words what status.json says, as a single card the activity can show; it never works out a verdict. A
// "safe" is claimed here only when every card it speaks for is "safe" in status.json, and a problem on any card is shown
// as that problem. One card on its own, with nothing else running or waiting, is passed through unchanged, so the
// activity of a single card is what it always was.
//
//   problem on any card   that card's problem (several: one line saying to check the cards)
//   cards running         "Copying 64 GB card · Uploading 32 GB card" (cards in line only count in the "3 cards" line under
//                         it, so the headline stays one line), the ring and the percentage over all their files
//                         (copying and uploading both counted, cards waiting for their turn and cards finished since the
//                         batch began included, so the ring only goes forward)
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
        var parts: [String] = []
        for (verb, group) in [("Copying", copying), ("Uploading", uploading)] where !group.isEmpty {
            parts.append(group.count == 1 ? "\(verb) \(group[0].name)" : "\(verb) \(group.count) cards")
        }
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
        c.title = parts.joined(separator: " \u{00B7} ")
        c.detail = c.title
        c.note = nil
        c.name = "\(running.count + waiting.count) cards"
        c.allDone = done
        c.allTotal = total
        c.cards = running.count + waiting.count + finished.count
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
