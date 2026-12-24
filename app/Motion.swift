// How things move in the progress window: the curves, in one place, and text that rearranges its words.
//
// Nothing here cross-fades one picture into another. What stays the same between two states is the same object and
// travels (a word, a ring, the card's symbol); what is new rolls in from below as what is over rolls out at the top. Everything is a spring, so a state that arrives in the middle of a movement takes it over
// at the speed it had. With Reduce Motion on, nothing moves: states change at once.

import AppKit
import SwiftUI

enum Motion {
    /// FUJI_IMPORT_SLOW=5 (development only): everything five times slower, to film it and look at every frame.
    static let slow: Double = ProcessInfo.processInfo.environment["FUJI_IMPORT_SLOW"].flatMap(Double.init).map { max(1, $0) } ?? 1
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// response: about how long it takes, in seconds. damping: 1 stops without going past; less goes past and comes back.
    static func spring(_ response: Double, _ damping: Double = 1, after delay: Double = 0) -> Animation? {
        reduced ? nil : .spring(response: response * slow, dampingFraction: damping).delay(delay * slow)
    }

    // A stage that ends: its ring closes and fills from the rim inwards, and once the fill has passed over the arrow,
    // the arrow folds into a check mark. Then the line runs down to the next stage, and goes on round its ring.
    static var close: Animation? { spring(0.30) }
    static var fill: Animation? { spring(0.34, after: 0.14) }
    static var check: Animation? { spring(0.46, 0.70, after: 0.34) }
    static var link: Animation? { spring(0.40, after: 0.42) }
    static let wakes = 0.62                         // when the line has reached the next stage
    static var wake: Animation? { spring(0.55, 0.9) }

    /// A running stage's ring. The numbers come once a second: a second-long spring turns them into one steady motion.
    static var progress: Animation? { spring(1.1) }
    static func words(after delay: Double) -> Animation? { spring(0.42, 0.92, after: delay) }
    static func leaves(after delay: Double) -> Animation? { spring(0.34, after: delay) }

    // The verdict. Both stages stay ticked off for a moment (`hold`), then fold up into the card's symbol, which turns
    // into the verdict as they reach it, its color spreading from where they come in. The window closes up along the
    // same spring.
    static let hold = 1.05
    static let foldResponse = 0.52
    static var fold: Animation? { spring(foldResponse) }
    static var badge: Animation? { spring(0.48, 0.66, after: 0.10) }
    static var spread: Animation? { spring(0.50, after: 0.12) }
    static var draw: Animation? { spring(0.36, after: 0.26) }
    static var drawn: Animation? { reduced ? nil : .linear(duration: 0.03).delay(0.27 * slow) }
    static var undraw: Animation? { spring(0.18) }
    static let reads = 0.12                         // when the verdict's text comes in, the stages being out of its way
}

// MARK: Text

/// Text whose words are objects. When it changes, the words it keeps travel to their new places and the others roll over,
/// each within its own line, the way the digits of a counter do. "Importing from your 32 GB card" to "Don't format your
/// 32 GB card yet" moves "your 32 GB card" over; "Uploading" to "Uploaded" only turns its ending.
struct MorphText: View {
    enum Keeps {
        case words          // for a title: any word both texts have, in the same order
        case start          // for sentences, whose small words mean nothing to each other: only what they both begin with
    }
    private struct Line: Equatable { var text: String; var delay: Double }

    private let line: Line
    private let font: NSFont
    private let keeps: Keeps
    private let gap: CGFloat
    @State private var words: [Word]
    @State private var next: Int

    init(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, digits: Bool = false, keeps: Keeps = .words,
         gap: CGFloat = 1, delay: Double = 0) {
        line = Line(text: text, delay: delay)
        font = digits ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        self.keeps = keeps
        self.gap = gap
        let first = MorphText.split(text).enumerated().map { Word(id: $0.offset, text: $0.element.text, joined: $0.element.joined, order: $0.offset) }
        _words = State(initialValue: first)
        _next = State(initialValue: first.count)
    }

    struct Word: Identifiable, Equatable {
        let id: Int
        var text: String
        var joined: Bool        // an ending: no space before it
        var order: Int          // its place in the text: they roll over from left to right
    }

    /// Words, and the endings that change between two states (Uploading, Uploaded) apart from them.
    private static func split(_ s: String) -> [(text: String, joined: Bool)] {
        s.split(separator: " ").flatMap { w -> [(text: String, joined: Bool)] in
            for end in ["ing", "ed"] where w.count > end.count + 3 && w.hasSuffix(end) {
                return [(String(w.dropLast(end.count)), false), (end, true)]
            }
            return [(String(w), false)]
        }
    }

