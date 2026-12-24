// A card in the progress window: the importer's headline beside its symbol, and the two stages under it. Every state is
// drawn by the same few shapes, so that one becomes the other (Motion.swift has the curves):
//
//   a running stage's ring            closes, then fills from the rim inwards
//   its arrow                         folds into the check mark
//   the line under it                 runs down to the next stage and on round its ring, from the top both ways
//   the stages                        fold up into the card's symbol once there is a verdict
//   the card's outline                turns into the verdict's circle or triangle, its color coming in with the stages
//
// The symbols are drawn here, after SF Symbols' own (arrow.down, arrow.up, checkmark, sdcard.fill, checkmark.circle.fill,
// arrow.up.circle.fill, exclamationmark.triangle.fill), because a symbol can only be replaced by another, not become it.

import AppKit
import SwiftUI

// MARK: Shapes

/// An arrow, and the check mark it folds into, as four strokes. `check` runs from 0 (arrow) to 1 (check mark).
///   down   the arrowhead opens into the check mark, and the shaft sinks into its corner
///   up     the shaft leans over to be the long stroke, the arrowhead closes, and the short stroke grows out of its foot
struct ArrowCheck: Shape {
    var up: Bool
    var check: CGFloat
    var animatableData: CGFloat {
        get { check }
        set { check = newValue }
    }

    // In the symbol's point size, from its centre (measured on the bold symbols).
    static let stroke: CGFloat = 0.145
    private static let corner = CGPoint(x: -0.10, y: 0.355), short = CGPoint(x: -0.37, y: 0.035), long = CGPoint(x: 0.37, y: -0.355)
    private static let down: [(CGPoint, CGPoint)] = [
        (CGPoint(x: 0, y: -0.3975), CGPoint(x: 0, y: 0.3975)),
        (CGPoint(x: 0, y: 0.3975), CGPoint(x: -0.3225, y: 0.075)),
        (CGPoint(x: 0, y: 0.3975), CGPoint(x: 0.3225, y: 0.075)),
    ]

    func path(in r: CGRect) -> Path {
        let c = ArrowCheck.corner, s = ArrowCheck.short, l = ArrowCheck.long
        let arrow: [(CGPoint, CGPoint)], mark: [(CGPoint, CGPoint)]
        if up {
            let foot = CGPoint(x: 0, y: 0.3975)
            arrow = ArrowCheck.down.map { (CGPoint(x: $0.x, y: -$0.y), CGPoint(x: $1.x, y: -$1.y)) } + [(foot, foot)]
            mark = [(c, l), (l, l), (l, l), (c, s)]
        } else {
            arrow = ArrowCheck.down
            mark = [(c, c), (c, s), (c, l)]
        }
        let em = min(r.width, r.height)
        func at(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: r.midX + (a.x + (b.x - a.x) * check) * em, y: r.midY + (a.y + (b.y - a.y) * check) * em)
        }
        var p = Path()
        for (a, m) in zip(arrow, mark) {
            let from = at(a.0, m.0), to = at(a.1, m.1)
            guard abs(from.x - to.x) + abs(from.y - to.y) > 0.01 else { continue }
            p.move(to: from)
            p.addLine(to: to)
        }
        return p
    }
}

/// A disc that fills from its rim inwards: nothing at 0, whole at 1.
struct RimFill: Shape {
    var fill: CGFloat
    var animatableData: CGFloat {
        get { fill }
        set { fill = newValue }
    }
    func path(in r: CGRect) -> Path {
        let f = min(1, max(0, fill)), d = min(r.width, r.height)
        guard f > 0 else { return Path() }
        let disc = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
        var p = Path(ellipseIn: disc)
        if f < 1 { p.addEllipse(in: disc.insetBy(dx: d / 2 * f, dy: d / 2 * f)) }
        return p        // filled even-odd
    }
}

