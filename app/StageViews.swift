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
        case "waiting": return [copy(.waiting), upload(.waiting)]
        case "copying": return [copy(.active), upload(.waiting)]
        case "uploading": return [copy(.done), upload(.active)]
        default: return []
        }
    }

    /// Both stages ticked off: what the window shows for a moment when the importer's verdict is that everything is
    /// uploaded, before the verdict itself. Only ever asked for once the importer has said so.
    static func finished(copied: Int?, uploaded: Int?, drive: String?) -> [ImportStage] {
        of(phase: "uploading", copied: copied, copyTotal: copied, uploaded: uploaded, uploadTotal: uploaded, drive: drive).map {
            var stage = $0
            stage.progress = .done
            return stage
        }
    }

    var title: String {
        switch (kind, progress) {
        case (.copy, .waiting): return "Waiting to copy"
        case (.copy, .done): return "Copied to this Mac"
        case (.copy, _): return "Copying to this Mac"
        case (.upload, .done): return "Uploaded to \(drive)"
        case (.upload, .active): return "Uploading to \(drive)"
        case (.upload, .waiting): return "Upload to \(drive)"
        }
    }

    /// The stage's symbol in its node while it waits or runs (down onto this Mac, up to the cloud); a done stage shows a
    /// check mark in its place. The live activity's ring uses the same two.
    var symbol: String { kind == .copy ? Glyphs.copy : Glyphs.upload }

    var fraction: Double? {
        guard progress == .active, let done = done, let total = total, total > 0 else { return nil }
        return min(1, Double(max(0, done)) / Double(total))
    }

    /// The numbers at the end of the row: "4 of 28" while it runs, "28 files" once done, "Next" while waiting.
    var count: String? {
        switch progress {
        case .waiting: return kind == .copy ? total.flatMap { $0 > 0 ? ($0 == 1 ? "1 file" : "\($0) files") : nil } : "Next"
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

/// The symbols for the two stages, in one place. Copying is not downloading (the photos go from the card to this Mac), so
/// the arrow down was tried against other symbols for it; Preview.swift sets these to draw each candidate.
enum Glyphs {
    static let copy = "arrow.down.to.line"
    static let upload = "arrow.up.to.line"
}

/// What the one live activity says about several cards at once, by stage (Together.swift): what is being copied, what
/// is being uploaded, and how many cards are waiting for their turn. Copying and uploading are the two things going on,
/// whichever card each is about.
struct ActivityLanes: Codable, Hashable {
    struct Lane: Codable, Hashable {
        var done: Int
        var total: Int
        var cards: Int
        var name: String            // "64 GB card", or "2 cards"
        var fraction: Double? { total > 0 ? min(1, Double(max(0, done)) / Double(total)) : nil }
        var percent: Int? { fraction.map { min(99, Int($0 * 100)) } }
    }
    var copy: Lane?
    var upload: Lane?
    var queued: Int = 0
    var queuedFiles: Int = 0
    var queuedName: String? = nil

    /// Cards in all, for "3 cards".
    var cards: Int { (copy?.cards ?? 0) + (upload?.cards ?? 0) + queued }
}

/// Two rings, one inside the other: the outer one for the upload, the inner one for the copy. Where both are going on.
struct DoubleRing: View {
    var outer: Double?          // upload
    var inner: Double?          // copy
    var line: CGFloat
    var gap: CGFloat

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height)
            let small = s - 2 * (line + gap)
            ZStack {
                ring(outer, size: s)
                ring(inner, size: small)
            }
            .frame(width: s, height: s)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.spring(response: 0.6, dampingFraction: 1), value: outer)
            .animation(.spring(response: 0.6, dampingFraction: 1), value: inner)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel("Copying and uploading")
    }

    private func ring(_ f: Double?, size: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.accentColor.opacity(0.28), lineWidth: line)
            Circle().trim(from: 0, to: CGFloat(f ?? 0))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(line / 2)
        .frame(width: size, height: size)
    }
}

/// A ring for the live activity: an arc for the stage that is running, a full ring once the importer has given its
/// verdict, and a symbol in the middle saying which stage or which verdict (never a percentage: the arc is the amount).
struct StageRing: View {
    enum Look { case copying, uploading, safe, uploaded, problem }
    var look: Look
    var fraction: Double?
    var line: CGFloat? = nil
    var weight: Font.Weight = .bold         // the symbol's

    var tint: Color {
        switch look {
        case .safe: return .green
        case .uploaded: return .accentColor
        case .problem: return .orange
        default: return .accentColor
        }
    }
    var symbol: String {
        switch look {
        case .copying: return Glyphs.copy
        case .uploading: return Glyphs.upload
        case .safe: return "checkmark"
        case .uploaded: return "checkmark"        // on the drive, not "safe to format": same check, but the ring is blue, not green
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
            .font(.system(size: side * 0.5, weight: weight))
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
