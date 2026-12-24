import ActivityKit
import SwiftUI
import WidgetKit
import os

private let logger = Logger(subsystem: "local.livespike", category: "widget")

@available(macOS 27.3, *)
extension SpikeAttributes.ContentState {
    var title: String {
        switch phase {
        case .copying: "Copying"
        case .uploading: "Uploading"
        case .safe: "Safe to eject"
        case .problem: "Problem"
        }
    }
    var symbol: String {
        switch phase {
        case .copying: "sdcard"
        case .uploading: "icloud.and.arrow.up"
        case .safe: "checkmark.circle.fill"
        case .problem: "exclamationmark.triangle.fill"
        }
    }
    var tint: Color { phase == .safe ? .green : phase == .problem ? .red : .blue }
}

@available(macOS 27.3, *)
struct SpikeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SpikeAttributes.self) { c in
            let _ = logger.notice("draw lockscreen \(c.state.phase.rawValue) \(c.state.done)")
            VStack(alignment: .leading, spacing: 6) {
                Label("\(c.state.title) · \(c.attributes.cardName)", systemImage: c.state.symbol)
                ProgressView(value: Double(c.state.done), total: Double(max(c.state.total, 1))).tint(c.state.tint)
                Text("\(c.state.done) of \(c.state.total)").font(.caption).monospacedDigit()
            }.padding()
        } dynamicIsland: { c in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: c.state.symbol).foregroundStyle(c.state.tint) }
                DynamicIslandExpandedRegion(.trailing) { Text("\(c.state.done)/\(c.state.total)").monospacedDigit() }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("\(c.state.title) · \(c.attributes.cardName)")
                    ProgressView(value: Double(c.state.done), total: Double(max(c.state.total, 1))).tint(c.state.tint)
                }
            } compactLeading: {
                let _ = logger.notice("draw compact \(c.state.phase.rawValue) \(c.state.done)")
                Image(systemName: c.state.symbol).foregroundStyle(c.state.tint)
            } compactTrailing: {
                Text("\(c.state.done)/\(c.state.total)").monospacedDigit()
            } minimal: {
                Image(systemName: c.state.symbol).foregroundStyle(c.state.tint)
            }
        }
    }
}

@main
struct SpikeBundle: WidgetBundle {
    var body: some Widget {
        if #available(macOS 27.3, *) { SpikeLiveActivity() }
    }
}
