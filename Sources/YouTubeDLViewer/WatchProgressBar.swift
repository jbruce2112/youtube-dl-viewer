import SwiftUI

/// How much of a video has been watched, always in the accent color.
/// It is drawn here because the color of a macOS ProgressView is not reliable, whatever its tint.
struct WatchProgressBar<Track: ShapeStyle>: View {
    var fraction: Double
    var track: Track

    var body: some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: area.size.width * shown)
            }
        }
        .frame(height: 6)
        .accessibilityRepresentation { ProgressView(value: shown) }
    }

    private var shown: Double { min(max(fraction, 0), 1) }
}
