import Foundation

/// What the server found when it compared the picture and sound of two likely matches.
public enum DuplicateMatch: String, Codable, Sendable {
    case pictureAndSound
    /// The same sound over other pictures.
    case soundOnly
    /// The same pictures with other sound.
    case pictureOnly
    /// Compared, without a clear answer.
    case unclear
    /// Not compared yet.
    case waiting
}

/// One file in a group of duplicates, with everything the comparison shows.
public struct DuplicateCopy: Codable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var path: String
    public var title: String
    public var channel: String
    public var youtubeID: String
    /// `yyyyMMdd`
    public var uploadDate: String?
    public var duration: Double?
    public var fileSize: Int64
    public var fileMTime: TimeInterval
    /// Nil until the server has read the streams. False when it could not.
    public var readable: Bool?
    public var videoCodec: String?
    public var audioCodec: String?
    public var width: Int?
    public var height: Int?
    /// Nil when YouTube has not been asked.
    public var goneFromYouTube: Bool?
    public var hasInfoJSON: Bool
    public var hasThumbnail: Bool
    public var watchStatus: WatchStatus
    public var watchPosition: TimeInterval
    public var isFavorite: Bool
    /// The user plans to delete this file.
    public var isMarked: Bool

    public init(
        id: Int64,
        path: String,
        title: String,
        channel: String = "",
        youtubeID: String = "",
        uploadDate: String? = nil,
        duration: Double? = nil,
        fileSize: Int64 = 0,
        fileMTime: TimeInterval = 0,
        readable: Bool? = nil,
        videoCodec: String? = nil,
        audioCodec: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        goneFromYouTube: Bool? = nil,
        hasInfoJSON: Bool = false,
        hasThumbnail: Bool = false,
        watchStatus: WatchStatus = .unwatched,
        watchPosition: TimeInterval = 0,
        isFavorite: Bool = false,
        isMarked: Bool = false
    ) {
        self.id = id
        self.path = path
        self.title = title
        self.channel = channel
        self.youtubeID = youtubeID
        self.uploadDate = uploadDate
        self.duration = duration
        self.fileSize = fileSize
        self.fileMTime = fileMTime
        self.readable = readable
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.width = width
        self.height = height
        self.goneFromYouTube = goneFromYouTube
        self.hasInfoJSON = hasInfoJSON
        self.hasThumbnail = hasThumbnail
        self.watchStatus = watchStatus
        self.watchPosition = watchPosition
        self.isFavorite = isFavorite
        self.isMarked = isMarked
    }

    /// The YouTube id outlives a rename or another download of the same video. The row's id stands in without one.
    var dismissalKey: String {
        youtubeID.isEmpty ? "file:\(id)" : "youtube:\(youtubeID)"
    }

    var knownDuration: Double? {
        duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// Bits per second over the whole file, picture and sound together.
    public var bitrate: Double? {
        knownDuration.map { Double(fileSize) * 8 / $0 }
    }

    public var isSoundOnly: Bool { readable == true && videoCodec == nil && audioCodec != nil }
    public var videoLabel: String { readable == true ? MediaProbe.videoLabel(videoCodec) : unreadLabel }
    public var audioLabel: String { readable == true ? MediaProbe.audioLabel(audioCodec) : unreadLabel }
    public var resolutionLabel: String {
        guard readable == true else { return unreadLabel }
        return MediaProbe.pictureLabel(width: width, height: height)
    }

    private var unreadLabel: String { readable == false ? "Couldn't be read" : "Not read yet" }
}

