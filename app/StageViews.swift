// The two stages of an import, as the progress window and the live activity know them: first every file is copied
// to this Mac (and checked), then uploaded to the cloud drive. Compiled into the app and into its widget extension.
//
// Which stage a card is in comes from the importer's phase alone, never from the counts: a full bar is a full bar, and
// a stage is ticked off only once the importer has moved past it. Upload is ticked off only for "safe" and "uploaded",
// which the importer sets from the code that sends those notifications.

import SwiftUI

struct ImportStage: Equatable {
    enum Kind { case copy, upload }
    enum Progress { case waiting, active, done }
    var kind: Kind
    var progress: Progress
    var done: Int?
    var total: Int?
    var drive: String

    /// The two stages of a card in this phase, while it is being imported. None once the importer has given its verdict:
    /// for safe and uploaded, its headline and text say it all; for a problem, the last counts say nothing about what
    /// could not be confirmed.
    static func of(phase: String, copied: Int?, copyTotal: Int?, uploaded: Int?, uploadTotal: Int?, drive: String?) -> [ImportStage] {
        let d = drive.flatMap { $0.isEmpty ? nil : $0 } ?? "your cloud drive"
        func copy(_ p: Progress) -> ImportStage { ImportStage(kind: .copy, progress: p, done: copied, total: copyTotal, drive: d) }
        func upload(_ p: Progress) -> ImportStage { ImportStage(kind: .upload, progress: p, done: uploaded, total: uploadTotal, drive: d) }
        switch phase {
        case "copying": return [copy(.active), upload(.waiting)]
        case "uploading": return [copy(.done), upload(.active)]
        default: return []
        }
    }

    var title: String {
        switch (kind, progress) {
        case (.copy, .done): return "Copied to this Mac"
        case (.copy, _): return "Copying to this Mac"
        case (.upload, .done): return "Uploaded to \(drive)"
        case (.upload, .active): return "Uploading to \(drive)"
        case (.upload, .waiting): return "Upload to \(drive)"
        }
    }

    /// The stage's symbol in its node while it waits or runs (down onto this Mac, up to the cloud); a done stage shows a
    /// check mark in its place. The live activity's ring uses the same two.
    var symbol: String { kind == .copy ? "arrow.down" : "arrow.up" }

    var fraction: Double? {
        guard progress == .active, let done = done, let total = total, total > 0 else { return nil }
        return min(1, Double(max(0, done)) / Double(total))
    }

    /// The numbers at the end of the row: "4 of 28" while it runs, "28 files" once done, "Next" while waiting.
    var count: String? {
        switch progress {
        case .waiting: return "Next"
        case .active: return total.map { "\(done ?? 0) of \($0)" }
        case .done: return total.flatMap { $0 > 0 ? ($0 == 1 ? "1 file" : "\($0) files") : nil }
        }
    }

    /// What VoiceOver says for the row.
    var spoken: String {
        switch progress {
        case .waiting: return "\(title), next"
        case .active: return total.map { "\(title), \(done ?? 0) of \($0) files" } ?? title
        case .done: return count.map { "\(title), \($0)" } ?? title
        }
    }
}

/// A stage's node in the stepper. One shape that morphs through three states, so nothing around it moves:
///   waiting   an outlined grey ring with the stage's arrow
///   active    the ring fills clockwise with the stage's progress, arrow tinted
///   done      the ring closes and fills, and the arrow turns into a check mark
/// Outlined while it waits or runs, filled only once done.
struct StageNode: View {
    var progress: ImportStage.Progress
    var fraction: Double?
    var symbol: String
    var size: CGFloat = 22

