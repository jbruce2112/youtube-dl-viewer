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
        // "Video unavailable. This content isn't available, try again later" is a block, not an answer.
        if isBlocked(stderr) { return false }
        let text = stderr.lowercased()
        let markers = [
            "video unavailable",
            "private video",
            "has been removed",
            "removed by the uploader",
            "has been terminated",
            "this video is unavailable",
            "sign in to confirm your age",
            "members-only",
            "not made this video available in your country",
            "content is currently unavailable",
            "http error 404",
            "404: not found",
        ]
        return markers.contains { text.contains($0) }
    }

    /// YouTube is refusing this computer for now. It says nothing about the video.
    public static func isBlocked(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        return ["not a bot", "try again later", "http error 429", "rate-limited"].contains { text.contains($0) }
    }

    /// Whether YouTube still has the video, from everything yt-dlp wrote to standard error. Nil when it did not say.
    /// An age check, a region block, or a members-only video is still there. A removed or private one is gone.
    /// `--ignore-no-formats-error` turns "Video unavailable" into a warning, so a run that worked can still say gone.
    public static func isGone(stderr: String, finished: Bool) -> Bool? {
        let text = stderr.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if isBlocked(stderr) { return nil }
        let restricted = [
            "confirm your age",
            "members-only",
            "join this channel",
            "in your country",
            "in your location",
        ]
        if restricted.contains(where: { text.contains($0) }) { return false }
        let removed = [
            "video unavailable",
            "this video is unavailable",
            "private video",
            "video is private",
            "has been removed",
            "removed by the uploader",
            "has been terminated",
        ]
        if removed.contains(where: { text.contains($0) }) { return true }
        return finished ? false : nil
    }

    /// Standard error without the warnings, which can mention a 404 for something other than the video.
    public static func errors(in stderr: String) -> String {
        stderr.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("WARNING:") }
            .joined(separator: "\n")
    }

    /// Stable key for the local retry list. The same YouTube id shares one entry across duplicate rows.
    public static func retryKey(videoID: String, webpageURL: String) -> String {
        let id = videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !id.isEmpty { return "id:\(id)" }
        return "url:\(webpageURL.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}