/// The card's symbol: a memory card, a disc or a triangle, or anything between them. Each outline is the distance from
/// one centre to the rim, all the way round; a mix of outlines is the mix of their distances.
struct BadgeShape: Shape {
    var disc: CGFloat           // how much of it is the disc, and the triangle; the rest is the card
    var triangle: CGFloat
    var contacts = true         // the card's contacts, cut out of it (fill even-odd)
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(disc, triangle) }
        set { (disc, triangle) = (newValue.first, newValue.second) }
    }

    /// The space it is drawn in, and its centre.
    static let size = CGSize(width: 30, height: 35)
    private static let centre = CGPoint(x: 15, y: 18)
    private static let steps = 240
    private static let card = rim([(-12, 15.35, 4.2), (-12, -7.1, 3.4), (-3.75, -15.35, 3.4), (12, -15.35, 4.2), (12, 15.35, 4.2)])
    private static let tri = rim([(-18.33, 13.2, 4.55), (0, -18.55, 4.55), (18.33, 13.2, 4.55)])
    private static let radius: CGFloat = 14.75

    /// Distances from the centre to a polygon with rounded corners, given as (x, y, corner radius).
    private static func rim(_ corners: [(CGFloat, CGFloat, CGFloat)]) -> [CGFloat] {
        let path = CGMutablePath()
        let n = corners.count
        func p(_ i: Int) -> CGPoint { CGPoint(x: corners[i % n].0, y: corners[i % n].1) }
        path.move(to: CGPoint(x: (p(n - 1).x + p(0).x) / 2, y: (p(n - 1).y + p(0).y) / 2))
        for i in 0..<n { path.addArc(tangent1End: p(i), tangent2End: p(i + 1), radius: corners[i].2) }
        path.closeSubpath()
        // The outline as short straight pieces, then where a ray at each angle meets it.
        var points: [CGPoint] = []
        path.applyWithBlock { e in
            let q = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint, .addLineToPoint: points.append(q[0])
            case .addQuadCurveToPoint:
                let a = points.last!
                for k in 1...12 {
                    let t = CGFloat(k) / 12, u = 1 - t
                    points.append(CGPoint(x: u * u * a.x + 2 * u * t * q[0].x + t * t * q[1].x, y: u * u * a.y + 2 * u * t * q[0].y + t * t * q[1].y))
                }
            case .addCurveToPoint:
                let a = points.last!
                for k in 1...12 {
                    let t = CGFloat(k) / 12, u = 1 - t
                    let c0 = u * u * u, c1 = 3 * u * u * t, c2 = 3 * u * t * t, c3 = t * t * t
                    points.append(CGPoint(x: c0 * a.x + c1 * q[0].x + c2 * q[1].x + c3 * q[2].x, y: c0 * a.y + c1 * q[0].y + c2 * q[1].y + c3 * q[2].y))
                }
            default: break
            }
        }
        return (0..<steps).map { i in
            let a = 2 * CGFloat.pi * CGFloat(i) / CGFloat(steps), d = CGPoint(x: cos(a), y: sin(a))
            var best: CGFloat = 0
            for k in points.indices {
                let s = points[k], e = points[(k + 1) % points.count]
                let v = CGPoint(x: e.x - s.x, y: e.y - s.y), cross = d.x * v.y - d.y * v.x
                guard abs(cross) > 1e-9 else { continue }
                let along = (s.x * v.y - s.y * v.x) / cross, part = (s.x * d.y - s.y * d.x) / cross
                if along > 0, part >= -1e-6, part <= 1 + 1e-6 { best = max(best, along) }
            }
            return best
        }
    }

    func path(in r: CGRect) -> Path {
        let k = min(r.width / BadgeShape.size.width, r.height / BadgeShape.size.height)
        let c = CGPoint(x: r.minX + BadgeShape.centre.x * k, y: r.minY + BadgeShape.centre.y * k)
        let rest = 1 - disc - triangle
        var p = Path()
        for i in 0..<BadgeShape.steps {
            let a = 2 * CGFloat.pi * CGFloat(i) / CGFloat(BadgeShape.steps)
            let d = (BadgeShape.card[i] * rest + BadgeShape.radius * disc + BadgeShape.tri[i] * triangle) * k
            let q = CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d)
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        p.closeSubpath()
        let open = min(1, max(0, rest * 1.6 - 0.6))         // gone before the outline is round
        if contacts, open > 0.02 {
            for i in 0..<4 {
                let slot = CGRect(x: c.x + (-2.95 + 3.02 * CGFloat(i)) * k, y: c.y - 10.4 * k, width: 1.9 * k, height: 6.4 * k * open)
                p.addRoundedRect(in: slot, cornerSize: CGSize(width: min(slot.width, slot.height) / 2, height: min(slot.width, slot.height) / 2))
            }
        }
        return p
    }
}

