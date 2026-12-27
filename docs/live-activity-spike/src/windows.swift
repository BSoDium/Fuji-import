import CoreGraphics
// Lists on-screen windows in the top 120 px (menu bar and just below). Needs no Screen Recording permission.
let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in all {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    guard (b["Y"] ?? 999) < 60 else { continue }
    print("\(w[kCGWindowOwnerName as String] ?? "?") name=\(w[kCGWindowName as String] ?? "-") layer=\(w[kCGWindowLayer as String] ?? 0) x=\(b["X"] ?? 0) y=\(b["Y"] ?? 0) w=\(b["Width"] ?? 0) h=\(b["Height"] ?? 0)")
}
