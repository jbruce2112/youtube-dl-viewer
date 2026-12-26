import Foundation
import YouTubeDLViewerCore

enum CommentFetchOutcome: Sendable {
    /// `gone` is nil when yt-dlp did not say whether YouTube still has the video.
    case comments([SavedComment], gone: Bool?)
    case unavailable(gone: Bool?)
    case retry
}

/// Reads the top YouTube comments with yt-dlp. The index stores them, so a video is only asked once.
enum CommentFetcher {
    static func fetch(executable: URL, url: String, processBox: TagFetchBox) async -> CommentFetchOutcome {
        await Task.detached {
            processBox.runComments(executable: executable, url: url)
        }.value
    }
}
