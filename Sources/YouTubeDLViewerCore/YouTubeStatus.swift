import Foundation

/// How far the server is with the tags, comments, and thumbnails it gets from YouTube.
public struct YouTubeStatus: Codable, Equatable, Sendable {
    /// One video the server has just asked about, so an app that is open can show what arrived.
    public struct Finished: Codable, Equatable, Sendable {
        public var youtubeID: String
        public var at: Double
        public var thumbnails: [ThumbnailReady]
    }

    public var running = false
    /// Videos asked in this run, with or without an answer.
    public var completed = 0
    public var total = 0
    /// The YouTube id being asked about now.
    public var current: String?
    public var note: String?
    /// False when the note only says that everything went well.
    public var needsAttention = false
    /// When a pause ends, in seconds since 1970. Nil when fetching is not paused, and from an older server.
    public var pausedUntil: Double?
    /// The latest videos, oldest first. A visit that only checked that the video is still there is left out.
    public var finished: [Finished] = []

    public init() {}
}

struct IndexYouTubeID: Codable, Sendable {
    var youtubeID: String
}
