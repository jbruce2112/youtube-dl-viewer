import SwiftUI
import YouTubeDLViewerCore

/// A video's picture from the index server.
struct VideoThumbnail: View {
    var model: LibraryModel
    var videoID: Int64
    /// The server's name for the picture. Nil when the video has none.
    var path: String?
    /// The widest this is shown, in points.
    var width: CGFloat = ThumbnailCache.cardWidth
    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            Color(white: 0.14)
            if let shown = image ?? key.flatMap(ThumbnailCache.shared.cached) {
                Image(decorative: shown, scale: displayScale)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: model.soundOnlyVideos.contains(videoID) ? "music.note" : "film")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .task(id: key) {
            guard let key else {
                image = nil
                return
            }
            let loaded = await ThumbnailCache.shared.image(key) {
                await model.thumbnailData(videoID: key.videoID)
            }
            guard !Task.isCancelled else { return }
            image = loaded
        }
        // The grid keeps the state of cards that scrolled away. The cache decides which pictures stay in memory.
        .onDisappear { image = nil }
    }

    private var key: ThumbnailKey? {
        guard let path, !path.isEmpty else { return nil }
        return ThumbnailKey(videoID: videoID, path: path, epoch: model.thumbnailEpoch, scale: displayScale, width: width)
    }
}

extension VideoThumbnail {
    /// Fills the width it is given at 16:9. The picture is an overlay so that its own shape, or a missing picture, can't
    /// change the size.
    func wide() -> some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay { self }
            .clipped()
    }
}
