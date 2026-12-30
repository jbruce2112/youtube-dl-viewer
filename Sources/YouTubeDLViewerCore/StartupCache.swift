import Foundation
#if os(Linux)
import Crypto
#else
import CryptoKit
#endif

/// A cheap summary of the shared index. Startup compares it to the open database
/// and skips reading every video when nothing has changed.
public struct IndexRevision: Codable, Equatable, Sendable {
    public var videoCount: Int
    public var favoriteCount: Int
    public var recentCount: Int
    public var newestIndexedAt: Double
    public var newestWatchUpdate: Double
    public var newestFavoriteUpdate: Double
    public var newestRecentView: Double
    public var newestAssignment: Double
    public var newestTagFetch: Double
    public var newestCommentFetch: Double
    public var commentCount: Int
    public var newestThumbnailFetch: Double

    public init(
        videoCount: Int,
        favoriteCount: Int,
        recentCount: Int,
        newestIndexedAt: Double,
        newestWatchUpdate: Double,
        newestFavoriteUpdate: Double,
        newestRecentView: Double,
        newestAssignment: Double,
        newestTagFetch: Double,
        newestCommentFetch: Double = 0,
        commentCount: Int = 0,
        newestThumbnailFetch: Double = 0
    ) {
        self.videoCount = videoCount
        self.favoriteCount = favoriteCount
        self.recentCount = recentCount
        self.newestIndexedAt = newestIndexedAt
        self.newestWatchUpdate = newestWatchUpdate
        self.newestFavoriteUpdate = newestFavoriteUpdate
        self.newestRecentView = newestRecentView
        self.newestAssignment = newestAssignment
        self.newestTagFetch = newestTagFetch
        self.newestCommentFetch = newestCommentFetch
        self.commentCount = commentCount
        self.newestThumbnailFetch = newestThumbnailFetch
    }

    /// Stable across launches. Clients store it where they used to store the database file size.
    public var stamp: Int64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ value: UInt64) {
            hash ^= value
            hash &*= 0x100000001b3
        }
        mix(UInt64(bitPattern: Int64(videoCount)))
        mix(UInt64(bitPattern: Int64(favoriteCount)))
        mix(UInt64(bitPattern: Int64(recentCount)))
        mix(newestIndexedAt.bitPattern)
        mix(newestWatchUpdate.bitPattern)
        mix(newestFavoriteUpdate.bitPattern)
        mix(newestRecentView.bitPattern)
        mix(newestAssignment.bitPattern)
        mix(newestTagFetch.bitPattern)
        mix(newestCommentFetch.bitPattern)
        mix(UInt64(bitPattern: Int64(commentCount)))
        mix(newestThumbnailFetch.bitPattern)
        return Int64(bitPattern: hash)
    }
}

extension IndexRevision {
    private enum CodingKeys: String, CodingKey {
        case videoCount
        case favoriteCount
        case recentCount
        case newestIndexedAt
        case newestWatchUpdate
        case newestFavoriteUpdate
        case newestRecentView
        case newestAssignment
        case newestTagFetch
        case newestCommentFetch
        case commentCount
        case newestThumbnailFetch
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        videoCount = try container.decode(Int.self, forKey: .videoCount)
        favoriteCount = try container.decode(Int.self, forKey: .favoriteCount)
        recentCount = try container.decode(Int.self, forKey: .recentCount)
        newestIndexedAt = try container.decode(Double.self, forKey: .newestIndexedAt)
        newestWatchUpdate = try container.decode(Double.self, forKey: .newestWatchUpdate)
        newestFavoriteUpdate = try container.decode(Double.self, forKey: .newestFavoriteUpdate)
        newestRecentView = try container.decode(Double.self, forKey: .newestRecentView)
        newestAssignment = try container.decode(Double.self, forKey: .newestAssignment)
        newestTagFetch = try container.decode(Double.self, forKey: .newestTagFetch)
        newestCommentFetch = try container.decodeIfPresent(Double.self, forKey: .newestCommentFetch) ?? 0
        commentCount = try container.decodeIfPresent(Int.self, forKey: .commentCount) ?? 0
        newestThumbnailFetch = try container.decodeIfPresent(Double.self, forKey: .newestThumbnailFetch) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(videoCount, forKey: .videoCount)
        try container.encode(favoriteCount, forKey: .favoriteCount)
        try container.encode(recentCount, forKey: .recentCount)
        try container.encode(newestIndexedAt, forKey: .newestIndexedAt)
        try container.encode(newestWatchUpdate, forKey: .newestWatchUpdate)
        try container.encode(newestFavoriteUpdate, forKey: .newestFavoriteUpdate)
        try container.encode(newestRecentView, forKey: .newestRecentView)
        try container.encode(newestAssignment, forKey: .newestAssignment)
        try container.encode(newestTagFetch, forKey: .newestTagFetch)
        try container.encode(newestCommentFetch, forKey: .newestCommentFetch)
        try container.encode(commentCount, forKey: .commentCount)
        try container.encode(newestThumbnailFetch, forKey: .newestThumbnailFetch)
    }
}

