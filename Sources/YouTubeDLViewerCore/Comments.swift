import CoreFoundation
import Foundation

/// One saved top-level YouTube comment. Keyed by the YouTube id, so it outlives the video file.
public struct SavedComment: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var author: String
    public var text: String
    public var likeCount: Int
    public var publishedAt: TimeInterval?

    public init(id: String, author: String, text: String, likeCount: Int, publishedAt: TimeInterval?) {
        self.id = id
        self.author = author
        self.text = text
        self.likeCount = likeCount
        self.publishedAt = publishedAt
    }
}

public struct CommentArchiveEntry: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var title: String
    public var channel: String
    public var webpageURL: String
    public var commentCount: Int

    public init(id: String, title: String, channel: String, webpageURL: String, commentCount: Int) {
        self.id = id
        self.title = title
        self.channel = channel
        self.webpageURL = webpageURL
        self.commentCount = commentCount
    }
}

public struct CommentFetchTarget: Equatable, Sendable, Codable {
    public var youtubeID: String
    public var title: String
    public var channel: String
    public var webpageURL: String

    public init(youtubeID: String, title: String, channel: String, webpageURL: String) {
        self.youtubeID = youtubeID
        self.title = title
        self.channel = channel
        self.webpageURL = webpageURL
    }
}

/// The top comments from one `yt-dlp --dump-single-json` object.
public enum YouTubeComments {
    public static let maximumCount = 30

    /// Top-level comments, at most `maximumCount`. Nil when the payload is not a video object.
    public static func parse(data: Data) -> [SavedComment]? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let looksLikeVideo = json["id"] != nil || json["title"] != nil || json["comments"] != nil
        guard looksLikeVideo else { return nil }
        guard let raw = json["comments"] else { return [] }
        if raw is NSNull { return [] }
        guard let rows = raw as? [Any] else { return nil }
        var comments: [SavedComment] = []
        var seen: Set<String> = []
        for row in rows {
            guard comments.count < maximumCount, let object = row as? [String: Any] else { continue }
            if let parent = object["parent"] as? String {
                let trimmed = parent.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed != "root" { continue }
            }
            let text = (object["text"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { continue }
            let provided = (object["id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let id = provided.isEmpty ? "comment-\(comments.count + 1)" : provided
            guard seen.insert(id).inserted else { continue }
            let author = (object["author"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            comments.append(
                SavedComment(
                    id: id,
                    author: author,
                    text: text,
                    likeCount: integer(object["like_count"]),
                    publishedAt: timestamp(object["timestamp"])
                )
            )
        }
        return comments
    }

    /// JSON numbers 0 and 1 bridge to Bool. Only a real JSON boolean is rejected.
    private static func integer(_ value: Any?) -> Int {
        guard let number = value as? NSNumber else { return 0 }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return 0 }
        return number.intValue
    }

    private static func timestamp(_ value: Any?) -> TimeInterval? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let seconds = number.doubleValue
        guard seconds > 0 else { return nil }
        return seconds
    }
}
