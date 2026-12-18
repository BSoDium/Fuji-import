import ActivityKit

@available(macOS 27.3, *)
struct SpikeAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case copying, uploading, safe, problem }
        var phase: Phase
        var done: Int
        var total: Int
    }
    var cardName: String
}