extension IndexRevision {
    /// A library with nothing in it.
    public static let empty = IndexRevision(
        videoCount: 0, favoriteCount: 0, recentCount: 0, newestIndexedAt: 0, newestWatchUpdate: 0,
        newestFavoriteUpdate: 0, newestRecentView: 0, newestAssignment: 0, newestTagFetch: 0
    )

    /// Whether videos were added, read again, or removed since `earlier`.
    public func hasOtherVideos(than earlier: IndexRevision) -> Bool {
        videoCount != earlier.videoCount || Self.differ(newestIndexedAt, earlier.newestIndexedAt)
    }

    /// Whether a list read at `earlier` is out of date. Tags, comments, and thumbnails arrive one at a time and
    /// have their own updates, so they do not count.
    public func hasOtherList(than earlier: IndexRevision) -> Bool {
        hasOtherVideos(than: earlier)
            || favoriteCount != earlier.favoriteCount
            || recentCount != earlier.recentCount
            || Self.differ(newestWatchUpdate, earlier.newestWatchUpdate)
            || Self.differ(newestFavoriteUpdate, earlier.newestFavoriteUpdate)
            || Self.differ(newestRecentView, earlier.newestRecentView)
    }

    /// This device stored progress at `date`. A change from another device that came first is still to be noticed, so
    /// this revision then stays as it was.
    public mutating func note(_ stored: StoredWatch?, at date: Date?) {
        if let stored {
            if !Self.differ(newestWatchUpdate, stored.before) { newestWatchUpdate = stored.after }
        } else if let date {
            // An older server says nothing about other changes.
            newestWatchUpdate = max(newestWatchUpdate, date.timeIntervalSince1970)
        }
    }

    /// A date loses its last digits between an app and the server.
    fileprivate static func differ(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) >= 0.001
    }
}

/// The last list read from one index. It lives on this Mac and is never copied back to the share.
public struct StartupSnapshot: Equatable, Sendable {
    public var revision: IndexRevision
    public var databaseSize: Int64
    public var rows: [VideoListRow]
    public var collections: [VideoCollection]
    public var scan: ScanInfo

    public init(
        revision: IndexRevision,
        databaseSize: Int64,
        rows: [VideoListRow],
        collections: [VideoCollection],
        scan: ScanInfo
    ) {
        self.revision = revision
        self.databaseSize = databaseSize
        self.rows = rows
        self.collections = collections
        self.scan = scan
    }

    /// This device stored progress for one row. Changes that row in place, because the list can be long and this happens
    /// every few seconds while a video plays.
    public mutating func note(_ progress: WatchProgress, row index: Int, stored: StoredWatch?) {
        rows[index].watchStatus = progress.status
        rows[index].watchPosition = progress.position
        revision.note(stored, at: progress.updatedAt)
        databaseSize = revision.stamp
    }

    public func matches(revision: IndexRevision, databaseSize: Int64) -> Bool {
        self.revision == revision && self.databaseSize == databaseSize
    }

