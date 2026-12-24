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

/// Where the ring goes in the menu bar pill, so that it shares its centre with the pill's rounded end.
///
/// Measured on a real menu bar (macOS 27.3, 24 pt pill, built-in and external display; Accessibility frames, the sizes
/// SwiftUI gives these views, and pixels in a screenshot, which agree to 0.1 pt):
///   - macOS lays the pill out 30 pt tall and draws it at 80 %. A number here is 0.8 of itself on screen.
///   - It keeps 3 pt (on screen) at the pill's end for itself, before the leading view. Our margin is added to that; it
///     does not replace it, and it cannot be negative.
///   - The leading view's place is never narrower than the pill's straight part needs (21.6 pt on screen). A view
///     smaller than that is centred in it unless it fills it, with 0.2 pt left over before it.
/// So the ring's margin on screen is 3.2 + 0.8 x leading before it, and (24 - 0.8 x ring) / 2 above and below. macOS's
/// own margins give 6 and 3: off centre.
enum PillGeometry {
    static let ring: CGFloat = 20           // 16 pt on screen, so 4 pt above and below
    static let leading: CGFloat = 1         // 4 pt before it
    static let vertical: CGFloat = 5
}

/// Leading part of the menu bar pill: the ring, at the start of the place macOS gives it (see PillGeometry).
struct ActivityCompactLeading: View {
    let look: ActivityLook
    var body: some View {
        StageRing(look: look.ring, fraction: look.fraction, line: 2)
            .frame(width: PillGeometry.ring, height: PillGeometry.ring)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Trailing part: the stage or verdict, in the ring's color so the two read as one piece.
struct ActivityCompactTrailing: View {
    let look: ActivityLook
    var body: some View {
        word
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(StageRing(look: look.ring, fraction: nil).tint)
            .lineLimit(1)
            .accessibilityHidden(true)      // the ring says it, percentage included
            .animation(.spring(response: 0.45, dampingFraction: 1), value: look.word)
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
        StageRing(look: look.ring, fraction: look.fraction, line: 2)
            .frame(width: PillGeometry.ring, height: PillGeometry.ring)
    }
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
