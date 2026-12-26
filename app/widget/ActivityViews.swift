// The live activity's views, apart from WidgetKit so they can also be drawn as pictures (Preview.swift). They show
// what the app puts in the activity and nothing else: the phase is the importer's, and so is the headline.
//
//   menu bar (compact)   a ring, concentric with the pill's rounded end, with the stage or verdict symbol inside; then
//                        the stage and how far it is (Copying 25%, Uploading 14%), or the verdict: Safe to format,
//                        Uploaded, Check card. The percentage is here only: the ring is too small to hold it legibly.
//   minimal              the ring alone
//   expanded, banner     one row: the ring, the importer's headline, and one line under it (stage and file count while
//                        it runs, the importer's note once it has a verdict)

import SwiftUI

struct ActivityLook: Equatable {
    var phase: String               // copying | uploading | safe | uploaded | problem
    var headline: String
    var done: Int                   // the running stage's count (all an older build put in the activity)
    var total: Int
    var copied: Int?
    var copyTotal: Int?
    var uploaded: Int?
    var uploadTotal: Int?
    var drive: String?
    var note: String? = nil
    var cards: Int? = nil           // more than one: one activity for several cards
    var lanes: ActivityLanes? = nil // then, by stage

    var ring: StageRing.Look {
        switch phase {
        case "copying": return .copying
        case "safe": return .safe
        case "uploaded": return .uploaded
        case "problem": return .problem
        default: return .uploading
        }
    }

    var fraction: Double? {
        if let l = lanes {      // one stage going on: its own progress; both: each ring has its own (DoubleRing)
            switch (l.copy, l.upload) {
            case let (c?, nil): return c.fraction
            case let (nil, u?): return u.fraction
            default: return nil
            }
        }
        guard phase == "copying" || phase == "uploading", total > 0 else { return nil }
        return min(1, Double(done) / Double(total))
    }

    /// Floored and held under 100: only the verdict says it is finished.
    var percent: Int? { fraction.map { min(99, Int($0 * 100)) } }

    /// Where the card is, for the menu bar.
    var word: String {
        let running: (String) -> String = { w in percent.map { "\(w) \($0)%" } ?? w }
        switch phase {
        case "copying": return running("Copying")
        case "safe": return "Safe to format"
        case "uploaded": return "Uploaded"
        case "problem": return "Check card"
        default: return running("Uploading")
        }
    }

    /// The line under the headline: the running stage and its count, or the importer's note with its verdict.
    var line: String? {
        if lanes != nil { return nil }       // the lanes say it
        if let n = cards, n > 1, phase == "copying" || phase == "uploading" { return "\(n) cards in progress" }
        let copying = phase == "copying"
        let stages = ImportStage.of(phase: phase,
                                    copied: copied ?? (copying ? done : nil), copyTotal: copyTotal ?? (copying ? total : nil),
                                    uploaded: uploaded ?? (copying ? nil : done), uploadTotal: uploadTotal ?? (copying ? nil : total),
                                    drive: drive)
        guard let stage = stages.first(where: { $0.progress == .active }) else {
            return note.flatMap { $0.isEmpty ? nil : $0 }
        }
        return stage.count.map { "\(stage.title) \u{00B7} \($0)" } ?? stage.title
    }
}

/// The ring and the word in the menu bar pill. The ring shares its centre with the pill's rounded end, whatever its size.
///
/// Measured on a real menu bar (macOS 27.3, built-in and external display, pixels in screenshots):
///   - macOS lays the pill out 30 pt tall and draws it at 80 %. Every number here is 0.8 of itself on screen, the font's
///     size included.
///   - It keeps 3 pt (on screen) at the pill's end for itself, before the leading view. Our margin is added to that; it
///     does not replace it, and it cannot be negative. 0.2 pt more is left over before a view that fills its place.
///   - It keeps 3 pt between the leading view and the word.
/// So the ring's margin on screen is 3.2 + 0.8 x leading before it, and (24 - 0.8 x ring) / 2 above and below. macOS's
/// own margins give 6 and 3: off centre.
enum PillGeometry {
    static let ring: CGFloat = 17.5         // 14 pt on screen, the size of a menu bar symbol: 5 pt above and below
    static let line: CGFloat = 1.8          // as heavy as the word's strokes
    static let symbol = Font.Weight.black   // at 7 pt on screen, its strokes are then as thick as the ring's line
    static let word: CGFloat = 16           // 12.8 pt on screen: the clock's size, 13
    /// With macOS's 3 pt, about the ring's margin again before the word. On the ring's side: any margin or padding on the
    /// word's side, and macOS gives the word too little room and cuts it ("Check ca...").
    static let gap: CGFloat = 1.5

    static let leading = (12 - 0.4 * ring - 3.2) / 0.8      // the same 5 pt before it
    static let vertical = (30 - ring) / 2
}

/// How the pill says that two stages are going on (several cards). Tried side by side in pictures; the app uses `current`.
enum PillStyle: String, CaseIterable {
    case arrows     // two-ring glyph, then the two percentages, each after its arrow: ↓75% ↑47%
    case rings      // a ring with its arrow and percentage per stage: (↓) 75% (↑) 47%
    case cards      // the two-ring glyph and how many cards: no numbers, the expanded view has them
    static let current = PillStyle.arrows
}

extension ActivityLanes {
    /// Both stages are going on: the pill has two things to say.
    var both: Bool { copy != nil && upload != nil }
}

