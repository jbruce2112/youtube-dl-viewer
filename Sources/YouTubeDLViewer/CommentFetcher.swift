import Foundation
import YouTubeDLViewerCore

enum CommentFetchOutcome: Sendable {
    case comments([SavedComment])
    case unavailable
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
