// The live activity, in a sandboxed WidgetKit extension inside Fuji Import.app (macOS 27.3 and later). Its views are in
// ActivityViews.swift. It knows nothing but what the app puts in the activity; what "safe" means is decided by the
// importer, and arrives here as the phase.

import SwiftUI
import WidgetKit
import ActivityKit

@available(macOS 27.3, *)
private extension ImportActivityAttributes.ContentState {
    var look: ActivityLook {
        ActivityLook(phase: phase.rawValue, headline: headline, done: done, total: total, copied: copied,
                     copyTotal: copyTotal, uploaded: uploaded, uploadTotal: uploadTotal, drive: drive, note: note, cards: cards, lanes: lanes)
    }
}

@available(macOS 27.3, *)
struct ImportLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ImportActivityAttributes.self) { context in
            // The banner: standard 14 pt margins, so the ring's corner is concentric with the banner's.
            ActivityDetail(look: context.state.look)
                .padding(14)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityDetail(look: context.state.look)
                }
            } compactLeading: {
                ActivityCompactLeading(look: context.state.look)
            } compactTrailing: {
                ActivityCompactTrailing(look: context.state.look)
            } minimal: {
                ActivityMinimal(look: context.state.look)
            }
            // The ring shares its centre with the pill's rounded end (how these add up: PillGeometry).
            .contentMargins(.leading, PillGeometry.leading, for: .compactLeading)
            .contentMargins(.vertical, PillGeometry.vertical, for: .compactLeading)
        }
    }
}

@main
struct ImportWidgetBundle: WidgetBundle {
    var body: some Widget {
        if #available(macOS 27.3, *) { ImportLiveActivity() }
    }
}
