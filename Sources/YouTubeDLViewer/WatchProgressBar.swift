import SwiftUI

/// How much of a video has been watched, drawn over its thumbnail. Always white.
/// It is drawn here because macOS can show a ProgressView in the system accent color despite its tint.
struct WatchProgressBar: View {
    var fraction: Double

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule()
                    .fill(Color.white)
                    .frame(width: area.size.width * shown)
            }
        }
        .frame(height: 6)
        .accessibilityRepresentation { ProgressView(value: shown) }
    }

    private var shown: Double { min(max(fraction, 0), 1) }
}