/// Strokes through these points, in units from the centre; trimmed, they are drawn as a hand would.
private struct Strokes: Shape {
    var lines: [[CGPoint]]
    func path(in r: CGRect) -> Path {
        var p = Path()
        for line in lines { p.addLines(line.map { CGPoint(x: r.midX + $0.x * r.width / 2, y: r.midY + $0.y * r.height / 2) }) }
        return p
    }
}

// MARK: Stages

/// A ring's outline from its top, both ways round at once: nothing at 0, a whole circle at 1. `rest`: what is still
/// missing of it.
private struct FromTop: Shape {
    var amount: CGFloat
    var rest = false
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func path(in r: CGRect) -> Path {
        let half = 180 * Double(min(1, max(0, amount)))
        guard rest ? half < 180 : half > 0 else { return Path() }
        var p = Path()
        p.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: min(r.width, r.height) / 2,
                 startAngle: .degrees(rest ? half - 90 : -half - 90), endAngle: .degrees(rest ? 270 - half : half - 90), clockwise: false)
        return p
    }
}

/// A stage's node: an outlined grey ring with the stage's arrow while it waits, a ring that fills clockwise while it
/// runs, a filled disc with a check mark once it is done.
struct StageNode: View {
    var kind: ImportStage.Kind
    var progress: ImportStage.Progress
    var fraction: Double?
    var keepsArrow = false          // a done stage with its arrow still on it (see ImportCard)
    var after: Double = 0           // its turn, when more than one thing happens at once
    var size: CGFloat = 22

    var body: some View {
        let line = max(1.5, size / 11)
        let done = progress == .done, waiting = progress == .waiting
        let arc: Double = done ? 1 : waiting ? 0 : (fraction ?? 0)
        let way = size * (kind == .upload ? 0.65 : -0.65)       // an upload's arrow leaves at the top, the next comes from below
        ZStack {
            ZStack {
                FromTop(amount: waiting ? 0 : 1, rest: true).stroke(Color.secondary.opacity(0.35), lineWidth: line)
                FromTop(amount: waiting ? 0 : 1).stroke(Color.accentColor.opacity(0.22), lineWidth: line)
            }
            .padding(line / 2)
            .animation(later(Motion.wake), value: waiting)
            Circle()
                .inset(by: line / 2)
                .trim(from: 0, to: CGFloat(arc))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .opacity(arc > 0 ? 1 : 0)       // no dot at its start
                .animation(later(done ? Motion.close : Motion.progress), value: arc)
            ZStack {
                arrow(done).foregroundColor(.secondary).offset(y: waiting ? 0 : -way)
                arrow(done).foregroundColor(.accentColor).offset(y: waiting ? way : 0)
            }
            .animation(later(Motion.wake), value: waiting)
            .mask(Circle().padding(line * 1.5))
            // The fill passes over the arrow: what it has covered is white, what it has not reached yet is still tinted.
            fill(done).foregroundColor(.accentColor)
            arrow(done).foregroundColor(.white).mask(fill(done))
        }
        .frame(width: size, height: size)
    }

    private func later(_ a: Animation?) -> Animation? { after > 0 ? a?.delay(after * Motion.slow) : a }

    private func arrow(_ done: Bool) -> some View {
        let em = size * 0.45
        return ArrowCheck(up: kind == .upload, check: done && !keepsArrow ? 1 : 0)
            .stroke(style: StrokeStyle(lineWidth: em * ArrowCheck.stroke, lineCap: .round, lineJoin: .round))
            .frame(width: em, height: em)
            .frame(width: size, height: size)
            .animation(later(Motion.check), value: done)
    }

    private func fill(_ done: Bool) -> some View {
        RimFill(fill: done ? 1.15 : 0)      // past whole, so that the middle doesn't take its time to close
            .fill(style: FillStyle(eoFill: true))
            .animation(later(Motion.fill), value: done)
    }
}

/// How far the stages are folded up into the card's symbol, from 0 to 1, for the views in them.
private struct FoldKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
private extension EnvironmentValues {
    var fold: CGFloat {
        get { self[FoldKey.self] }
        set { self[FoldKey.self] = newValue }
    }
}

