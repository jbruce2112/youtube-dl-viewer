import SwiftUI
import YouTubeDLViewerCore

/// A video's subjects and tags. One that is a collection opens it.
struct TagRow: View {
    var capsules: [TagCapsule]
    var open: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(capsules) { capsule in
                    if let tag = capsule.collectionTag {
                        Button(capsule.title) { open(tag) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .accessibilityHint("Shows this collection")
                    } else {
                        Text(capsule.title)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.fill.tertiary, in: Capsule())
                    }
                }
            }
        }
    }
}