    /// The rows for the opening view. Nil when a search or a collection is active, because those need the index.
    public func displayedRows(
        watch: WatchFilter,
        favoritesOnly: Bool,
        recentOnly: Bool,
        searching: Bool,
        collection: String?
    ) -> [VideoListRow]? {
        if searching || collection != nil { return nil }
        return rows.filter { row in
            if favoritesOnly, !row.isFavorite { return false }
            if recentOnly, row.viewedSort <= 0 { return false }
            switch watch {
            case .all:
                return true
            case .unfinished:
                return row.watchStatus != .watched
            case .inProgress:
                return row.watchStatus == .inProgress
            case .watched:
                return row.watchStatus == .watched
            }
        }
    }
}

/// Something this app just stored on the server.
public enum LibraryChange: Equatable, Sendable {
    case watch(WatchProgress)
    case favorite(Bool)
    case viewed(Date)
}

extension StartupSnapshot {
    /// The same list, stamped as `revision` where the difference can't be seen in it: comments, which the list does
    /// not show, and the last digits of a watch date this app sent.
    public func caughtUp(with revision: IndexRevision) -> StartupSnapshot {
        var result = self
        if !IndexRevision.differ(revision.newestWatchUpdate, self.revision.newestWatchUpdate) {
            result.revision.newestWatchUpdate = revision.newestWatchUpdate
        }
        result.revision.newestCommentFetch = revision.newestCommentFetch
        result.revision.commentCount = revision.commentCount
        result.databaseSize = result.revision.stamp
        return result
    }

    /// The list after this app changed `ids`, without reading it again. `before` and `after` are the server's
    /// revisions on either side of the change. Nil when they show that anything else changed too.
    public func applying(
        _ change: LibraryChange,
        to ids: Set<Int64>,
        before: IndexRevision,
        after: IndexRevision
    ) -> StartupSnapshot? {
        guard matches(revision: before, databaseSize: before.stamp) else { return nil }
        let targets = rows.indices.filter { ids.contains(rows[$0].id) }
        guard targets.count == ids.count else { return nil }
        var result = self
        var expected = before
        func isNewest(_ stored: Double, _ earlier: Double, _ date: Date?) -> Bool {
            abs(stored - max(earlier, date?.timeIntervalSince1970 ?? 0)) < 0.001
        }
        switch change {
        case .watch(let progress):
            guard isNewest(after.newestWatchUpdate, before.newestWatchUpdate, progress.updatedAt) else { return nil }
            expected.newestWatchUpdate = after.newestWatchUpdate
            for index in targets {
                result.rows[index].watchStatus = progress.status
                result.rows[index].watchPosition = progress.position
            }
        case .favorite(let isFavorite):
            let changed = targets.count { rows[$0].isFavorite != isFavorite }
            expected.favoriteCount += isFavorite ? changed : -changed
            expected.newestFavoriteUpdate = after.newestFavoriteUpdate
            for index in targets { result.rows[index].isFavorite = isFavorite }
        case .viewed(let date):
            guard isNewest(after.newestRecentView, before.newestRecentView, date) else { return nil }
            expected.newestRecentView = after.newestRecentView
            for index in targets { result.rows[index].viewedSort = date.timeIntervalSince1970 }
            // The server keeps the newest views and drops the rest.
            let viewed = result.rows.indices.filter { result.rows[$0].viewedSort > 0 }
                .sorted { result.rows[$0].viewedSort > result.rows[$1].viewedSort }
            guard viewed.count >= after.recentCount else { return nil }
            for index in viewed.dropFirst(after.recentCount) { result.rows[index].viewedSort = 0 }
            expected.recentCount = after.recentCount
        }
        guard expected == after else { return nil }
        result.revision = after
        result.databaseSize = after.stamp
        return result
    }
}

/// Local copy of the last library list, used so a remote index does not have to be read in full on every launch.
public enum StartupCache {
    private static let writer = Writer()