/// The stages come and go through this: folded, their nodes are behind the card's symbol and their words have gone up
/// under the headline.
private struct Folding: ViewModifier, Animatable {
    var fold: CGFloat
    var animatableData: CGFloat {
        get { fold }
        set { fold = newValue }
    }
    func body(content: Content) -> some View { content.environment(\.fold, fold) }
}

/// One stage: its node in the leading column, joined to the next stage's by a line; its title and numbers beside it.
/// Every row has the same height in every state, so nothing under it moves as a stage starts or ends.
private struct StageRow: View {
    var stage: ImportStage
    var row: Int
    var last: Bool                  // no line down to a next stage
    var keepsArrow: Bool
    var after: Double               // its turn, when the stage above it has just ended
    @Environment(\.fold) private var fold

    static let node: CGFloat = 22
    static let gap: CGFloat = 20    // between this row's node and the next one's
    static let step = node + gap

    var body: some View {
        let active = stage.progress == .active, done = stage.progress == .done
        HStack(alignment: .top, spacing: 10) {
            GeometryReader { g in
                // Straight up the column, to the middle of the card's symbol.
                let way = (g.frame(in: .named(ImportCard.space)).minY + StageRow.node / 2 - ImportCard.symbolCentre) * fold
                ZStack(alignment: .top) {
                    if !last {
                        // The line to the next stage; once this one is done, it runs down to the next in the ring's color.
                        ZStack {
                            Line().stroke(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            Line().trim(from: 0, to: done ? 1 : 0)
                                .stroke(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .animation(Motion.link, value: done)
                        }
                        .frame(width: 2, height: (StageRow.gap - 8) * (1 - fold))
                        .offset(y: StageRow.node + 4)
                        .opacity(Double(max(0, 1 - 1.5 * fold)))
                    }
                    StageNode(kind: stage.kind, progress: stage.progress, fraction: stage.fraction, keepsArrow: keepsArrow,
                              after: after, size: StageRow.node)
                        .scaleEffect(1 - 0.35 * fold)
                }
                .frame(width: g.size.width)
                .offset(y: -way)
            }
            .frame(width: BadgeShape.size.width, height: StageRow.node)
            HStack(alignment: .firstTextBaseline) {
                // The running stage stands out; one done or still to come steps back.
                MorphText(stage.title, size: 13, delay: after)
                    .foregroundColor(active ? .primary : .secondary)
                Spacer(minLength: 8)
                if let count = stage.count {
                    MorphText(count, size: 12, digits: true, delay: after)
                        .foregroundColor(.secondary)
                }
            }
            .frame(height: StageRow.node)
            .animation(Motion.words(after: after), value: stage.progress)
            // Up with its node, but under the headline: seen only below the top of the first row.
            .offset(y: -CGFloat(row + 1) * StageRow.step * fold)
            .mask(alignment: .top) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 5)
                    Color.black
                }
                .frame(height: CGFloat(row + 1) * StageRow.step)
                .padding(.horizontal, -3)
                .offset(y: -CGFloat(row) * StageRow.step - 4)
            }
        }
        .frame(height: StageRow.node)
        .padding(.bottom, last ? 0 : StageRow.gap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stage.spoken)
    }

    private struct Line: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            if r.height > 0 { p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY)) }
            return p
        }
    }
}

// MARK: Headline

/// The symbol beside a card's headline: the memory card while it is being imported, then the importer's verdict.
struct VerdictIcon: View {
    let phase: String

