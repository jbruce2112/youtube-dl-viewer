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

    public static func isPermanentFailure(_ stderr: String) -> Bool {
        let text = stderr.lowercased()
        let markers = [
            "video unavailable",
            "private video",
            "has been removed",
            "removed by the uploader",
            "has been terminated",
            "this video is unavailable",
        ]
        return markers.contains { text.contains($0) }
    }
}