    public static func cacheRoot() -> URL {
        let base = (try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("YouTubeDLViewer/startup", isDirectory: true)
    }

    public static func byteSize(_ path: String) -> Int64? {
        guard let number = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber else {
            return nil
        }
        return number.int64Value
    }

    public static func load(databasePath: String, root: URL = cacheRoot()) -> StartupSnapshot? {
        let file = folder(forDatabase: databasePath, root: root).appendingPathComponent("snapshot.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard let stored = try? JSONDecoder().decode(StoredSnapshot.self, from: data) else { return nil }
        return stored.snapshot()
    }

    public static func write(_ snapshot: StartupSnapshot, databasePath: String, root: URL = cacheRoot()) throws {
        let directory = folder(forDatabase: databasePath, root: root)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(StoredSnapshot(snapshot))
        let file = directory.appendingPathComponent("snapshot.json")
        let temporary = directory.appendingPathComponent("snapshot.json.tmp")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: file.path) {
            try FileReplacement.replace(file, with: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: file)
        }
    }

    /// Saves in order, so an older list cannot replace a newer one.
    public static func save(_ snapshot: StartupSnapshot, databasePath: String, root: URL = cacheRoot()) async {
        await writer.save(snapshot, databasePath: databasePath, root: root)
    }

    public static func directoryIsReachable(_ databasePath: String) -> Bool {
        let parent = (databasePath as NSString).deletingLastPathComponent
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: parent, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        return FileManager.default.isReadableFile(atPath: parent)
    }

    private static func folder(forDatabase path: String, root: URL) -> URL {
        let digest = SHA256.hash(data: Data(LibraryPath.normalize(path).utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(name, isDirectory: true)
    }

    private actor Writer {
        func save(_ snapshot: StartupSnapshot, databasePath: String, root: URL) {
            try? StartupCache.write(snapshot, databasePath: databasePath, root: root)
        }
    }
}

private struct StoredSnapshot: Codable {
    var revision: IndexRevision
    var databaseSize: Int64
    var rows: [StoredRow]
    var collections: [VideoCollection]
    var rootPath: String?
    var finishedAt: Date?

    init(_ snapshot: StartupSnapshot) {
        revision = snapshot.revision
        databaseSize = snapshot.databaseSize
        rows = snapshot.rows.map(StoredRow.init)
        collections = snapshot.collections
        rootPath = snapshot.scan.rootPath
        finishedAt = snapshot.scan.finishedAt
    }

    func snapshot() -> StartupSnapshot {
        StartupSnapshot(
            revision: revision,
            databaseSize: databaseSize,
            rows: rows.map { $0.row() },
            collections: collections,
            scan: ScanInfo(rootPath: rootPath, finishedAt: finishedAt)
        )
    }
}

private struct StoredRow: Codable {
    var id: Int64
    var path: String
    var filename: String
    var title: String
    var channel: String
    var dateLabel: String
    var dateIsUploadDate: Bool
    var dateSort: Double
    var durationLabel: String
    var durationSort: Double
    var sizeLabel: String
    var sizeSort: Int64
    var videoID: String?
    var webpageURL: String?
    var watchStatus: String
    var watchPosition: TimeInterval
    var isFavorite: Bool
    var thumbnailPath: String?
    var viewedSort: Double

    init(_ row: VideoListRow) {
        id = row.id
        path = row.path
        filename = row.filename
        title = row.title
        channel = row.channel
        dateLabel = row.dateLabel
        dateIsUploadDate = row.dateIsUploadDate
        dateSort = row.dateSort
        durationLabel = row.durationLabel
        durationSort = row.durationSort
        sizeLabel = row.sizeLabel
        sizeSort = row.sizeSort
        videoID = row.videoID
        webpageURL = row.webpageURL
        watchStatus = row.watchStatus.rawValue
        watchPosition = row.watchPosition
        isFavorite = row.isFavorite
        thumbnailPath = row.thumbnailPath
        viewedSort = row.viewedSort
    }

    func row() -> VideoListRow {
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
            watchStatus: WatchStatus(rawValue: watchStatus) ?? .unwatched,
            watchPosition: watchPosition,
            isFavorite: isFavorite,
            thumbnailPath: thumbnailPath,
            viewedSort: viewedSort,
            titleSort: FinderString(title),
            channelSort: FinderString(channel)
        )
    }
}
