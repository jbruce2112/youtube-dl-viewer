import CoreFoundation
import Foundation
#if os(Linux)
import Crypto
#else
import CryptoKit
#endif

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

/// Videos left out of grouping because nobody has recorded whether they have tags.
public struct TagWait: Equatable, Sendable {
    public static let youTube = "YouTube"

    public var count: Int
    /// Where the videos came from, without repeats, in alphabetical order.
    public var sites: [String]

    public init(count: Int = 0, sites: [String] = []) {
        self.count = count
        self.sites = sites
    }

    /// A video with an id and no page is from YouTube.
    static func site(webpageURL: String) -> String {
        let page = webpageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !page.isEmpty else { return youTube }
        guard var host = URLComponents(string: page)?.host?.lowercased(), !host.isEmpty else { return "an unknown site" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let isYouTube = ["youtube.com", "youtu.be"].contains { host == $0 || host.hasSuffix("." + $0) }
        return isYouTube ? youTube : host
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
            if type == "output_text" || type == "text", let text = item["text"] as? String, !text.isEmpty {
                parts.append(text)
                continue
            }
            guard type == "message" || type == nil || item["role"] as? String == "assistant" else { continue }
            if let content = item["content"] as? String, !content.isEmpty {
                parts.append(content)
            } else if let content = item["content"] as? [[String: Any]] {
                for block in content {
                    if let text = textBlock(block) {
                        parts.append(text)
                    }
                }
            }
        }
        let joined = parts.joined()
        return joined.isEmpty ? nil : joined
    }

    public static func assignments(in text: String) -> [SubjectAssignment] {
        let cleaned = stripInvisibles(stripFence(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        if let parsed = assignmentRows(in: cleaned) { return parsed }
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}"),
              start < end else { return [] }
        return assignmentRows(in: String(cleaned[start...end])) ?? []
    }

    /// Note shown when a grouping pass ends. It names what is left over, so a finished library never claims to be waiting.
    /// `deferred` counts videos xAI gave no readable answer for, including ones set aside by an earlier pass.
    public static func finishedNote(total: Int, waiting: TagWait, deferred: Int) -> String? {
        guard total > 0 else { return nil }
        var parts = [savedNote]
        if waiting.count > 0 {
            parts.append("\(videos(waiting.count)) waiting for \(tagSource(waiting.sites)).")
        }
        if deferred > 0 {
            parts.append("\(deferred) \(deferred == 1 ? "video" : "videos") could not be grouped and will be tried again within a week.")
        }
        return parts.joined(separator: " ")
    }

    private static func videos(_ count: Int) -> String {
        count == 1 ? "1 video is" : "\(count) videos are"
    }

    private static func tagSource(_ sites: [String]) -> String {
        switch sites.count {
        case 1 where sites[0] == TagWait.youTube: return "YouTube tags"
        case 1: return "tags from \(sites[0])"
        case 2, 3: return "tags from \(sites.dropLast().joined(separator: ", ")) and \(sites[sites.count - 1])"
        default: return "tags"
        }
    }

    private static let savedNote = "Subjects saved."

    /// Whether a note from the server came from a pass that finished. Videos it left over are tried again
    /// without help, so they do not count as a problem. Any wording this build does not know does.
    public static func isSettled(note: String) -> Bool {
        note.hasPrefix(savedNote)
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

    private static func textBlock(_ block: [String: Any]) -> String? {
        let blockType = block["type"] as? String
        if blockType == nil || blockType == "output_text" || blockType == "text",
           let text = block["text"] as? String, !text.isEmpty {
            return text
        }
        let object = block["json"] ?? block["parsed"]
        guard let object, JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    private static func assignmentRows(in text: String) -> [SubjectAssignment]? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let nested = json as? String { return assignmentRows(in: nested) }
        let rows: [[String: Any]]?
        if let object = json as? [String: Any] {
            rows = object["assignments"] as? [[String: Any]]
        } else {
            rows = json as? [[String: Any]]
        }
        guard let rows else { return nil }
        var seen: Set<Int64> = []
        var result: [SubjectAssignment] = []
        for row in rows {
            guard let id = integer(row["id"]), seen.insert(id).inserted else { continue }
            result.append(SubjectAssignment(id: id, subjects: subjectNames(row["subjects"])))
        }
        return result
    }

    private static func subjectNames(_ value: Any?) -> [String] {
        if let names = value as? [String] { return names }
        if let name = value as? String { return [name] }
        if let values = value as? [Any] { return values.compactMap { $0 as? String } }
        return []
    }

    /// Watermarks and format characters sit inside the JSON and make a valid list fail to parse.
    private static func stripInvisibles(_ text: String) -> String {
        String(text.unicodeScalars.filter { scalar in
            scalar.value != 0xFEFF && !scalar.properties.isDefaultIgnorableCodePoint
        })
    }

    private static func stripFence(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// JSON numbers 0 and 1 bridge to Bool on Apple platforms, so `value is Bool` cannot be used here.
    /// A real JSON boolean is a CFBoolean. The video with sqlite id 1 was dropped on every pass.
    private static func integer(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            return number.int64Value
        }
        if let text = value as? String { return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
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

/// How a grouping pass reacts when a reply cannot be saved.
/// A busy API is retried. An unreadable reply shrinks the batch. One video that stays unreadable is left for the next run.
public struct GroupingRun: Equatable, Sendable {
    public private(set) var limit: Int
    public private(set) var deferred: Set<Int64>
    public private(set) var waitSeconds: Int
    private var unreadables: Int
    private var transportFailures: Int
    private var strikes: [Int64: Int]
    private let fullSize: Int

    public init(batchSize: Int = SubjectGrouping.batchSize) {
        let size = max(1, batchSize)
        fullSize = size
        limit = size
        deferred = []
        waitSeconds = 0
        unreadables = 0
        transportFailures = 0
        strikes = [:]
    }

    public enum Step: Equatable {
        case advance
        case retry
    }

    /// `busy` is a network or rate-limit failure. `matched` counts assignment ids that belong to this batch.
    public mutating func record(batchIDs: [Int64], matched: Int, busy: Bool) -> Step {
        if !busy, matched > 0 {
            unreadables = 0
            transportFailures = 0
            waitSeconds = 0
            limit = fullSize
            if batchIDs.count == 1, let only = batchIDs.first {
                strikes[only] = nil
            }
            return .advance
        }
        if busy {
            transportFailures += 1
            waitSeconds = min(30, transportFailures * 2)
            return .retry
        }
        transportFailures = 0
        unreadables += 1
        waitSeconds = 2
        if batchIDs.count <= 1, let id = batchIDs.first {
            let count = strikes[id, default: 0] + 1
            strikes[id] = count
            if count >= 2 {
                deferred.insert(id)
                strikes[id] = nil
                unreadables = 0
                limit = fullSize
            }
            return .retry
        }
        if unreadables >= 2 {
            limit = max(1, batchIDs.count / 2)
            unreadables = 0
        }
        return .retry
    }
}
