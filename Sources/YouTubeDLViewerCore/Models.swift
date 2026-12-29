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

public struct VideoListRow: Identifiable, Equatable, Sendable {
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
    public var watchStatus: WatchStatus
    public var watchPosition: TimeInterval
    public var isFavorite: Bool
    public let thumbnailPath: String?
    /// Unix time the video was last played. Zero when this row is not a recent view.
    public var viewedSort: Double
    public let titleSort: FinderString
    public let channelSort: FinderString

    public var progressLabel: String {
        switch watchStatus {
        case .unwatched: "—"
        case .inProgress: Format.duration(watchPosition)
        case .watched: "Watched"
        }
    }

    /// Unwatched, then in-progress by fraction, then watched.
    public var progressSort: Double {
        switch watchStatus {
        case .unwatched:
            0
        case .inProgress:
            durationSort > 0 ? 1 + min(watchPosition / durationSort, 0.999) : 1
        case .watched:
            3
        }
    }

    public var resumePosition: TimeInterval {
        WatchProgress(status: watchStatus, position: watchPosition, updatedAt: nil).resumePosition
    }

    /// Fraction of the file that has been played, when the duration is known.
    public var progressFraction: Double? {
        switch watchStatus {
        case .unwatched:
            return nil
        case .watched:
            return 1
        case .inProgress:
            guard durationSort > 0 else { return nil }
            return min(max(watchPosition / durationSort, 0), 1)
        }
    }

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
        webpageURL: String?,
        watchStatus: WatchStatus,
        watchPosition: TimeInterval,
        isFavorite: Bool,
        thumbnailPath: String?,
        viewedAt: TimeInterval? = nil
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
            watchStatus: watchStatus,
            watchPosition: watchPosition,
            isFavorite: isFavorite,
            thumbnailPath: thumbnailPath,
            viewedSort: viewedAt ?? 0,
            titleSort: FinderString(title),
            channelSort: FinderString(displayChannel)
        )
    }

    public func replacingThumbnailPath(_ thumbnailPath: String?) -> VideoListRow {
        VideoListRow(
            id: id,
            path: path,
            filename: filename,
            title: title,
            channel: channel,
            dateLabel: dateLabel,
            dateIsUploadDate: dateIsUploadDate,
            dateSort: dateSort,
            durationLabel: durationLabel,
            durationSort: durationSort,
            sizeLabel: sizeLabel,
            sizeSort: sizeSort,
            videoID: videoID,
            webpageURL: webpageURL,
            watchStatus: watchStatus,
            watchPosition: watchPosition,
            isFavorite: isFavorite,
            thumbnailPath: thumbnailPath,
            viewedSort: viewedSort,
            titleSort: titleSort,
            channelSort: channelSort
        )
    }
}

/// A subject stored for one video. `tag` is the collection key.
public struct DetailSubject: Hashable, Sendable, Codable {
    public var tag: String
    public var name: String

    public init(tag: String, name: String) {
        self.tag = tag
        self.name = name
    }
}

public struct VideoDetail: Identifiable, Sendable, Codable {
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
    /// Model subjects for this video. A capsule opens the collection when that subject is listed.
    public let subjects: [DetailSubject]
    public let playlist: String
    public let viewCount: Int64?
    public let thumbnailPath: String?
    public let hasInfoJSON: Bool
    public var watchStatus: WatchStatus
    public var watchPosition: TimeInterval
    public var isFavorite: Bool
    /// False when the server could not read the file. Nil when it has not read this version of it yet,
    /// or the server is too old to say.
    public var readable: Bool? = nil
    public var videoCodec: String? = nil
    public var audioCodec: String? = nil
    public var width: Int? = nil
    public var height: Int? = nil

    /// When yt-dlp says it fetched this video.
    public var downloadedAt: Date? = nil
    /// Set only when `downloadedAt` is not known. The .info.json or .description beside the video was written
    /// with the download, and copying it can only make its date later. The video's own date is no help:
    /// it is often the day YouTube made the file.
    public var downloadedBy: Date? = nil

    /// Nil when nothing says when the video was downloaded.
    public var downloadedLabel: String? {
        if let downloadedAt { return Format.isoDay(from: downloadedAt) }
        return downloadedBy.map { "\(Format.isoDay(from: $0)) or earlier" }
    }

    /// Nil until the server has read the file, and for a file with no picture.
    public var resolutionLabel: String? {
        guard readable == true, videoCodec != nil else { return nil }
        return MediaProbe.pictureLabel(width: width, height: height)
    }

    /// The picture's codec, or the sound's when there is no picture. Nil until the server has read the file.
    public var codecLabel: String? {
        guard let readable else { return nil }
        guard readable else { return "Couldn't be read" }
        if videoCodec == nil, audioCodec != nil {
            return "\(MediaProbe.audioLabel(audioCodec)) (sound only)"
        }
        return MediaProbe.videoLabel(videoCodec)
    }

    public var resumePosition: TimeInterval {
        WatchProgress(status: watchStatus, position: watchPosition, updatedAt: nil).resumePosition
    }

    public var progressFraction: Double? {
        switch watchStatus {
        case .unwatched:
            return nil
        case .watched:
            return 1
        case .inProgress:
            guard let duration, duration > 0 else { return nil }
            return min(max(watchPosition / duration, 0), 1)
        }
    }
}

struct FileFingerprint: Equatable, Sendable {
    var fileSize: Int64
    var fileMTime: TimeInterval
    var infoMTime: TimeInterval
    var infoSize: Int64
    var metadataVersion: Int
    var thumbnailPath: String?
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
    var metadataVersion: Int
    /// When yt-dlp says it fetched this video. Nil when the .info.json does not say.
    var downloadedAt: TimeInterval? = nil
}

public struct ScanProgress: Sendable, Equatable, Codable {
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

public struct ScanSummary: Sendable, Equatable, Codable {
    public var videosFound: Int
    public var updated: Int
    public var unchanged: Int
    public var removed: Int
    public var ioErrors: Int
    public var pruned: Bool
    public var cancelled: Bool
    /// Videos that are gone from the folder and were kept, because removing that many needs a person to agree.
    public var withheld: Int?

    /// An empty folder is what an unmounted drive looks like, so the whole library is never offered for removal.
    public var canConfirmRemoval: Bool { (withheld ?? 0) > 0 && videosFound > 0 }

    /// Why nothing was removed. Nil when the scan ended normally.
    public var withheldMessage: String? {
        guard let withheld, withheld > 0 else { return nil }
        guard canConfirmRemoval else {
            return "The archive folder on the server has no videos in it, so the library was left as it was. "
                + "Check that the drive is mounted, then rescan."
        }
        return "\(Format.decimal(Int64(withheld))) videos are missing from the archive folder, so none were removed. "
            + "If a drive isn't mounted, mount it and rescan. If you deleted them, rescan in the Mac app and confirm."
    }
}

public struct ScanInfo: Sendable, Equatable, Codable {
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
