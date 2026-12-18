// The live activity's views, apart from WidgetKit so they can also be drawn as pictures (Preview.swift). They show
// what the app puts in the activity and nothing else: the phase is the importer's, and so is the headline.
//
//   menu bar (compact)   a ring, concentric with the pill's rounded end, with the stage or verdict symbol inside; then
//                        one word for where the card is: Copying, Uploading, Safe to format, Uploaded, Check card. The
//                        ring is the amount; no percentage, which would only say it again.
//   minimal              the ring alone
//   expanded, banner     the ring, the importer's headline, and the two stages as in the progress window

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

    /// Where the card is, in a word or two, for the menu bar.
    var word: String {
        switch phase {
        case "copying": return "Copying"
        case "safe": return "Safe to format"
        case "uploaded": return "Uploaded"
        case "problem": return "Check card"
        default: return "Uploading"
        }
    }

    var stages: [ImportStage] {
        let copying = phase == "copying"
        return ImportStage.of(phase: phase,
                              copied: copied ?? (copying ? done : nil), copyTotal: copyTotal ?? (copying ? total : nil),
                              uploaded: uploaded ?? (copying ? nil : done), uploadTotal: uploadTotal ?? (copying ? nil : total),
                              drive: drive)
    }
}

/// Leading part of the menu bar pill: the ring fills the height it is given, so equal margins all round make it
/// concentric with the pill's rounded end.
struct ActivityCompactLeading: View {
    let look: ActivityLook
    var body: some View {
        StageRing(look: look.ring, fraction: look.fraction)
    }
}

/// Trailing part: the word, in the ring's color so the two read as one piece.
struct ActivityCompactTrailing: View {
    let look: ActivityLook
    var body: some View {
        Text(look.word)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(StageRing(look: look.ring, fraction: nil).tint)
            .lineLimit(1)
            .accessibilityHidden(true)      // the ring says it
    }
}

struct ActivityMinimal: View {
    let look: ActivityLook
    var body: some View { StageRing(look: look.ring, fraction: look.fraction) }
}

/// The ring, the headline and the stages: the expanded view and the banner (one layout, so one does not surprise
/// after the other).
struct ActivityDetail: View {
    let look: ActivityLook
    var ring: CGFloat = 40
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                StageRing(look: look.ring, fraction: look.fraction)
                    .frame(width: ring, height: ring)
                Text(look.headline)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            let stages = look.stages
            if !stages.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { i, s in
                        // The symbols line up under the ring's centre.
                        StageRow(stage: s, last: i == stages.count - 1, column: ring, symbolSize: 14,
                                 titleFont: .system(size: 13, weight: .medium), gap: 10)
                    }
                }
            }
        }
    }
}
