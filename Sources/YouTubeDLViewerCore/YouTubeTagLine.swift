import Foundation

/// One line of `yt-dlp --print '%(id)s\t%(tags)j'`.
public enum YouTubeTagLine {
    public static func parse(_ line: String) -> (id: String, tags: [String])? {
        let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let id = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let raw = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw == "NA" || raw == "null" || raw == "None" {
            return (id, [])
        }
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        if json is NSNull { return (id, []) }
        guard let array = json as? [Any] else { return nil }
        return (id, array.compactMap { $0 as? String })
    }

    /// YouTube (or the other host) refused the video. Another attempt on the next launch will fail the same way.
    /// A missing playable format is not one of these: `--ignore-no-formats-error` still prints the tags.
    public static func isPermanentFailure(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        let markers = [
            "video unavailable",
            "private video",
            "has been removed",
            "removed by the uploader",
            "has been terminated",
            "this video is unavailable",
            "sign in to confirm your age",
            "sign in to confirm you're not a bot",
            "members-only",
            "not made this video available in your country",
            "content is currently unavailable",
            "http error 404",
            "404: not found",
        ]
        return markers.contains { text.contains($0) }
    }

    /// Stable key for the local retry list. The same YouTube id shares one entry across duplicate rows.
    public static func retryKey(videoID: String, webpageURL: String) -> String {
        let id = videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { return "id:\(id)" }
        return "url:\(webpageURL.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
