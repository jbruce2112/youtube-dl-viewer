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
    /// Builds an FTS5 MATCH expression. Input without a letter or a digit returns nil so the caller lists everything.
    /// A YouTube URL searches its id exactly. Other text is an AND of prefix terms. A bare id is found in any scope.
    public static func matchExpression(for raw: String, scope: SearchScope) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !trimmed.contains(where: \.isWhitespace), let videoID = youtubeID(in: trimmed) {
            return quotedExact(videoID)
        }

        let tokens = tokenize(trimmed)
        guard !tokens.isEmpty else { return nil }
        let terms = tokens.map { scoped($0, scope: scope) }.joined(separator: " AND ")
        // Many ordinary words have the length of an id too, so this only adds to what the word finds.
        guard scope == .filename, isBareVideoID(trimmed) else { return terms }
        return "\(terms) OR video_id : \(quotedExact(trimmed))"
    }

    /// One expression per word, for finding words that are spread over a video's own text and the tags from YouTube, which
    /// have an index of their own. Nil for a search that those tags have no part in.
    static func words(in raw: String, scope: SearchScope) -> [(video: String, tags: String)]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope != .filename, youtubeID(in: trimmed) == nil || trimmed.contains(where: \.isWhitespace) else { return nil }
        let tokens = tokenize(trimmed)
        return tokens.isEmpty ? nil : tokens.map { (scoped($0, scope: scope), render($0)) }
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

    private static func isBareVideoID(_ text: String) -> Bool {
        text.range(of: #"^[0-9A-Za-z_-]{11}$"#, options: .regularExpression) != nil
    }

    private struct Token {
        var text: String
        var phrase: Bool
    }

    /// The index holds only letters and digits, so a lone "-" or "&" would match nothing and hide every video.
    private static func tokenize(_ raw: String) -> [Token] {
        split(raw).filter { token in
            token.text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        }
    }

    private static func split(_ raw: String) -> [Token] {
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