public struct DuplicateGroup: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Every copy has the same YouTube id.
        case sameVideo
        /// Different YouTube ids, with nearly the same title and length.
        case likely
    }

    public var kind: Kind
    /// The suggested copy comes first.
    public var copies: [DuplicateCopy]
    public var suggestionReason: String
    /// Why a person should look before deleting anything. Nil when the suggestion can be taken as it is.
    public var caution: String?
    /// Every copy is marked, and no other file has the YouTube id of one of them.
    public var noneStays = false
    /// How likely copies match, by the weakest pair. Nil for the same YouTube video, and from an older server.
    public var match: DuplicateMatch?
    /// The user said that these are different videos. Nil means no.
    public var dismissed: Bool?

    public var id: String {
        "\(dismissed == true ? "dismissed" : kind.rawValue) \(copies.map(\.id).min() ?? 0)"
    }
    public var suggestedID: Int64 { copies.first?.id ?? 0 }
}

public struct DuplicateReport: Codable, Sendable, Equatable {
    public var groups: [DuplicateGroup]
    /// Videos the user said are different, which are left out of `groups`. Nil from an older server.
    public var dismissed: [DuplicateGroup]?
    /// Videos whose picture and sound the server has yet to compare.
    public var comparing: Int?
}

/// Says that each of `ids` is a different video than each of `others`, or takes that back.
struct DuplicateDismissal: Codable, Sendable {
    var ids: [Int64]
    var others: [Int64]
    var dismissed: Bool
}

/// Two videos the user said are different, in either order.
struct DuplicatePair: Hashable, Sendable {
    var first: String
    var second: String

    init(_ lhs: String, _ rhs: String) {
        first = min(lhs, rhs)
        second = max(lhs, rhs)
    }

    init(_ lhs: DuplicateCopy, _ rhs: DuplicateCopy) {
        self.init(lhs.dismissalKey, rhs.dismissalKey)
    }
}

/// What is known about likely matches beyond their titles and lengths.
struct DuplicateEvidence: Sendable {
    var prints: [Int64: ContentPrint] = [:]
    var dismissed: Set<DuplicatePair> = []
}

struct DuplicateMarks: Codable, Sendable {
    var ids: [Int64]
    var marked: Bool
}

struct DuplicateFolder: Codable, Sendable {
    var folder: String
}

enum DuplicateFinder {
    /// Same-video groups first, each kind with the most space to regain on top.
    static func groups(
        _ copies: [DuplicateCopy],
        evidence: DuplicateEvidence = DuplicateEvidence()
    ) -> [DuplicateGroup] {
        let (same, singles) = split(copies)
        var groups = sorted(same) + sorted(likely(singles, evidence))
        for index in groups.indices {
            let group = groups[index]
            guard group.copies.allSatisfy(\.isMarked) else { continue }
            let ids = Set(group.copies.map(\.id))
            // A likely match is no proof that the video stays, so only a copy with the same YouTube id counts.
            groups[index].noneStays = !same.contains { other in
                other.copies.contains { ids.contains($0.id) } && other.copies.contains { !$0.isMarked }
            }
        }
        return groups
    }

    /// Groups with the same YouTube id, and one copy of every video to compare with other uploads.
    private static func split(_ copies: [DuplicateCopy]) -> (same: [DuplicateGroup], singles: [DuplicateCopy]) {
        var byID: [String: [DuplicateCopy]] = [:]
        var singles: [DuplicateCopy] = []
        for copy in copies {
            if copy.youtubeID.isEmpty {
                singles.append(copy)
            } else {
                byID[copy.youtubeID, default: []].append(copy)
            }
        }
        var same: [DuplicateGroup] = []
        for files in byID.values {
            if files.count == 1 {
                singles.append(files[0])
            } else {
                let group = makeGroup(.sameVideo, files)
                same.append(group)
                // The suggested copy stands for its group when other uploads are compared.
                singles.append(group.copies[0])
            }
        }
        return (same, singles)
    }