    /// Whether b is a in its next form: the same word, or another number.
    private static func same(_ a: Word, _ b: (text: String, joined: Bool)) -> Bool {
        a.joined == b.joined && (a.text == b.text || a.text.allSatisfy(\.isNumber) && b.text.allSatisfy(\.isNumber))
    }

    /// The words of `new`, those that `old` had keeping their identity: the longest run they share in the same order,
    /// so no word crosses another on its way.
    private func carry(_ old: [Word], into new: [(text: String, joined: Bool)]) -> [Word] {
        var kept: [Int: Int] = [:]          // place in new -> id
        if keeps == .start {
            for (i, w) in new.enumerated() {
                guard i < old.count, MorphText.same(old[i], w) else { break }
                kept[i] = old[i].id
            }
        } else {
            var best = Array(repeating: Array(repeating: 0, count: new.count + 1), count: old.count + 1)
            for i in stride(from: old.count - 1, through: 0, by: -1) {
                for j in stride(from: new.count - 1, through: 0, by: -1) {
                    best[i][j] = MorphText.same(old[i], new[j]) ? best[i + 1][j + 1] + 1 : max(best[i + 1][j], best[i][j + 1])
                }
            }
            var i = 0, j = 0
            while i < old.count && j < new.count {
                if MorphText.same(old[i], new[j]) {
                    // An ending stays only with its word.
                    if !new[j].joined || kept[j - 1] != nil { kept[j] = old[i].id }
                    i += 1; j += 1
                } else if best[i + 1][j] >= best[i][j + 1] { i += 1 } else { j += 1 }
            }
        }
        var id = next
        let first = keeps == .start ? kept.count : 0
        return new.enumerated().map { k, w in
            if let k0 = kept[k] { return Word(id: k0, text: w.text, joined: w.joined, order: k) }
            defer { id += 1 }
            return Word(id: id, text: w.text, joined: w.joined, order: k - first)
        }
    }

    var body: some View {
        content
            .onChange(of: line) { new in        // the new text's own delay: the closure may still have the last one's
                let fresh = carry(words, into: MorphText.split(new.text))
                next += fresh.count
                // Words that keep their place in a title wait for the ones in their way to be leaving. Sentences only grow or
                // shrink with the card: at once, whatever their words wait for.
                withAnimation(keeps == .start ? Motion.fold : Motion.words(after: new.delay + 0.07)) { words = fresh }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(line.text)
            .accessibilityHidden(line.text.isEmpty)
    }

    @ViewBuilder private var content: some View {
        #if compiler(>=5.7)     // Layout: the macOS 13 SDK
        if #available(macOS 13, *) {
            WordFlow(space: width(" "), gap: gap) {
                ForEach(words) { word in
                    let turn = line.delay + 0.01 * Double(min(word.order, 20)), height = font.pointSize * 1.4
                    changing(Text(word.text).font(Font(font as CTFont)))
                        .layoutValue(key: WordSet.self, value: WordSet.Value(width: width(word.text), joined: word.joined))
                        .transition(.asymmetric(
                            insertion: .modifier(active: Roll(turned: 1, height: height), identity: Roll(turned: 0, height: height))
                                .animation(Motion.words(after: turn + 0.09)),
                            removal: .modifier(active: Roll(turned: -1, height: height), identity: Roll(turned: 0, height: height))
                                .animation(Motion.leaves(after: turn))))
                }
            }
        } else { plain }
        #else
        plain
        #endif
    }

    private var plain: some View {
        Text(line.text).font(Font(font as CTFont)).lineSpacing(gap).fixedSize(horizontal: false, vertical: true)
    }

    /// Digits that change in place roll over by themselves.
    @ViewBuilder private func changing(_ t: Text) -> some View {
        #if compiler(>=5.9)     // the macOS 14 SDK
        if #available(macOS 14, *) { t.contentTransition(.numericText()) } else { t }
        #else
        t
        #endif
    }

    /// The exact width, not rounded to whole pixels as a view's is: the line is spaced as if it were one text.
    private func width(_ s: String) -> CGFloat { NSAttributedString(string: s, attributes: [.font: font]).size().width }
}

