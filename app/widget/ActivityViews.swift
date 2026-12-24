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

/// Leading part of the menu bar pill: the ring fills the height it is given, so equal margins all round (set in
/// ImportActivityWidget) make it concentric with the pill's rounded end.
struct ActivityCompactLeading: View {
    let look: ActivityLook
    var body: some View {
        // The slot macOS gives it is at least as wide as the pill is tall, so a ring centred in it sits further from the
        // pill's end than from its top and bottom (measured on a real menu bar: 6 pt before, 3 pt above and below).
        // Leading-aligned, its margin is the same on all three sides.
        StageRing(look: look.ring, fraction: look.fraction)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Trailing part: the stage or verdict, in the ring's color so the two read as one piece.
struct ActivityCompactTrailing: View {
    let look: ActivityLook
    var body: some View {
        Text(look.word)
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(StageRing(look: look.ring, fraction: nil).tint)
            .lineLimit(1)
            .accessibilityHidden(true)      // the ring says it, percentage included
    }
}

struct ActivityMinimal: View {
    let look: ActivityLook
    var body: some View { StageRing(look: look.ring, fraction: look.fraction) }
}

/// The expanded view and the banner. Looked at for a second, from the menu bar: not the window's card again.
struct ActivityDetail: View {
    let look: ActivityLook
    var body: some View {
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
