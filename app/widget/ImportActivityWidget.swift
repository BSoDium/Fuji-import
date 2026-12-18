// The live activity's views, in a sandboxed WidgetKit extension inside Fuji Import.app (macOS 27.3 and later). It
// shows what the app puts in the activity: the importer's headline and a ring. It knows nothing else; what "safe"
// means is decided by the importer, and arrives here as the phase.

import SwiftUI
import WidgetKit
import ActivityKit

@available(macOS 27.3, *)
private extension ImportActivityAttributes.ContentState {
    var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
    var tint: Color { phase == .safe || phase == .uploaded ? .green : phase == .problem ? .orange : .accentColor }
    var terminal: Bool { phase == .safe || phase == .uploaded || phase == .problem }
    var counts: String? {
        guard total > 0 else { return nil }
        switch phase {
        case .copying: return "Copying \(done) of \(total)"
        case .uploading: return "\(done) of \(total) uploaded"
        case .problem: return nil       // the last count says nothing about what could not be confirmed
        case .safe, .uploaded: return total == 1 ? "1 file copied and uploaded" : "\(total) files copied and uploaded"
        }
    }
}

/// The ring of the status window: an arc for progress, full and tinted once safe or a problem, a check or an
/// exclamation mark inside for those.
@available(macOS 27.3, *)
private struct Ring: View {
    let state: ImportActivityAttributes.ContentState
    var size: CGFloat = 36
    var body: some View {
        let line = size / 9
        ZStack {
            Circle().stroke(state.terminal ? state.tint : Color.secondary.opacity(0.25), lineWidth: line)
            if !state.terminal, let f = state.fraction {
                Circle().trim(from: 0, to: f)
                    .stroke(state.tint, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if state.phase == .safe || state.phase == .uploaded {      // a cloud for "uploaded": not the safe check mark
                Image(systemName: state.phase == .safe ? "checkmark" : "checkmark.icloud").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(state.tint)
            } else if state.phase == .problem {
                Image(systemName: "exclamationmark").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(state.tint)
            } else if let f = state.fraction {
                Text("\(Int((f * 100).rounded()))%").font(.system(size: size * 0.3, weight: .medium)).monospacedDigit()
            }
        }
        .frame(width: size, height: size)
        .padding(line / 2)
        .accessibilityElement()
        .accessibilityLabel(state.phase == .safe ? "Safe to format" : state.phase == .uploaded ? "Fully uploaded" : state.phase == .problem ? "Needs checking"
                            : state.fraction.map { "\(Int(($0 * 100).rounded())) percent" } ?? "In progress")
    }
}

@available(macOS 27.3, *)
struct ImportLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ImportActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Ring(state: context.state)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.headline).font(.headline)
                    if let counts = context.state.counts {
                        Text(counts).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Ring(state: context.state, size: 32) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.headline).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    if let counts = context.state.counts { Text(counts).font(.caption).monospacedDigit().foregroundStyle(.secondary) }
                }
            } compactLeading: {
                Ring(state: context.state, size: 18)
            } compactTrailing: {
                if let f = context.state.fraction, !context.state.terminal {
                    Text("\(Int((f * 100).rounded()))%").monospacedDigit()
                } else if context.state.phase == .safe || context.state.phase == .uploaded {
                    Image(systemName: context.state.phase == .safe ? "checkmark" : "checkmark.icloud").foregroundStyle(.green)
                } else if context.state.phase == .problem {
                    Image(systemName: "exclamationmark").foregroundStyle(.orange)
                }
            } minimal: {
                Ring(state: context.state, size: 18)
            }
        }
    }
}

@main
struct ImportWidgetBundle: WidgetBundle {
    var body: some Widget {
        if #available(macOS 27.3, *) { ImportLiveActivity() }
    }
}
