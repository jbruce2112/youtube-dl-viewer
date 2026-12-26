import Foundation
import YouTubeDLViewerCore

enum ThumbnailFetchOutcome: Sendable {
    case image(Data)
    /// yt-dlp finished and wrote no image. Asking again will not help.
    case missing
    /// YouTube refused the video. The local retry list asks again later.
    case unavailable
    case retry
}

/// Downloads one thumbnail with yt-dlp. The index server stores the bytes.
enum ThumbnailFetcher {
    static func fetch(executable: URL, url: String, processBox: TagFetchBox) async -> ThumbnailFetchOutcome {
        await Task.detached {
            processBox.runThumbnail(executable: executable, url: url)
        }.value
    }
}
