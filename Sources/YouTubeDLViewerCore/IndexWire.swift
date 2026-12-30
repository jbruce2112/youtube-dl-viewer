import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum IndexJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    static func data<T: Encodable>(_ value: T) throws -> Data {
        try encoder().encode(value)
    }

    static func value<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder().decode(T.self, from: data)
    }
}

struct IndexAck: Codable, Sendable {
    var ok: Bool
    /// Only after a change of watch progress. Older servers leave it out.
    var watch: StoredWatch?
}

struct IndexErrorBody: Codable, Sendable {
    var error: String
}

struct IndexCount: Codable, Sendable {
    var count: Int
}

struct IndexUpdated: Codable, Sendable {
    var updated: Bool
    var watch: StoredWatch?
}

struct IndexExists: Codable, Sendable {
    var exists: Bool
}

struct IndexRemoved: Codable, Sendable {
    var removed: Int
}

struct IndexVideoID: Codable, Sendable {
    var id: Int64?
}

struct IndexFavoriteBody: Codable, Sendable {
    var isFavorite: Bool
}

struct IndexViewBody: Codable, Sendable {
    var viewedAt: Date
}

struct IndexWatchBody: Codable, Sendable {
    var status: String
    var position: Double
    var updatedAt: Date?
    /// How many seconds ago the video was there, because the clocks of the device and the server can differ.
    /// Older apps leave it out.
    var age: Double?
}

struct IndexPathWatchBody: Codable, Sendable {
    var path: String
    var status: String
    var position: Double
    var updatedAt: Date?
    /// How many seconds ago the video was there, because the clocks of the device and the server can differ.
    /// Older apps leave it out.
    var age: Double?
}

struct IndexCommentPage: Codable, Sendable {
    var fetched: Bool
    var comments: [SavedComment]
}

struct IndexCommentSave: Codable, Sendable {
    var youtubeID: String
    var title: String
    var channel: String
    var webpageURL: String
    var comments: [SavedComment]
}

struct IndexYouTubeIDs: Codable, Sendable {
    var youtubeIDs: [String]
}

struct IndexTagSave: Codable, Sendable {
    var videoID: Int64
    var tags: [String]
}

struct IndexTagKeys: Codable, Sendable {
    var keys: [String]
}

struct IndexThumbnailSave: Codable, Sendable {
    var thumbnailPath: String
}

struct IndexAvailability: Codable, Sendable {
    var youtubeID: String
    var gone: Bool
}

struct IndexLibraryCreate: Codable, Sendable {
    var archivePath: String
    var playbackURL: String?
}

struct IndexMediaTicket: Codable, Sendable {
    var ticket: String
}

struct IndexRescanBody: Codable, Sendable {
    /// A rescan always looks in subfolders. Older servers still need to be told, and older apps still send this.
    var includeSubfolders: Bool? = true
    /// How many missing videos the user agreed to remove. Older apps leave it out.
    var confirmedRemovals: Int?
}

struct IndexListPage: Codable, Sendable {
    var rows: [IndexListRow]
}

/// One list row on the wire. The apps turn it back into `VideoListRow`.
struct IndexListRow: Codable, Sendable {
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

public struct IndexLibraryInfo: Codable, Sendable, Equatable {
    public var archivePath: String
    public var database: String
    public var playbackURL: String?
    public var revision: IndexRevision
    public var scan: ScanInfo
    public var keyConfigured: Bool

    public init(
        archivePath: String,
        database: String,
        playbackURL: String?,
        revision: IndexRevision,
        scan: ScanInfo,
        keyConfigured: Bool
    ) {
        self.archivePath = archivePath
        self.database = database
        self.playbackURL = playbackURL
        self.revision = revision
        self.scan = scan
        self.keyConfigured = keyConfigured
    }
}

public struct IndexGroupStatus: Codable, Sendable, Equatable {
    public var running: Bool
    public var assigned: Int
    public var total: Int
    public var note: String?
    public var detail: String?
    public var keyConfigured: Bool
    /// When the pause ends, in seconds since 1970. Nil when grouping is not paused, and from an older server.
    public var pausedUntil: Double?

    public init(
        running: Bool,
        assigned: Int,
        total: Int,
        note: String?,
        detail: String?,
        keyConfigured: Bool,
        pausedUntil: Double? = nil
    ) {
        self.running = running
        self.assigned = assigned
        self.total = total
        self.note = note
        self.detail = detail
        self.keyConfigured = keyConfigured
        self.pausedUntil = pausedUntil
    }
}

public struct IndexScanStatus: Codable, Sendable, Equatable {
    public var running: Bool
    public var progress: ScanProgress?
    public var summary: ScanSummary?
    public var error: String?

    public init(running: Bool, progress: ScanProgress?, summary: ScanSummary?, error: String?) {
        self.running = running
        self.progress = progress
        self.summary = summary
        self.error = error
    }
}

enum IndexHTTP {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 180
        configuration.timeoutIntervalForResource = 180
        return URLSession(configuration: configuration)
    }()

    static func send(
        baseURL: URL,
        token: String?,
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil
    ) async throws -> Data {
        let root = baseURL.absoluteString.hasSuffix("/")
            ? String(baseURL.absoluteString.dropLast())
            : baseURL.absoluteString
        guard var components = URLComponents(string: root + path) else {
            throw StoreError(message: "The index server address is not a URL.")
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        guard let url = components.url else {
            throw StoreError(message: "The index server address is not a URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue(contentType ?? "application/json", forHTTPHeaderField: "Content-Type")
        }
        let payload: Data
        let response: URLResponse
        do {
            (payload, response) = try await session.data(for: request)
        } catch {
            throw StoreError.serverUnavailable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let message = (try? IndexJSON.value(IndexErrorBody.self, from: payload))?.error
                ?? "The index server returned \(status)."
            throw StoreError(message: message)
        }
        return payload
    }

    static func value<T: Decodable>(
        _ type: T.Type,
        baseURL: URL,
        token: String?,
        method: String,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil
    ) async throws -> T {
        let payload = try await send(
            baseURL: baseURL,
            token: token,
            method: method,
            path: path,
            query: query,
            body: body
        )
        do {
            return try IndexJSON.value(T.self, from: payload)
        } catch {
            throw StoreError(message: "The index server sent a response that could not be read.")
        }
    }
}