/// A word rolling over in its line: 1 is below it, 0 in place, -1 above. It is seen through its own line only, whose
/// edges are soft.
private struct Roll: ViewModifier, Animatable {
    var turned: CGFloat
    var height: CGFloat
    var animatableData: CGFloat {
        get { turned }
        set { turned = newValue }
    }
    func body(content: Content) -> some View {
        content
            .offset(y: turned * height)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 3)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 3)
                }
                .padding(.horizontal, -60)      // sideways it is free to move
                .padding(.vertical, -2)
            }
    }
}

#if compiler(>=5.7)
@available(macOS 13, *)
private struct WordSet: LayoutValueKey {
    struct Value { var width: CGFloat; var joined: Bool }
    static let defaultValue = Value(width: 0, joined: false)
}

/// Words in lines, as a text would set them.
@available(macOS 13, *)
private struct WordFlow: Layout {
    var space: CGFloat
    var gap: CGFloat

    private struct Place { var at: CGPoint; var proposal: ProposedViewSize }

    private func set(_ width: CGFloat?, _ words: Subviews) -> (size: CGSize, at: [Place]) {
        let limit = max(1, width ?? .infinity)
        var at: [Place] = [], x: CGFloat = 0, y: CGFloat = 0, widest: CGFloat = 0, line: CGFloat = 0
        for (i, word) in words.enumerated() {
            let v = word[WordSet.self]
            // With its ending, which is never left alone on the next line.
            let ending = i + 1 < words.count && words[i + 1][WordSet.self].joined ? words[i + 1][WordSet.self].width : 0
            if !v.joined && x > 0 {
                x += space
                if x + v.width + ending > limit + 0.5 { x = 0; y += line + gap; line = 0 }
            }
            // A word longer than a whole line (a long file name) breaks inside, as a text's would.
            let proposal = v.width > limit ? ProposedViewSize(width: limit, height: nil) : .unspecified
            at.append(Place(at: CGPoint(x: x, y: y), proposal: proposal))
            line = max(line, word.sizeThatFits(proposal).height)
            x += min(v.width, limit)
            widest = max(widest, x)
        }
        return (CGSize(width: widest, height: words.isEmpty ? 0 : y + line), at)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        set(proposal.width, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (word, p) in zip(subviews, set(bounds.width, subviews).at) {
            word.place(at: CGPoint(x: bounds.minX + p.at.x, y: bounds.minY + p.at.y), proposal: p.proposal)
        }
    }

    // So a row can line its texts up on their baseline.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                           cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline, let first = subviews.first else { return nil }
        return bounds.minY + first.dimensions(in: .unspecified)[guide]
    }
}
#endif

// MARK: The window

/// Moves the window's bottom edge along the spring its content moves on, frame by frame, with its top left corner
/// where it is. AppKit's own setFrame(animate:) stops everything else until it is done, content included.
final class WindowSpring: NSObject {
    private weak var window: NSWindow?
    private var from: CGFloat = 0, to: CGFloat = 0, speed: CGFloat = 0      // the content's height, and points per second
    private var start: CFTimeInterval = 0
    private var timer: Timer?
    private var done: (() -> Void)?
    private var omega: Double { 2 * .pi / (Motion.foldResponse * Motion.slow) }

    init(_ window: NSWindow) { self.window = window }

    /// Critically damped, the same curve as Motion.fold.
    private func value(_ t: Double) -> (CGFloat, CGFloat) {
        let a = Double(from - to), b = Double(speed) + omega * a, e = exp(-omega * t)
        return (to + CGFloat((a + b * t) * e), CGFloat((b - omega * (a + b * t)) * e))
    }

    func go(to height: CGFloat, then done: @escaping () -> Void) {
        guard let w = window else { return }
        let now = CACurrentMediaTime()
        if timer != nil { (from, speed) = value(now - start) } else { (from, speed) = (w.contentRect(forFrameRect: w.frame).height, 0) }
        (to, start, self.done) = (height, now, done)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1 / 120, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func step() {
        guard let w = window else { return stop() }
        let t = CACurrentMediaTime() - start
        let (h, v) = value(t)
        let over = abs(h - to) < 0.25 && abs(v) < 4
        WindowSpring.set(w, height: over ? to : h)
        if over { stop(); done?() }
    }

    static func set(_ w: NSWindow, height: CGFloat) {
        let old = w.contentRect(forFrameRect: w.frame)
        let f = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: old.width, height: height))
        w.setFrame(NSRect(x: w.frame.minX, y: w.frame.maxY - f.height, width: f.width, height: f.height), display: true)
    }
}