    var body: some View {
        let safe = phase == "safe", uploaded = phase == "uploaded", problem = phase == "problem"
        let shape = BadgeShape(disc: safe || uploaded ? 1 : 0, triangle: problem ? 1 : 0)
        ZStack {
            // The window's own color under it: the grey lets through what is behind it, and the stages fold up there.
            BadgeShape(disc: shape.disc, triangle: shape.triangle, contacts: false).fill(Color(nsColor: .windowBackgroundColor))
            ZStack {
                Color.secondary
                if safe || uploaded || problem {
                    // Spreads from the bottom, where the stages come in.
                    Circle().foregroundColor(problem ? .orange : .green)
                        .frame(width: 84, height: 84)
                        .offset(y: 14)
                        .transition(.scale(scale: 0.001, anchor: UnitPoint(x: 0.5, y: 0.5 + 14 / 84)).animation(Motion.spread))
                }
            }
            .frame(width: 84, height: 110)
            .position(x: 15, y: 18)
            .mask(shape.fill(style: FillStyle(eoFill: true)))
            glyph(safe, 0.155, Strokes(lines: [[CGPoint(x: -0.387, y: 0.055), CGPoint(x: -0.105, y: 0.402), CGPoint(x: 0.387, y: -0.367)]]))
            // Fully uploaded, but not called safe to format: the upload's arrow, not a check mark.
            glyph(uploaded, 0.155, Strokes(lines: [[CGPoint(x: 0, y: 0.437), CGPoint(x: 0, y: -0.437)]]))
            glyph(uploaded, 0.155, Strokes(lines: [[CGPoint(x: 0, y: -0.437), CGPoint(x: -0.337, y: -0.10)]]))
            glyph(uploaded, 0.155, Strokes(lines: [[CGPoint(x: 0, y: -0.437), CGPoint(x: 0.337, y: -0.10)]]))
            glyph(problem, 0.17, Strokes(lines: [[CGPoint(x: 0, y: -0.355), CGPoint(x: 0, y: 0.165)]]))
            glyph(problem, 0.21, Strokes(lines: [[CGPoint(x: 0, y: 0.47), CGPoint(x: 0, y: 0.4701)]]))
        }
        .frame(width: BadgeShape.size.width, height: BadgeShape.size.height)
        .animation(Motion.badge, value: phase)
        .accessibilityHidden(true)      // the headline says it in words
    }

    /// A stroke cut out of the verdict, drawn from its start once the outline is there.
    private func glyph(_ on: Bool, _ width: CGFloat, _ shape: Strokes) -> some View {
        shape.trim(from: 0, to: on ? 1 : 0)
            .stroke(Color(nsColor: .windowBackgroundColor), style: StrokeStyle(lineWidth: 14.75 * width, lineCap: .round, lineJoin: .round))
            .frame(width: 29.5, height: 29.5)
            .position(x: 15, y: 18)
            .animation(on ? Motion.draw : Motion.undraw, value: on)
            .opacity(on ? 1 : 0)        // a round end is a dot even before the first bit of the stroke
            .animation(on ? Motion.drawn : Motion.undraw, value: on)
    }
}

/// A card as the progress window shows it: the importer's headline beside its symbol, what to do with the card, then
/// the stages. The stages' nodes line up under the symbol.
struct ImportCard: View {
    let phase: String
    let title: String
    var text: String = ""
    let stages: [ImportStage]
    /// Everything is on the drive but the card is not called safe to format: the upload's arrow stays on its node, and
    /// becomes the verdict's. No check mark that could be taken for "safe".
    var keepsArrow = false
    /// The first stage has just ended: what the next one does waits for the line between them to reach it.
    var handover = false

    static let space = "card"
    static let padding: CGFloat = 14
    static let symbolCentre: CGFloat = padding + 18

    /// A verdict's text carries what to check before formatting: full contrast. While importing, the note is a
    /// side remark and steps back.
    private var verdict: Bool { stages.isEmpty }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                VerdictIcon(phase: phase)
                VStack(alignment: .leading, spacing: 0) {
                    MorphText(title, size: 14, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                    MorphText(text, size: 12, keeps: .start, gap: verdict ? 3 : 1, delay: verdict ? Motion.reads : 0)
                        .foregroundColor(verdict ? Color.primary.opacity(0.85) : .secondary)
                        .padding(.top, 3)
                }
                // Room for the headline and one line under it, whether or not there is one: a note that comes or goes
                // moves nothing below.
                .frame(minHeight: BadgeShape.size.height)
            }
            .zIndex(1)
            if !stages.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                        StageRow(stage: stage, row: i, last: i == stages.count - 1, keepsArrow: keepsArrow && stage.kind == .upload,
                                 after: handover && i > 0 ? Motion.wakes : 0)
                    }
                }
                .padding(.top, 14)
                .transition(.modifier(active: Folding(fold: 1), identity: Folding(fold: 0)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ImportCard.padding)                // its own rounded card, as System Settings groups a row
        .coordinateSpace(name: ImportCard.space)
        .background(shape.fill(Color.primary.opacity(0.045)))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }
}