    var body: some View {
        let line = max(1.5, size / 11)
        let done = progress == .done
        let arc: Double = done ? 1 : progress == .active ? (fraction ?? 0) : 0
        ZStack {
            Circle()
                .strokeBorder(progress == .waiting ? Color.secondary.opacity(0.35) : Color.accentColor.opacity(0.22), lineWidth: line)
            Circle()
                .inset(by: line / 2)
                .trim(from: 0, to: CGFloat(arc))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Circle()
                .fill(Color.accentColor)
                .scaleEffect(done ? 1 : 0.5)
                .opacity(done ? 1 : 0)
            glyph(done ? "checkmark" : symbol)
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundColor(done ? .white : progress == .waiting ? .secondary : .accentColor)
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder private func glyph(_ name: String) -> some View {
        let image = Image(systemName: name)
        #if compiler(>=5.9)     // the macOS 14 SDK
        if #available(macOS 14, *) { image.contentTransition(.symbolEffect(.replace)) } else { image }
        #else
        image
        #endif
    }
}

/// One stage as a row of a vertical stepper: its node in the leading column, joined to the next stage's by a line;
/// its title and numbers on one line. Every row has the same height in every state: progress is drawn in the node,
/// not in a bar under the row, so nothing shifts as a stage starts or ends.
struct StageRow: View {
    var stage: ImportStage
    var last: Bool                  // no line down to a next stage
    var column: CGFloat = 28        // width of the node column, so the nodes line up with a header's icon
    var node: CGFloat = 22
    var titleFont: Font = .system(size: 13)
    var countFont: Font = .system(size: 12)
    var gap: CGFloat = 20           // between this row's node and the next one's

    private var active: Bool { stage.progress == .active }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 3) {
                StageNode(progress: stage.progress, fraction: stage.fraction, symbol: stage.symbol, size: node)
                if !last {
                    // The line to the next stage: tinted once this one is done.
                    Capsule()
                        .fill(stage.progress == .done ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.12))
                        .frame(width: 2, height: gap - 6)
                        .padding(.bottom, 3)        // the same gap above the next node as below this one
                }
            }
            .frame(width: column)
            HStack(alignment: .firstTextBaseline) {
                // The running stage stands out; one done or still to come steps back.
                Text(stage.title)
                    .font(titleFont)
                    .foregroundColor(active ? .primary : .secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let count = stage.count {
                    countText(count)
                }
            }
            .frame(height: node)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage.spoken)
    }

    @ViewBuilder private func countText(_ s: String) -> some View {
        let t = Text(s).font(countFont).monospacedDigit().foregroundColor(.secondary)
        #if compiler(>=5.9)     // the macOS 14 SDK; install.sh may build this with an older one
        if #available(macOS 14, *) { t.contentTransition(.numericText()) } else { t }
        #else
        t
        #endif
    }
}

/// A ring for the live activity: an arc for the stage that is running, a full ring once the importer has given its
/// verdict, and a symbol in the middle saying which stage or which verdict (never a percentage: the arc is the amount).
struct StageRing: View {
    enum Look { case copying, uploading, safe, uploaded, problem }
    var look: Look
    var fraction: Double?
    var line: CGFloat? = nil