/// Leading part of the menu bar pill: the ring, at the start of the place macOS gives it (see PillGeometry).
struct ActivityCompactLeading: View {
    let look: ActivityLook
    var style: PillStyle = .current
    var body: some View {
        ring
            .frame(width: PillGeometry.ring, height: PillGeometry.ring)
            .padding(.trailing, PillGeometry.gap)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var ring: some View {
        if let l = look.lanes, l.both, style != .rings {
            DoubleRing(outer: l.upload?.fraction, inner: l.copy?.fraction, line: PillGeometry.line, gap: 1.5)
        } else if let l = look.lanes, l.both, let c = l.copy {
            StageRing(look: .copying, fraction: c.fraction, line: PillGeometry.line, weight: PillGeometry.symbol)
        } else {
            StageRing(look: look.ring, fraction: look.fraction, line: PillGeometry.line, weight: PillGeometry.symbol)
        }
    }
}

/// Trailing part: the stage or verdict, in the ring's color so the two read as one piece.
struct ActivityCompactTrailing: View {
    let look: ActivityLook
    var style: PillStyle = .current
    var body: some View {
        content
            .font(.system(size: PillGeometry.word, weight: .medium))
            .monospacedDigit()
            .foregroundColor(StageRing(look: look.ring, fraction: nil).tint)
            .lineLimit(1)
            .accessibilityHidden(true)      // the ring says it, percentage included
            .animation(.spring(response: 0.45, dampingFraction: 1), value: look.word)
    }

    @ViewBuilder private var content: some View {
        if let l = look.lanes, l.both, let c = l.copy, let u = l.upload {
            switch style {
            case .arrows:
                (stage(Glyphs.copy) + Text("\(c.percent ?? 0)%  ") + stage(Glyphs.upload) + Text("\(u.percent ?? 0)%")
                    + queued(l))
            case .rings:
                HStack(spacing: 4) {
                    Text("\(c.percent ?? 0)%")
                    StageRing(look: .uploading, fraction: u.fraction, line: PillGeometry.line, weight: PillGeometry.symbol)
                        .frame(width: PillGeometry.ring, height: PillGeometry.ring)
                    Text("\(u.percent ?? 0)%")
                    queued(l)
                }
            case .cards:
                (Text(Image(systemName: "sdcard.fill")) + Text(" \(l.cards)"))
            }
        } else if let l = look.lanes, l.queued > 0 {
            (Text(look.word) + queued(l))
        } else {
            word
        }
    }

    /// A stage's symbol among the numbers, as heavy as their strokes (the ring's line is that heavy too), a little smaller.
    private func stage(_ name: String) -> Text {
        Text(Image(systemName: name)).font(.system(size: PillGeometry.word * 0.82, weight: .semibold))
    }

    /// Cards still waiting for their turn, quiet next to the numbers.
    private func queued(_ l: ActivityLanes) -> Text {
        l.queued > 0 ? Text("  +\(l.queued)").foregroundColor(.secondary) : Text("")
    }

    /// The digits roll as they count up.
    @ViewBuilder private var word: some View {
        #if compiler(>=5.9)     // the macOS 14 SDK
        if #available(macOS 14, *) { Text(look.word).contentTransition(.numericText()) } else { Text(look.word) }
        #else
        Text(look.word)
        #endif
    }
}

struct ActivityMinimal: View {
    let look: ActivityLook
    var body: some View {
        Group {
            if let l = look.lanes, l.both {
                DoubleRing(outer: l.upload?.fraction, inner: l.copy?.fraction, line: PillGeometry.line, gap: 1.5)
            } else {
                StageRing(look: look.ring, fraction: look.fraction, line: PillGeometry.line, weight: PillGeometry.symbol)
            }
        }
        .frame(width: PillGeometry.ring, height: PillGeometry.ring)
    }
}

/// The expanded view and the banner. Looked at for a second, from the menu bar: not the window's card again.
struct ActivityDetail: View {
    let look: ActivityLook
    var body: some View {
        if let lanes = look.lanes {
            LanesDetail(look: look, lanes: lanes)
        } else {
            single
        }
    }

    private var single: some View {
        HStack(spacing: 12) {
            StageRing(look: look.ring, fraction: look.fraction, line: 3.5)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(look.headline)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let line = look.line {
                    Text(line)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Several cards: the stage ring (both going on: two rings), what is happening, and a row for each stage with the card
/// it is about, then a quiet row for the cards waiting for their turn.
struct LanesDetail: View {
    let look: ActivityLook
    let lanes: ActivityLanes

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                glyph
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(look.headline)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(lanes.cards) cards")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }
            VStack(spacing: 6) {
                if let c = lanes.copy { row(.copying, "Copying to this Mac", c) }
                if let u = lanes.upload { row(.uploading, "Uploading to \(look.drive ?? "your cloud drive")", u) }
                if lanes.queued > 0 { queuedRow }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var glyph: some View {
        if lanes.both {
            DoubleRing(outer: lanes.upload?.fraction, inner: lanes.copy?.fraction, line: 3.5, gap: 3)
        } else {
            StageRing(look: look.ring, fraction: look.fraction, line: 3.5)
        }
    }

    private func row(_ stage: StageRing.Look, _ title: String, _ lane: ActivityLanes.Lane) -> some View {
        HStack(spacing: 10) {
            StageRing(look: stage, fraction: lane.fraction, line: 2.2)
                .frame(width: 20, height: 20)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            Text("\(lane.done) of \(lane.total) \u{00B7} \(lane.name)")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }

    private var queuedRow: some View {
        HStack(spacing: 10) {
            StageRing(look: .copying, fraction: 0, line: 2.2)
                .frame(width: 20, height: 20)
                .opacity(0.45)
            Text("Next in line")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer(minLength: 8)
            Text("\(lanes.queuedName ?? "\(lanes.queued) cards") \u{00B7} \(lanes.queuedFiles) files")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }
}
