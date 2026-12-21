import Foundation

/// Finder-style comparison for table sorting. Equality follows the same compare
/// so sort doesn't see two keys as unordered and unequal.
public struct FinderString: Comparable, Sendable {
    public var value: String

    public init(_ value: String) {
        self.value = value
    }

    public static func < (lhs: FinderString, rhs: FinderString) -> Bool {
        lhs.value.localizedStandardCompare(rhs.value) == .orderedAscending
    }

    public static func == (lhs: FinderString, rhs: FinderString) -> Bool {
        lhs.value.localizedStandardCompare(rhs.value) == .orderedSame
    }
}

public struct VideoListRow: Identifiable, Sendable {
    public let id: Int64
    public let path: String
    public let filename: String
    public let title: String
    public let channel: String
    public let dateLabel: String
    public let dateIsUploadDate: Bool
    public let dateSort: Double
    public let durationLabel: String
    public let durationSort: Double
    public let sizeLabel: String
    public let sizeSort: Int64
    public let videoID: String?
    public let webpageURL: String?
    public let titleSort: FinderString
    public let channelSort: FinderString

    public static func make(
        id: Int64,
        path: String,
        filename: String,
        title: String,
        uploader: String,
        channel: String,
        uploadDate: String?,
        fileMTime: TimeInterval,
        duration: Double?,
        fileSize: Int64,
        videoID: String?,
        webpageURL: String?
    ) -> VideoListRow {
        let displayChannel = Metadata.preferredChannel(channel: channel, uploader: uploader)
        let date = Format.sortDate(uploadDate: uploadDate, fileMTime: fileMTime)
        return VideoListRow(
            id: id,
            path: path,
            filename: filename,
            title: title,
            channel: displayChannel,
            dateLabel: date.label,
            dateIsUploadDate: date.isUploadDate,
            dateSort: date.time,
            durationLabel: Format.duration(duration),
            durationSort: duration ?? -1,
            sizeLabel: Format.bytes(fileSize),
            sizeSort: fileSize,
            videoID: videoID,
            webpageURL: webpageURL,
            titleSort: FinderString(title),
            channelSort: FinderString(displayChannel)
        )
    }
}

public struct VideoDetail: Identifiable, Sendable {
    public let id: Int64
    public let path: String
    public let filename: String
    public let relativeDirectory: String
    public let title: String
    public let ext: String
    public let fileSize: Int64
    public let fileModified: Date
    public let duration: Double?
    public let uploader: String
    public let channel: String
    public let uploadDate: String?
    public let videoDescription: String
    public let videoID: String?
    public let webpageURL: String?
    public let extractor: String?
    public let tags: [String]
    public let playlist: String
    public let viewCount: Int64?
    public let thumbnailPath: String?
    public let hasInfoJSON: Bool
}

struct FileFingerprint: Equatable, Sendable {
    var fileSize: Int64
    var fileMTime: TimeInterval
    var infoMTime: TimeInterval
    var infoSize: Int64
}

struct IndexedFile: Sendable {
    var path: String
    var filename: String
    var relativeDirectory: String
    var title: String
    var ext: String
    var fileSize: Int64
    var fileMTime: TimeInterval
    var infoMTime: TimeInterval
    var infoSize: Int64
    var duration: Double?
    var uploader: String
    var channel: String
    var uploadDate: String?
    var videoDescription: String
    var videoID: String?
    var webpageURL: String?
    var extractor: String?
    var tags: [String]
    var playlist: String
    var viewCount: Int64?
    var thumbnailPath: String?
    var hasInfoJSON: Bool
}

public struct ScanProgress: Sendable, Equatable {
    public var seenEntries: Int
    public var videosFound: Int
    public var updated: Int
    public var unchanged: Int
    public var currentFile: String
    /// True when this update committed new rows the list should reload.
    public var wroteRows: Bool

    public static let empty = ScanProgress(
        seenEntries: 0,
        videosFound: 0,
        updated: 0,
        unchanged: 0,
        currentFile: "",
        wroteRows: false
    )
}

public struct ScanSummary: Sendable, Equatable {
    public var videosFound: Int
    public var updated: Int
    public var unchanged: Int
    public var removed: Int
    public var ioErrors: Int
    public var pruned: Bool
    public var cancelled: Bool
}

public struct ScanInfo: Sendable, Equatable {
    public var rootPath: String?
    public var finishedAt: Date?
}

public final class ScanSession: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
