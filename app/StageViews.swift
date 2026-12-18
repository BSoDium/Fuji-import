// The two stages of an import, as the progress window and the live activity both show them: first every file is copied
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

    /// The stage's symbol while it waits or runs; a done stage shows a check mark in its place.
    var symbol: String { kind == .copy ? "internaldrive" : "icloud.and.arrow.up" }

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

/// A thin progress bar: a capsule track with the done part filled. Drawn rather than a ProgressView so that it looks
/// the same in the window, in the live activity and in pictures drawn offscreen.
struct StageBar: View {
    var fraction: Double
    var tint: Color = .accentColor
    var height: CGFloat = 4
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule().fill(tint)
                    .frame(width: max(height, g.size.width * CGFloat(fraction)))
                    .opacity(fraction > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
    }
}

/// One stage as a row of a vertical stepper: its symbol (a check mark once done) in the leading column, joined to the
/// next stage's by a line; its title and numbers; a bar while it runs.
struct StageRow: View {
    var stage: ImportStage
    var last: Bool                  // no line down to a next stage
    var column: CGFloat = 28        // width of the symbol column, so the symbols line up with a header's icon
    var symbolSize: CGFloat = 15
    var titleFont: Font = .system(size: 13, weight: .medium)
    var countFont: Font = .system(size: 12)
    var gap: CGFloat = 12           // between this row and the next

    private var active: Bool { stage.progress == .active }
    private var waiting: Bool { stage.progress == .waiting }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 3) {
                Image(systemName: stage.progress == .done ? "checkmark.circle.fill" : stage.symbol)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundColor(waiting ? Color.secondary.opacity(0.6) : .accentColor)
                    .frame(width: column, height: symbolSize + 4)
                if !last {
                    // The line to the next stage: solid once this one is done, faint while it is still running.
                    Capsule()
                        .fill(stage.progress == .done ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.12))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: column)
            VStack(alignment: .leading, spacing: 6) {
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
                .frame(height: symbolSize + 4)
                if let f = stage.fraction {
                    StageBar(fraction: f)
                }
            }
            .padding(.bottom, last ? 0 : gap)
        }
        .fixedSize(horizontal: false, vertical: true)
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
        case .uploaded: return "icloud.fill"      // fully uploaded, not "safe to format": not the same check mark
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
            return fraction.map { "\(what), \(Int(($0 * 100).rounded())) percent" } ?? what
        }
    }

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let w = line ?? max(2, side / 9)
            let terminal = look == .safe || look == .uploaded || look == .problem
            ZStack {
                Circle().stroke(terminal ? tint : tint.opacity(0.22), lineWidth: w)
                if !terminal, let f = fraction, f > 0 {
                    Circle().trim(from: 0, to: CGFloat(f))
                        .stroke(tint, style: StrokeStyle(lineWidth: w, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: symbol)
                    .font(.system(size: side * 0.42, weight: .bold))
                    .foregroundColor(tint)
            }
            .padding(w / 2)
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(spoken)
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
            case "uploaded": return ("checkmark.icloud.fill", .green)     // fully uploaded: not the check mark of "safe"
            case "problem": return ("exclamationmark.triangle.fill", .orange)
            default: return ("sdcard", .secondary)
            }
        }()
        // The height of the lines it sits beside, taken from the same fonts.
        VStack(alignment: .leading, spacing: ImportCard.lineGap) {
            Text("Xg").font(ImportCard.titleFont)
            if twoLines { Text("Xg").font(ImportCard.textFont) }
        }
        .hidden()
        .overlay(
            Image(systemName: name)
                .resizable()
                .scaledToFit()
                .font(.system(size: 22, weight: twoLines ? .light : .regular))
                .foregroundColor(color)
                .padding(.top, 3)           // the headline's line box starts above its capitals
                .padding(.bottom, 1)
        )
        .frame(width: ImportCard.iconColumn)
        .accessibilityHidden(true)      // the headline says it in words
    }
}

/// A card as the progress window and the live activity's expanded view show it: the importer's headline beside its
/// symbol, what to do with the card, then the stages. The stage symbols line up under the headline's.
struct ImportCard: View {
    let phase: String
    let title: String
    var text: String = ""
    let stages: [ImportStage]
    static let titleFont = Font.system(size: 15, weight: .semibold)
    static let textFont = Font.system(size: 12)
    static let lineGap: CGFloat = 3
    static let iconColumn: CGFloat = 28
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VerdictIcon(phase: phase, twoLines: !text.isEmpty)
                VStack(alignment: .leading, spacing: ImportCard.lineGap) {
                    Text(title)
                        .font(ImportCard.titleFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !text.isEmpty {
                        Text(text)
                            .font(ImportCard.textFont)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !stages.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                        StageRow(stage: stage, last: i == stages.count - 1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}
