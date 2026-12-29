import Foundation

/// Figures about one whole library. The index server works these out from the catalog.
public struct LibraryStats: Codable, Sendable, Equatable {
    /// One slice of a breakdown, such as a codec or a channel.
    public struct Share: Codable, Sendable, Equatable, Identifiable {
        public var name: String
        public var videos: Int
        public var bytes: Int64
        public var id: String { name }

        public init(name: String, videos: Int, bytes: Int64) {
            self.name = name
            self.videos = videos
            self.bytes = bytes
        }
    }

    public struct Month: Codable, Sendable, Equatable, Identifiable {
        /// `yyyy-MM`
        public var month: String
        public var videos: Int
        public var id: String { month }

        public init(month: String, videos: Int) {
            self.month = month
            self.videos = videos
        }
    }

    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public var id: Int64
        public var title: String

        public init(id: Int64, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// Files that share one YouTube id. `extraBytes` is the size of every copy except the largest.
    public struct Duplicate: Codable, Sendable, Equatable, Identifiable {
        public var youtubeID: String
        public var copies: [Item]
        public var extraBytes: Int64
        public var id: String { youtubeID }

        public init(youtubeID: String, copies: [Item], extraBytes: Int64) {
            self.youtubeID = youtubeID
            self.copies = copies
            self.extraBytes = extraBytes
        }
    }

    /// The server's daily copies of this library's database. The server decides what is late, so an app only shows it.
    public struct Backup: Codable, Sendable, Equatable {
        /// When the newest daily copy was made. Nil before the first one.
        public var lastCopy: Date?
        /// When the latest try was made, if it failed.
        public var failedAt: Date?
        public var failure: String?
        /// No copy was made in time, and no failure says why.
        public var overdue: Bool

        public init(lastCopy: Date? = nil, failedAt: Date? = nil, failure: String? = nil, overdue: Bool = false) {
            self.lastCopy = lastCopy
            self.failedAt = failedAt
            self.failure = failure
            self.overdue = overdue
        }

        public var line: String {
            guard let lastCopy else { return "No backup yet" }
            return "Last backup: \(Format.fileTimestamp(lastCopy))"
        }

        /// Nil when all is well.
        public var warning: String? {
            if let failedAt {
                let reason = failure.map { " " + $0 } ?? ""
                return "The backup on \(Format.fileTimestamp(failedAt)) failed.\(reason) The server will try again."
            }
            return overdue ? "The daily backup is late. The server's log may say why." : nil
        }
    }

    public var videos = 0
    public var bytes: Int64 = 0
    /// Running time of every video whose length is known.
    public var totalSeconds: Double = 0
    public var unknownLengths = 0

    /// Full length of each watched video, plus the saved position of each one in progress.
    /// The catalog does not count playback, so a second viewing adds nothing.
    public var watchedSeconds: Double = 0
    public var watchedVideos = 0
    public var inProgressVideos = 0

    public var videoCodecs: [Share] = []
    public var audioCodecs: [Share] = []
    public var resolutions: [Share] = []
    /// Files whose codecs have not been read yet.
    public var mediaPending = 0
    public var mediaReading = false
    /// False when the server has no ffprobe.
    public var mediaReaderInstalled = true

    /// The largest channels, biggest first.
    public var channels: [Share] = []
    public var channelCount = 0
    /// Space on the volume that holds the archive.
    public var freeBytes: Int64?
    public var volumeBytes: Int64?

    public var withComments = 0
    public var commentsChecked = 0
    public var withTags = 0
    public var withSubjects = 0

    /// Downloaded from YouTube by the app and stored by the server.
    public var downloadedThumbnails = 0
    /// A frame the server took from the video file.
    public var serverThumbnails = 0
    /// An image file that was already beside the video.
    public var sidecarThumbnails = 0
    /// Videos without a thumbnail. Sound-only files are counted in `soundOnlyWithoutThumbnail` instead.
    public var missingThumbnails = 0
    /// Files with no thumbnail and no picture to make one from. Nil from a server that does not count them.
    public var soundOnlyWithoutThumbnail: Int?

    public var duplicates: [Duplicate] = []
    public var duplicateFiles = 0
    public var duplicateBytes: Int64 = 0
    public var gone: [Item] = []
    /// Files with an id to look up. The rest cannot be checked.
    public var withYouTubeID = 0
    /// Videos YouTube has answered for since the server began recording it.
    public var availabilityChecked = 0
    public var unreadable: [Item] = []

    public var lastScan: Date?
    /// Nil from a server that does not report its backups.
    public var backup: Backup?
    /// The last 24 months, oldest first, including empty ones.
    public var addedByMonth: [Month] = []

    public init() {}

    static let largestChannelCount = 10
    static let monthCount = 24

    public static func fraction(_ part: Double, of whole: Double) -> Double {
        guard whole > 0 else { return 0 }
        return min(max(part / whole, 0), 1)
    }

    /// Whole percent. A few videos never read as 0%, and a few missing ones never read as 100%.
    public static func percent(_ part: Double, of whole: Double) -> String {
        let value = fraction(part, of: whole) * 100
        if value > 0, value < 1 { return "<1%" }
        if value > 99, value < 100 { return "99%" }
        return "\(Int(value.rounded()))%"
    }

    public static func percent(_ part: Int, of whole: Int) -> String {
        percent(Double(part), of: Double(whole))
    }

    /// The months that end with the one containing `now`, oldest first, in UTC.
    static func months(endingAt now: Date) -> [String] {
        let calendar = utcCalendar
        return (0..<monthCount).reversed().compactMap { back in
            // Counting from the first day keeps the 31st from skipping a short month.
            guard let first = calendar.date(from: calendar.dateComponents([.year, .month], from: now)),
                  let date = calendar.date(byAdding: .month, value: -back, to: first) else { return nil }
            return month(of: date.timeIntervalSince1970)
        }
    }

    static func month(of time: TimeInterval) -> String {
        let parts = utcCalendar.dateComponents([.year, .month], from: Date(timeIntervalSince1970: time))
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()
}

/// Adds up one breakdown.
struct ShareTally {
    private var totals: [String: (videos: Int, bytes: Int64)] = [:]

    var count: Int { totals.count }

    mutating func add(_ name: String, bytes: Int64) {
        totals[name, default: (0, 0)].videos += 1
        totals[name, default: (0, 0)].bytes += bytes
    }

    func shares(by order: (LibraryStats.Share, LibraryStats.Share) -> Bool) -> [LibraryStats.Share] {
        totals.map { LibraryStats.Share(name: $0.key, videos: $0.value.videos, bytes: $0.value.bytes) }
            .sorted(by: order)
    }

    var byVideos: [LibraryStats.Share] {
        shares { $0.videos == $1.videos ? $0.name < $1.name : $0.videos > $1.videos }
    }

    var bySize: [LibraryStats.Share] {
        shares { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }
}
