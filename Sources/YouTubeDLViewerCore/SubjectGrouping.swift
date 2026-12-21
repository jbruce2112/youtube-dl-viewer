import CryptoKit
import Foundation

public struct SubjectCandidate: Equatable, Sendable {
    public var id: Int64
    public var title: String
    public var tags: [String]
    public var fingerprint: String

    public init(id: Int64, title: String, tags: [String], fingerprint: String) {
        self.id = id
        self.title = title
        self.tags = tags
        self.fingerprint = fingerprint
    }
}

public struct SubjectAssignment: Equatable, Sendable {
    public var id: Int64
    public var subjects: [String]

    public init(id: Int64, subjects: [String]) {
        self.id = id
        self.subjects = subjects
    }
}

public struct SubjectProgress: Equatable, Sendable {
    public var assigned: Int
    public var total: Int

    public init(assigned: Int, total: Int) {
        self.assigned = assigned
        self.total = total
    }
}

/// One batch of videos for the xAI Responses API. A video is sent with its title and YouTube tags.
public enum SubjectGrouping {
    public static let model = "grok-4.3"
    public static let batchSize = 32
    public static let endpoint = URL(string: "https://api.grok.com/v1/responses")!

    public static func fingerprint(title: String, tags: [String]) -> String {
        let keys = Set(tags.compactMap { TopicTags.normalize($0)?.key }).sorted()
        let text = collapse(title) + "\n" + keys.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// A subject name worth storing. Generic leftovers such as "music" or "official video" are dropped.
    public static func subject(from raw: String) -> TopicTag? {
        guard let tag = TopicTags.normalize(raw) else { return nil }
        let words = tag.key.split(separator: " ").map(String.init)
        guard words.contains(where: { !genericWords.contains($0) }) else { return nil }
        return tag
    }

    public static func requestBody(videos: [SubjectCandidate], existingSubjects: [String]) throws -> Data {
        let payload: [String: Any] = [
            "model": model,
            "store": false,
            "reasoning": ["effort": "none"],
            "max_output_tokens": 8192,
            "input": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userPrompt(videos: videos, existingSubjects: existingSubjects)],
            ],
            "text": [
                "format": [
                    "type": "json_schema",
                    "name": "subject_assignments",
                    "schema": assignmentSchema(),
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    /// Text from a Responses API body. Accepts `output_text` and `output[].content[].text`.
    public static func outputText(in data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let text = json["output_text"] as? String, !text.isEmpty { return text }
        guard let output = json["output"] as? [[String: Any]] else { return nil }
        var parts: [String] = []
        for item in output {
            let type = item["type"] as? String
            guard type == "message" || item["role"] as? String == "assistant" else { continue }
            if let content = item["content"] as? String, !content.isEmpty {
                parts.append(content)
            } else if let content = item["content"] as? [[String: Any]] {
                for block in content {
                    let blockType = block["type"] as? String
                    guard blockType == nil || blockType == "output_text" || blockType == "text" else { continue }
                    if let text = block["text"] as? String, !text.isEmpty {
                        parts.append(text)
                    }
                }
            }
        }
        let joined = parts.joined()
        return joined.isEmpty ? nil : joined
    }

    public static func assignments(in text: String) -> [SubjectAssignment] {
        let cleaned = stripFence(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let data = cleaned.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["assignments"] as? [[String: Any]] else { return [] }
        var seen: Set<Int64> = []
        var result: [SubjectAssignment] = []
        for row in rows {
            guard let id = integer(row["id"]), seen.insert(id).inserted else { continue }
            let subjects = row["subjects"] as? [String] ?? []
            result.append(SubjectAssignment(id: id, subjects: subjects))
        }
        return result
    }

    private static func userPrompt(videos: [SubjectCandidate], existingSubjects: [String]) -> String {
        var lines: [String] = ["Existing subjects:"]
        let names = existingSubjects
            .map(collapse)
            .filter { !$0.isEmpty }
            .prefix(120)
        if names.isEmpty {
            lines.append("(none yet)")
        } else {
            lines.append(contentsOf: names)
        }
        lines.append("")
        lines.append("Videos:")
        for video in videos {
            lines.append("id: \(video.id)")
            lines.append("title: \(collapse(video.title))")
            let tags = promptTags(video.tags)
            if tags.isEmpty {
                lines.append("tags: (none)")
            } else {
                lines.append("tags: \(tags.joined(separator: ", "))")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Specific tags go first so a long generic list does not crowd them out. Generic tags are still sent.
    private static func promptTags(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        var specific: [String] = []
        var generic: [String] = []
        for raw in tags {
            let collapsed = collapse(raw)
            guard collapsed.count >= 2, collapsed.count <= 60 else { continue }
            let key = collapsed.lowercased()
            if key.hasPrefix("http://") || key.hasPrefix("https://") { continue }
            guard seen.insert(key).inserted else { continue }
            let words = key.split(separator: " ").map(String.init)
            if words.allSatisfy({ genericWords.contains($0) }) {
                generic.append(collapsed)
            } else {
                specific.append(collapsed)
            }
        }
        return Array((specific + generic).prefix(12))
    }

    private static func collapse(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func stripFence(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private static func integer(_ value: Any?) -> Int64? {
        if value is Bool { return nil }
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static let systemPrompt = """
    You group videos from a personal archive into specific subjects.
    Give each video one to three subjects.
    A subject is a person, band, show, film, game, company, place, or other specific topic someone would look up.
    Reuse a name from the existing subjects list when it fits, and keep that spelling.
    Never split a name into pieces. "Smashing Pumpkins" is one subject.
    Do not answer with a generic word such as music, video, album, song, rock, interview, podcast, highlights, news, youtube, official, or live.
    Use the title and the tags. Tags are clues. Skip a tag that is only a generic word.
    Include every video id from the list.
    """

    private static func assignmentSchema() -> [String: Any] { [
        "type": "object",
        "additionalProperties": false,
        "required": ["assignments"],
        "properties": [
            "assignments": [
                "type": "array",
                "items": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["id", "subjects"],
                    "properties": [
                        "id": ["type": "integer"],
                        "subjects": [
                            "type": "array",
                            "minItems": 1,
                            "maxItems": 3,
                            "items": [
                                "type": "string",
                                "minLength": 1,
                                "maxLength": 80,
                            ],
                        ],
                    ],
                ],
            ],
        ],
    ] }

    /// Words that are not a collection on their own. A subject made only of these is dropped.
    private static let genericWords: Set<String> = [
        "album", "albums", "music", "rock", "pop", "interview", "interviews",
        "podcast", "podcasts", "highlight", "highlights", "news", "review", "reviews",
        "clip", "clips", "vlog", "vlogs", "youtube", "youtu", "join", "down", "take",
        "these", "see", "watch", "video", "videos", "song", "songs", "official", "live",
        "show", "shows", "audio", "remix", "lyric", "lyrics", "trailer", "channel",
        "full", "part", "episode", "episodes", "new", "best", "hd", "uhd",
    ]
}