    /// Videos the user said are different, joined where they share one.
    static func dismissedGroups(_ copies: [DuplicateCopy], pairs: Set<DuplicatePair>) -> [DuplicateGroup] {
        guard !pairs.isEmpty else { return [] }
        let present = Dictionary(split(copies).singles.map { ($0.dismissalKey, $0) }) { first, _ in first }
        var sets: [Set<String>] = []
        for pair in pairs where present[pair.first] != nil && present[pair.second] != nil {
            var joined: Set<String> = [pair.first, pair.second]
            sets.removeAll { set in
                guard !set.isDisjoint(with: joined) else { return false }
                joined.formUnion(set)
                return true
            }
            sets.append(joined)
        }
        return sorted(sets.map { keys in
            var group = makeGroup(.likely, keys.compactMap { present[$0] })
            group.caution = nil
            group.dismissed = true
            return group
        })
    }

    /// This video and its copies, nearest first, then the copies of those.
    static func related(to id: Int64, in groups: [DuplicateGroup]) -> [DuplicateCopy] {
        var found: [DuplicateCopy] = []
        var seen: Set<Int64> = []
        var next = [id]
        while !next.isEmpty {
            let id = next.removeFirst()
            for group in groups where group.copies.contains(where: { $0.id == id }) {
                for copy in group.copies where seen.insert(copy.id).inserted {
                    found.append(copy)
                    next.append(copy.id)
                }
            }
        }
        return found
    }

    private static func sorted(_ groups: [DuplicateGroup]) -> [DuplicateGroup] {
        func extra(_ group: DuplicateGroup) -> Int64 {
            group.copies.dropFirst().reduce(Int64(0)) { $0 + $1.fileSize }
        }
        return groups.sorted { (lhs: DuplicateGroup, rhs: DuplicateGroup) -> Bool in
            let left = extra(lhs)
            let right = extra(rhs)
            return left == right ? lhs.suggestedID < rhs.suggestedID : left > right
        }
    }

    // MARK: Likely matches

    static let lengthTolerance = 3.0

    private struct Entry {
        var copy: DuplicateCopy
        var length: Double
        var title: TitleKey
    }

    /// Shortest first.
    private static func entries(_ copies: [DuplicateCopy]) -> [Entry] {
        copies.compactMap { copy -> Entry? in
            guard let length = copy.knownDuration, let title = TitleKey(copy.title) else { return nil }
            return Entry(copy: copy, length: length, title: title)
        }.sorted { $0.length == $1.length ? $0.copy.id < $1.copy.id : $0.length < $1.length }
    }

    /// Videos whose title and length are close enough to another's to compare their picture and sound.
    static func worthComparing(_ copies: [DuplicateCopy], dismissed: Set<DuplicatePair>) -> Set<Int64> {
        let entries = entries(split(copies).singles)
        var result: Set<Int64> = []
        for (index, entry) in entries.enumerated() {
            for other in entries[(index + 1)...] {
                guard other.length - entry.length <= lengthTolerance else { break }
                if entry.title.nearlyEquals(other.title), !dismissed.contains(DuplicatePair(entry.copy, other.copy)) {
                    result.formUnion([entry.copy.id, other.copy.id])
                }
            }
        }
        return result
    }

    /// Nil when these are different videos.
    private static func match(_ lhs: Entry, _ rhs: Entry, _ evidence: DuplicateEvidence) -> DuplicateMatch? {
        guard lhs.title.nearlyEquals(rhs.title),
              !evidence.dismissed.contains(DuplicatePair(lhs.copy, rhs.copy)) else { return nil }
        // Another name in the same place, as in two songs from one concert. Only the videos can say otherwise.
        let renamed = lhs.title.swapsWord(with: rhs.title)
        guard let left = evidence.prints[lhs.copy.id], let right = evidence.prints[rhs.copy.id] else {
            return renamed ? nil : .waiting
        }
        let sound = ContentPrint.sound(left, right)
        let picture = ContentPrint.picture(left, right)
        switch (sound, picture) {
        case (.same, .different): return .soundOnly
        case (.same, _): return .pictureAndSound
        case (.different, .same):
            // Two songs can share an album cover.
            return left.isStill && right.isStill ? nil : .pictureOnly
        case (.different, _), (.unknown, .different): return nil
        case (.unclear, .same), (.unknown, .same): return .pictureAndSound
        case (.unclear, _), (.unknown, _): return renamed ? nil : .unclear
        }
    }

