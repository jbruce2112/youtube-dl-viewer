import Foundation

public enum SearchScope: String, CaseIterable, Sendable, Hashable, Codable {
    case all
    case filename
    case metadata

    public var label: String {
        switch self {
        case .all: "All"
        case .filename: "Filename"
        case .metadata: "Metadata"
        }
    }
}

public enum SearchQuery {
    /// Builds an FTS5 MATCH expression. Empty input returns nil so the caller lists everything.
    /// A bare YouTube id or URL searches that id exactly. Other text is an AND of prefix terms.
    public static func matchExpression(for raw: String, scope: SearchScope) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !trimmed.contains(where: \.isWhitespace) {
            if let videoID = youtubeID(in: trimmed) ?? bareVideoID(trimmed) {
                return quotedExact(videoID)
            }
        }

        let tokens = tokenize(trimmed)
        guard !tokens.isEmpty else { return nil }
        return tokens.map { scoped($0, scope: scope) }.joined(separator: " AND ")
    }

    /// Whether a row saved on this device matches, for when the server can't be asked. It knows the title, channel,
    /// filename, and video id, but not the description or tags.
    public static func savedRow(_ row: VideoListRow, matches raw: String, scope: SearchScope) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = youtubeID(in: trimmed) { return row.videoID == id }
        if row.videoID == trimmed { return true }
        let fields = switch scope {
        case .all: [row.title, row.channel, row.filename]
        case .filename: [row.filename]
        case .metadata: [row.title, row.channel]
        }
        return tokenize(trimmed).allSatisfy { token in
            fields.contains { $0.localizedStandardContains(token.text) }
        }
    }

    public static func youtubeID(in text: String) -> String? {
        let lowered = text.lowercased()
        guard lowered.contains("youtube.com")
            || lowered.contains("youtu.be")
            || lowered.contains("youtube-nocookie.com")
        else { return nil }

        let patterns = [
            #"youtu\.be/([0-9A-Za-z_-]{11})"#,
            #"youtube(?:-nocookie)?\.com/(?:shorts|embed|live|v)/([0-9A-Za-z_-]{11})"#,
            #"[?&]v=([0-9A-Za-z_-]{11})"#,
        ]
        for pattern in patterns {
            if let id = firstCapture(pattern, in: text) {
                return id
            }
        }
        return nil
    }

    private static func bareVideoID(_ text: String) -> String? {
        guard text.range(of: #"^[0-9A-Za-z_-]{11}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return text
    }

    private struct Token {
        var text: String
        var phrase: Bool
    }

    private static func tokenize(_ raw: String) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var inQuotes = false

        func flushWord() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                tokens.append(Token(text: text, phrase: false))
            }
            current = ""
        }

        for character in raw {
            if character == "\"" {
                if inQuotes {
                    let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        tokens.append(Token(text: text, phrase: true))
                    }
                    current = ""
                    inQuotes = false
                } else {
                    flushWord()
                    inQuotes = true
                }
                continue
            }
            if character.isWhitespace, !inQuotes {
                flushWord()
                continue
            }
            current.append(character)
        }

        if inQuotes {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                tokens.append(Token(text: text, phrase: true))
            }
        } else {
            flushWord()
        }
        return tokens
    }

    private static func scoped(_ token: Token, scope: SearchScope) -> String {
        let rendered = render(token)
        switch scope {
        case .all:
            return rendered
        case .filename:
            return "filename : \(rendered)"
        case .metadata:
            let columns = ["title", "uploader", "channel", "description", "tags", "video_id", "playlist", "upload_date"]
            let parts = columns.map { "\($0) : \(rendered)" }
            return "(" + parts.joined(separator: " OR ") + ")"
        }
    }

    private static func render(_ token: Token) -> String {
        let escaped = token.text.replacingOccurrences(of: "\"", with: "\"\"")
        if token.phrase {
            return "\"\(escaped)\""
        }
        return "\"\(escaped)\"*"
    }

    private static func quotedExact(_ text: String) -> String {
        "\"\(text.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[capture])
    }
}
