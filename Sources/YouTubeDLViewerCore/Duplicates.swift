import Foundation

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
        guard let width, let height else { return "Unknown" }
        return "\(MediaProbe.resolutionLabel(width: width, height: height)) (\(width)×\(height))"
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

    public var id: String { "\(kind.rawValue) \(copies.map(\.id).min() ?? 0)" }
    public var suggestedID: Int64 { copies.first?.id ?? 0 }
}

public struct DuplicateReport: Codable, Sendable, Equatable {
    public var groups: [DuplicateGroup]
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
    static func groups(_ copies: [DuplicateCopy]) -> [DuplicateGroup] {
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
        var groups = sorted(same) + sorted(likely(singles).map { makeGroup(.likely, $0) })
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

    private static func likely(_ copies: [DuplicateCopy]) -> [[DuplicateCopy]] {
        struct Entry {
            var copy: DuplicateCopy
            var length: Double
            var title: TitleKey
        }
        let entries = copies.compactMap { copy -> Entry? in
            guard let length = copy.knownDuration, let title = TitleKey(copy.title) else { return nil }
            return Entry(copy: copy, length: length, title: title)
        }.sorted { $0.length == $1.length ? $0.copy.id < $1.copy.id : $0.length < $1.length }

        var groups: [[Entry]] = []
        // Lengths only grow, so a group whose shortest member is too far behind can't gain another.
        var open: [Int] = []
        for entry in entries {
            open.removeAll { entry.length - groups[$0][0].length > lengthTolerance }
            // A new member has to match everyone, so near matches can't chain into unrelated videos.
            if let match = open.first(where: { groups[$0].allSatisfy { $0.title.nearlyEquals(entry.title) } }) {
                groups[match].append(entry)
            } else {
                open.append(groups.count)
                groups.append([entry])
            }
        }
        return groups.filter { $0.count > 1 }.map { $0.map(\.copy) }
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
