// What the widget shows. Apart from the widget itself so it can be drawn on its own.
import SwiftUI

struct Counts: Decodable { let sorted: Int; let left: Int }

struct CountsView: View {
    let counts: Counts?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let counts, counts.sorted + counts.left > 0 {
                Text(counts.left, format: .number)
                    .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                    .minimumScaleFactor(0.6).lineLimit(1)
                Text("left to sort").font(.headline)
                Spacer(minLength: 4)
                ProgressView(value: Double(counts.sorted), total: Double(counts.sorted + counts.left))
                    .accessibilityHidden(true)
                Text("\(counts.sorted) sorted").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(counts == nil ? "Open Fuji Cull to count your photos" : "No photos to sort")
                    .font(.headline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
