import Foundation
@testable import YouTubeDLViewerCore

/// What Mac apps sent while they asked YouTube themselves. The server still answers them.
extension RemoteIndex {
    func saveComments(
        youtubeID: String, title: String, channel: String, webpageURL: String, comments: [SavedComment]
    ) async throws {
        let body = IndexCommentSave(
            youtubeID: youtubeID, title: title, channel: channel, webpageURL: webpageURL, comments: comments
        )
        let _: IndexAck = try await send("PUT", library("comments"), body: try IndexJSON.data(body))
    }

    func saveThumbnail(videoID: Int64, image: Data) async throws -> String {
        let saved: IndexThumbnailSave = try await send("PUT", library("videos/\(videoID)/thumbnail"), body: image)
        return saved.thumbnailPath
    }

    func recordThumbnailMiss(videoID: Int64) async throws -> Bool {
        let body: IndexUpdated = try await send("POST", library("videos/\(videoID)/thumbnail/miss"))
        return body.updated
    }

    func saveAvailability(youtubeID: String, gone: Bool) async throws {
        let body = try IndexJSON.data(IndexAvailability(youtubeID: youtubeID, gone: gone))
        let _: IndexAck = try await send("PUT", library("availability"), body: body)
    }
}
