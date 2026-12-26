import Foundation

public struct VideoCollection: Identifiable, Equatable, Codable, Sendable {
    public var tag: String
    public var name: String
    public var count: Int
    public var id: String { tag }

    public init(tag: String, name: String, count: Int) {
        self.tag = tag
        self.name = name
        self.count = count
    }
}

public struct TagFetchTarget: Equatable, Sendable, Codable {
    public var id: Int64
    public var videoID: String
    public var webpageURL: String

    public init(id: Int64, videoID: String, webpageURL: String) {
        self.id = id
        self.videoID = videoID
        self.webpageURL = webpageURL
    }
}

public struct TopicTag: Equatable, Sendable {
    public var key: String
    public var name: String

    public init(key: String, name: String) {
        self.key = key
        self.name = name
    }
}

/// Subjects used to build collections. A tag is a normalized phrase, not a channel.
public enum TopicTags {
    public static let minimumCollectionSize = 3
    /// A tag on more of the library than this is too broad to be a collection.
    public static let maximumFraction = 0.20

    /// Words and title phrases worth grouping on. Description text is capped so a long synopsis cannot flood the index.
    public static func derived(title: String, description: String) -> [TopicTag] {
        var tags: [TopicTag] = []
        var seen: Set<String> = []
        func add(_ key: String) {
            guard seen.insert(key).inserted else { return }
            tags.append(TopicTag(key: key, name: titleCase(key)))
        }

        let titleWords = tokens(in: title)
        let phrases = bigrams(in: titleWords)
        let covered = Set(phrases.flatMap { $0.split(separator: " ").map(String.init) })
        for word in contentWords(in: titleWords).prefix(10) where !covered.contains(word) {
            add(word)
        }
        for phrase in phrases.prefix(6) {
            add(phrase)
        }
        let about = description.prefix(4_000)
        for word in contentWords(in: tokens(in: String(about))).prefix(12) {
            add(word)
        }
        return tags
    }

    /// A stored or fetched tag. Empty, tiny, and URL values are dropped.
    public static func normalize(_ raw: String) -> TopicTag? {
        let collapsed = raw
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count >= 3, collapsed.count <= 80 else { return nil }
        let key = collapsed.lowercased()
        if key.hasPrefix("http://") || key.hasPrefix("https://") { return nil }
        if stopwords.contains(key) { return nil }
        guard key.contains(where: \.isLetter) else { return nil }
        return TopicTag(key: key, name: collapsed)
    }

    public static func storedTags(_ text: String) -> [TopicTag] {
        var tags: [TopicTag] = []
        var seen: Set<String> = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tag = normalize(String(line)), seen.insert(tag.key).inserted else { continue }
            tags.append(tag)
        }
        return tags
    }

    private static func tokens(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in text.lowercased() {
            if character.isLetter || character.isNumber || character == "'" {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current.replacingOccurrences(of: "'", with: ""))
                current = ""
            }
        }
        if !current.isEmpty {
            words.append(current.replacingOccurrences(of: "'", with: ""))
        }
        return words
    }

    private static func contentWords(in tokens: [String]) -> [String] {
        tokens.filter(isContent)
    }

    /// Pairs of content words that sat next to each other, with no stopword between them.
    private static func bigrams(in tokens: [String]) -> [String] {
        var phrases: [String] = []
        var previous: String?
        for token in tokens {
            if isContent(token) {
                if let previous {
                    phrases.append(previous + " " + token)
                }
                previous = token
            } else {
                previous = nil
            }
        }
        return phrases
    }

    private static func isContent(_ word: String) -> Bool {
        word.count >= 3 && word.count <= 30 && word.contains(where: \.isLetter) && !stopwords.contains(word)
    }

    private static func titleCase(_ key: String) -> String {
        key.split(separator: " ").map { word in
            guard let first = word.first else { return String(word) }
            return first.uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "your", "you", "are", "was", "were", "been",
        "have", "has", "had", "not", "but", "its", "it's", "his", "her", "she", "him", "they", "them",
        "their", "what", "when", "where", "who", "why", "how", "all", "any", "can", "could", "would",
        "should", "will", "just", "than", "then", "into", "out", "off", "over", "under", "about", "after",
        "before", "because", "while", "there", "here", "also", "more", "most", "some", "such", "only",
        "other", "our", "ours", "your", "yours", "a", "an", "of", "to", "in", "on", "at", "by", "or", "as",
        "is", "it", "be", "if", "we", "he", "my", "me", "do", "did", "does", "so", "no", "yes", "up",
        "official", "video", "videos", "youtube", "hd", "uhd", "lyric", "lyrics", "audio", "remix",
        "show", "shows", "one", "two", "three", "four", "five", "time", "times", "like",
        "first", "second", "last", "bit", "bits", "thing", "things", "really", "very",
        "best", "free", "day", "days", "life", "love", "good", "great", "little", "still",
        "even", "much", "need", "want", "look", "back", "man", "men", "guy", "guys",
        "song", "songs", "make", "made", "know", "people", "world", "year", "years",
        "trailer", "subscribe", "channel", "watch", "full", "part", "episode", "episodes", "live",
        "feat", "featuring", "versus", "intro", "outro", "new", "now", "get", "got", "let", "lets",
        "www", "com", "http", "https", "html", "amp"
    ]
}
