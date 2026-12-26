// What the live activity carries. Compiled into the app and into its widget extension (app/widget).
//
// phase is the importer's, as status.json gives it; `safe` is only ever set from the importer's "safe" phase, never
// from done and total. headline is the importer's own headline for the card, shown as it is.

#if canImport(ActivityKit) && !FUJI_NO_LIVE_ACTIVITY
import ActivityKit

@available(macOS 27.3, *)
struct ImportActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case copying, uploading, safe, uploaded, problem }
        var phase: Phase
        var headline: String
        var done: Int           // files copied, or uploaded, in the stage the card is in
        var total: Int          // 0: not known
        // Both stages, for the line in the expanded view (nil in an activity started by an older build).
        var copied: Int?
        var copyTotal: Int?
        var uploaded: Int?
        var uploadTotal: Int?
        var drive: String?
        var note: String?       // what to do with the card, shown with a verdict
        var cards: Int?         // more than one: the activity stands for all the cards being imported (Together.swift)
        var lanes: ActivityLanes?   // then, what is being copied, uploaded and waiting
    }
    var card: String            // the importer's card id
    var cardName: String
    var session: String         // one per insertion or import: a new one is a new activity
}
#endif