    private static func likely(_ copies: [DuplicateCopy], _ evidence: DuplicateEvidence) -> [DuplicateGroup] {
        let entries = entries(copies)
        var groups: [[Entry]] = []
        var matches: [Set<DuplicateMatch>] = []
        // Lengths only grow, so a group whose shortest member is too far behind can't gain another.
        var open: [Int] = []
        for entry in entries {
            open.removeAll { entry.length - groups[$0][0].length > lengthTolerance }
            // A new member has to match everyone, so near matches can't chain into unrelated videos.
            var joined = false
            for index in open {
                let found = groups[index].map { match($0, entry, evidence) }
                guard !found.contains(nil) else { continue }
                groups[index].append(entry)
                matches[index].formUnion(found.compactMap { $0 })
                joined = true
                break
            }
            if !joined {
                open.append(groups.count)
                groups.append([entry])
                matches.append([])
            }
        }
        let weakest: [DuplicateMatch] = [.waiting, .unclear, .soundOnly, .pictureOnly, .pictureAndSound]
        return groups.indices.filter { groups[$0].count > 1 }.map { index in
            var group = makeGroup(.likely, groups[index].map(\.copy))
            group.match = weakest.first { matches[index].contains($0) }
            group.caution = group.match.map(caution)
            return group
        }
    }

    private static func caution(_ match: DuplicateMatch) -> String {
        switch match {
        case .pictureAndSound:
            "The picture and sound match, but these are different uploads. Take a look before you mark one."
        case .soundOnly:
            "The sound is the same and the picture is different. Deleting one loses its picture."
        case .pictureOnly:
            "The picture is the same and the sound is different. Deleting one loses its sound."
        case .unclear:
            "The titles and lengths match. The server couldn't tell from the picture and sound, "
                + "so check that they are the same video."
        case .waiting:
            "Only the titles and lengths match so far. The server has not compared the picture and sound."
        }
    }

    /// The words of a title, ignoring case, accents, and punctuation.
    struct TitleKey {
        private var words: Set<String>
        /// Episode and part numbers. Titles with different numbers are different videos.
        private var numbers: [String]

        init?(_ title: String) {
            let plain: String = title.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: nil
            )
            let parts: [String] = plain.split { !$0.isLetter && !$0.isNumber }.map { String($0) }
            guard !parts.isEmpty else { return nil }
            words = Set(parts)
            numbers = parts.filter { word in word.contains { $0.isNumber } }.sorted()
        }

        func nearlyEquals(_ other: TitleKey) -> Bool {
            guard numbers == other.numbers else { return false }
            let shared = words.intersection(other.words).count
            return Double(shared) >= 0.75 * Double(words.union(other.words).count)
        }

        /// Words that describe an upload and not what is in it.
        private static let describing: Set<String> = [
            "official", "video", "videos", "audio", "music", "clip", "lyric", "lyrics", "visualizer", "hd", "hq", "uhd",
            "sd", "fhd", "remaster", "remastered", "restored", "upscaled", "full", "complete", "version", "original",
            "quality", "high", "best", "new", "reupload", "reuploaded", "upload", "the", "a", "an", "and", "of", "in",
            "on", "at", "by", "from", "with", "feat", "ft", "featuring",
        ]

        /// Each title has a word of its own that the other lacks, such as the name of another song.
        func swapsWord(with other: TitleKey) -> Bool {
            let mine = words.subtracting(other.words).subtracting(Self.describing)
            let theirs = other.words.subtracting(words).subtracting(Self.describing)
            guard !theirs.isEmpty else { return false }
            return mine.contains { word in !theirs.contains { Self.isSpelling(word, of: $0) } }
        }