    var tint: Color {
        switch look {
        case .safe, .uploaded: return .green
        case .problem: return .orange
        default: return .accentColor
        }
    }
    var symbol: String {
        switch look {
        case .copying: return "arrow.down"
        case .uploading: return "arrow.up"
        case .safe: return "checkmark"
        case .uploaded: return "arrow.up"         // fully uploaded, not "safe to format": the upload's arrow, ring closed
        case .problem: return "exclamationmark"
        }
    }
    var spoken: String {
        switch look {
        case .safe: return "Safe to format"
        case .uploaded: return "Fully uploaded"
        case .problem: return "Needs checking"
        case .copying, .uploading:
            let what = look == .copying ? "Copying" : "Uploading"
            return fraction.map { "\(what), \(min(99, Int($0 * 100))) percent" } ?? what
        }
    }

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let w = line ?? max(1.5, side / 11)
            let terminal = look == .safe || look == .uploaded || look == .problem
            ZStack {
                Circle().stroke(tint.opacity(0.28), lineWidth: w)
                // One arc in every state, so a verdict closes the ring instead of putting another in its place.
                Circle().trim(from: 0, to: terminal ? 1 : CGFloat(fraction ?? 0))
                    .stroke(tint, style: StrokeStyle(lineWidth: w, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                glyph.foregroundColor(tint)
            }
            .padding(w / 2)
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .font(.system(size: side * 0.5, weight: .bold))
            .animation(.spring(response: 0.6, dampingFraction: 1), value: fraction)
            .animation(.spring(response: 0.45, dampingFraction: 0.85), value: look)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(spoken)
    }

    /// The symbol is replaced as macOS replaces one symbol by another, stroke by stroke where the two have some in common.
    @ViewBuilder private var glyph: some View {
        let image = Image(systemName: symbol)
        #if compiler(>=5.9)     // the macOS 14 SDK
        if #available(macOS 14, *) { image.contentTransition(.symbolEffect(.replace)) } else { image }
        #else
        image
        #endif
    }
}

/// The symbol beside a card's headline: the card while it is being imported, then the importer's verdict. It spans the
/// headline and the first line under it (just the headline when there is none), from the headline's cap height down to
/// the line's descenders, whatever the text size.
struct VerdictIcon: View {
    let phase: String
    var twoLines: Bool
    var body: some View {
        let (name, color): (String, Color) = {
            switch phase {
            case "safe": return ("checkmark.circle.fill", .green)
            case "uploaded": return ("arrow.up.circle.fill", .green)      // fully uploaded: not the check mark of "safe"
            case "problem": return ("exclamationmark.triangle.fill", .orange)
            default: return ("sdcard.fill", .secondary)     // filled like the verdicts; grey until there is one
            }
        }()
        // The height of the lines it sits beside, taken from the same fonts; beside a headline alone, the size of a
        // stage's node, so it is never smaller than the symbols under it.
        VStack(alignment: .leading, spacing: ImportCard.lineGap) {
            Text("Xg").font(ImportCard.titleFont)
            if twoLines { Text("Xg").font(ImportCard.textFont) }
        }
        .hidden()
        .frame(width: ImportCard.iconColumn, height: twoLines ? nil : 22)     // the symbol gets the column's full width
        .overlay(
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .font(.system(size: 22, weight: .regular))
                .foregroundColor(color)
                .padding(.top, twoLines ? 3 : 0)        // the headline's line box starts above its capitals
                .padding(.bottom, twoLines ? 1 : 0)
        )
        .accessibilityHidden(true)      // the headline says it in words
    }
}

/// A card as the progress window shows it: the importer's headline beside its
/// symbol, what to do with the card, then the stages. The stage symbols line up under the headline's.
struct ImportCard: View {
    let phase: String
    let title: String
    var text: String = ""
    let stages: [ImportStage]
    static let titleFont = Font.system(size: 14, weight: .semibold)
    static let textFont = Font.system(size: 12)
    static let lineGap: CGFloat = 3
    static let iconColumn: CGFloat = 30

    /// A verdict's text carries what to check before formatting: full contrast. While importing, the note is a
    /// side remark and steps back.
    private var verdict: Bool { stages.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: text.isEmpty ? .center : .top, spacing: 10) {
                VerdictIcon(phase: phase, twoLines: !text.isEmpty)
                VStack(alignment: .leading, spacing: ImportCard.lineGap) {
                    Text(title)
                        .font(ImportCard.titleFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !text.isEmpty {
                        Text(text)
                            .font(ImportCard.textFont)
                            .foregroundColor(verdict ? Color.primary.opacity(0.85) : .secondary)
                            .lineSpacing(verdict ? 2 : 0)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !stages.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                        StageRow(stage: stage, last: i == stages.count - 1, column: ImportCard.iconColumn)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)                // its own rounded card, as System Settings groups a row
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
    }
}