        /// One letter added, dropped, or changed, as in "colour" and "color".
        private static func isSpelling(_ lhs: String, of rhs: String) -> Bool {
            let (short, long) = lhs.count <= rhs.count ? (Array(lhs), Array(rhs)) : (Array(rhs), Array(lhs))
            guard short.count >= 4, long.count - short.count <= 1 else { return false }
            let head = zip(short, long).prefix { $0 == $1 }.count
            let tail = zip(short.reversed(), long.reversed()).prefix { $0 == $1 }.count
            return head + tail >= long.count - 1
        }
    }

    // MARK: Suggestion

    private static let reasons = [
        "The server can read it",
        "It has both picture and sound",
        "It is longer",
        "Higher resolution",
        "Better estimated quality for its codec",
        "It has a details file",
        "Uploaded earlier",
        "Larger file",
    ]

    static func makeGroup(_ kind: DuplicateGroup.Kind, _ copies: [DuplicateCopy]) -> DuplicateGroup {
        let lengths = copies.compactMap(\.knownDuration)
        let longest = lengths.max() ?? 0
        let slack = max(lengthTolerance, longest * 0.02)
        // A copy that has not been read yet must not lose to one that has.
        let mediaKnown = copies.allSatisfy { $0.readable != nil }

        func keys(_ copy: DuplicateCopy) -> [Int64] {
            let usable = mediaKnown && copy.readable == true
            var quality: Int64 = 0
            if usable, let bitrate = copy.bitrate, bitrate > 0 {
                // Steps of about 15%, so a trivial difference doesn't decide.
                quality = Int64(log(bitrate * efficiency(copy.videoCodec)) / log(1.15))
            }
            let uploaded = copy.uploadDate.flatMap { Int64($0) } ?? 99_999_999
            return [
                usable ? 1 : 0,
                usable && copy.videoCodec != nil && copy.audioCodec != nil ? 1 : 0,
                longest - (copy.knownDuration ?? 0) <= slack ? 1 : 0,
                usable ? lines(copy) : 0,
                quality,
                copy.hasInfoJSON ? 1 : 0,
                kind == .likely ? -uploaded : 0,
                copy.fileSize,
            ]
        }

        let ranked = copies.map { ($0, keys($0)) }.sorted { lhs, rhs in
            if lhs.1 == rhs.1 { return lhs.0.id < rhs.0.id }
            return rhs.1.lexicographicallyPrecedes(lhs.1)
        }
        var reason = "The copies look the same"
        if ranked.count > 1, let index = ranked[0].1.indices.first(where: { ranked[0].1[$0] != ranked[1].1[$0] }) {
            reason = reasons[index]
        }

        var caution: String?
        if kind == .likely {
            caution = "These have different YouTube ids. Check that they are the same video before you mark one."
        } else if lengths.count < copies.count {
            caution = "The length of a copy is not known. Check that every copy is complete."
        } else if longest - (lengths.min() ?? longest) > slack {
            caution = "The lengths differ by \(Format.duration(longest - (lengths.min() ?? 0))). "
                + "One copy may be incomplete, or these may be different videos."
        } else if !mediaKnown {
            caution = "The server has not read every copy yet, so the suggestion doesn't know their resolution."
        } else if copies.contains(where: { $0.readable == false }) {
            caution = "The server couldn't read one of these files."
        }
        return DuplicateGroup(kind: kind, copies: ranked.map(\.0), suggestionReason: reason, caution: caution)
    }

    private static func lines(_ copy: DuplicateCopy) -> Int64 {
        let label = MediaProbe.resolutionLabel(width: copy.width, height: copy.height)
        return MediaProbe.resolutionSteps.first { "\($0)p" == label }.map(Int64.init) ?? 0
    }

    /// Roughly how much further each bit goes than in H.264.
    private static func efficiency(_ codec: String?) -> Double {
        switch codec {
        case "av1": 1.7
        case "vp9", "hevc": 1.4
        case "mpeg4", "mpeg2video", "mpeg1video": 0.6
        default: 1
        }
    }
}
