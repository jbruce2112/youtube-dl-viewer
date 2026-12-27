import Foundation

/// Asks the index server for one library. This process does not open the database.
public actor RemoteIndex {
    public let baseURL: URL
    public let database: String
    private let token: String

    public init(baseURL: URL, token: String, database: String) {
        self.baseURL = baseURL
        self.database = database
        self.token = token
    }

    public func close() {}

    /// The server owns the database file. Clients have nothing to flush.
    public func flush() {}

    public func info() async throws -> IndexLibraryInfo {
        try await get(library("info"))
    }

    public func list(
        matching rawQuery: String,
        scope: SearchScope,
        watch: WatchFilter = .all,
        collection: String? = nil,
        favoritesOnly: Bool = false,
        recentOnly: Bool = false
    ) async throws -> [VideoListRow] {
        var query = [
            URLQueryItem(name: "q", value: rawQuery),
            URLQueryItem(name: "scope", value: scope.rawValue),
            URLQueryItem(name: "watch", value: watch.rawValue),
        ]
        if favoritesOnly { query.append(URLQueryItem(name: "favorites", value: "1")) }
        if recentOnly { query.append(URLQueryItem(name: "recent", value: "1")) }
        if let collection, !collection.isEmpty {
            query.append(URLQueryItem(name: "collection", value: collection))
        }
        let page: IndexListPage = try await get(library("videos"), query: query)
        return page.rows.map { $0.row() }
    }

    public func detail(id: Int64) async throws -> VideoDetail? {
        do {
            return try await get(library("videos/\(id)"))
        } catch let error as StoreError where error.message == missingVideo {
            return nil
        }
    }

    public func setWatch(videoID: Int64, progress: WatchProgress) async throws {
        let body = IndexWatchBody(
            status: progress.status.rawValue,
            position: progress.position,
            updatedAt: progress.updatedAt
        )
        let _: IndexAck = try await send("PUT", library("videos/\(videoID)/watch"), body: try IndexJSON.data(body))
    }

    public func setWatch(path: String, progress: WatchProgress) async throws -> Bool {
        let body = IndexPathWatchBody(
            path: path,
            status: progress.status.rawValue,
            position: progress.position,
            updatedAt: progress.updatedAt
        )
        let updated: IndexUpdated = try await send("PUT", library("watch"), body: try IndexJSON.data(body))
        return updated.updated
    }

    public func setFavorite(videoID: Int64, isFavorite: Bool) async throws {
        let _: IndexAck = try await send(
            "PUT",
            library("videos/\(videoID)/favorite"),
            body: try IndexJSON.data(IndexFavoriteBody(isFavorite: isFavorite))
        )
    }

    public func videoID(forPath path: String) async throws -> Int64? {
        let found: IndexVideoID = try await get(
            library("video-id"),
            query: [URLQueryItem(name: "path", value: path)]
        )
        return found.id
    }

    public func count() async throws -> Int {
        let body: IndexCount = try await get(library("count"))
        return body.count
    }

    public func favoriteCount() async throws -> Int {
        let body: IndexCount = try await get(library("favorite-count"))
        return body.count
    }

    public func recordView(videoID: Int64, at: Date = Date()) async throws {
        let _: IndexAck = try await send(
            "POST",
            library("videos/\(videoID)/view"),
            body: try IndexJSON.data(IndexViewBody(viewedAt: at))
        )
    }

    public func recentCount() async throws -> Int {
        let body: IndexCount = try await get(library("recent-count"))
        return body.count
    }

    public func stats() async throws -> LibraryStats {
        do {
            return try await get(library("stats"))
        } catch let error as StoreError where error.message == "That index request is not available." {
            throw StoreError(message: "This index server is older than the app. Update it to see the library status.")
        }
    }

    public func duplicates() async throws -> DuplicateReport {
        do {
            return try await get(library("duplicates"))
        } catch let error as StoreError where error.message == "That index request is not available." {
            throw StoreError(message: "This index server is older than the app. Update it to review duplicates.")
        }
    }

    /// Marks copies the user plans to delete, or clears the marks. No file is touched.
    public func markDuplicates(_ ids: [Int64], marked: Bool) async throws -> DuplicateReport {
        try await send(
            "PUT",
            library("duplicates/marks"),
            body: try IndexJSON.data(DuplicateMarks(ids: ids, marked: marked))
        )
    }

    /// The files of every marked copy.
    public func duplicateFiles() async throws -> DuplicateFileList {
        try await get(library("duplicates/files"))
    }

    /// Tells the server where the archive is on the machine that holds it, for the paths in the list.
    public func setArchiveFolder(_ folder: String) async throws -> DuplicateFileList {
        try await send(
            "PUT",
            library("duplicates/folder"),
            body: try IndexJSON.data(DuplicateFolder(folder: folder))
        )
    }

    /// Videos whose place on YouTube has not been checked lately.
    public func availabilityQueue() async throws -> [TagFetchTarget] {
        try await get(library("availability/queue"))
    }

    /// Records whether YouTube still has this video.
    public func saveAvailability(youtubeID: String, gone: Bool) async throws {
        let _: IndexAck = try await send(
            "PUT",
            library("availability"),
            body: try IndexJSON.data(IndexAvailability(youtubeID: youtubeID, gone: gone))
        )
    }

    public func indexRevision() async throws -> IndexRevision {
        let info: IndexLibraryInfo = try await info()
        return info.revision
    }

    public func scanInfo() async throws -> ScanInfo {
        try await info().scan
    }

    public func refreshLocalTags() async throws {
        let _: IndexAck = try await send("POST", library("tags/refresh"))
    }

    public func subjectCollections() async throws -> [VideoCollection] {
        try await get(library("collections"))
    }

    public func comments(for youtubeID: String) async throws -> [SavedComment]? {
        let page: IndexCommentPage = try await get(
            library("comments"),
            query: [URLQueryItem(name: "youtubeId", value: youtubeID)]
        )
        return page.fetched ? page.comments : nil
    }

    public func saveComments(
        youtubeID: String,
        title: String,
        channel: String,
        webpageURL: String,
        comments: [SavedComment]
    ) async throws {
        let body = IndexCommentSave(
            youtubeID: youtubeID,
            title: title,
            channel: channel,
            webpageURL: webpageURL,
            comments: comments
        )
        let _: IndexAck = try await send("PUT", library("comments"), body: try IndexJSON.data(body))
    }

    public func commentFetchQueue() async throws -> [CommentFetchTarget] {
        try await get(library("comments/queue"))
    }

    public func commentTargets(youtubeIDs: [String]) async throws -> [CommentFetchTarget] {
        try await send(
            "POST",
            library("comments/targets"),
            body: try IndexJSON.data(IndexYouTubeIDs(youtubeIDs: youtubeIDs))
        )
    }

    public func archivedComments() async throws -> [CommentArchiveEntry] {
        try await get(library("comments/archived"))
    }

    public func discardEmptyCommentFetches() async throws -> Int {
        let body: IndexRemoved = try await send("POST", library("comments/discard-empty"))
        return body.removed
    }

    public func tagFetchQueue() async throws -> [TagFetchTarget] {
        try await get(library("tags/queue"))
    }

    public func tagFetchTargets(matchingKeys keys: Set<String>) async throws -> [TagFetchTarget] {
        try await send(
            "POST",
            library("tags/targets"),
            body: try IndexJSON.data(IndexTagKeys(keys: Array(keys)))
        )
    }

    public func tagFetchExists(videoID: Int64) async throws -> Bool {
        let body: IndexExists = try await get(
            library("tags/exists"),
            query: [URLQueryItem(name: "videoId", value: String(videoID))]
        )
        return body.exists
    }

    public func saveFetchedTags(videoID: Int64, tags: [String]) async throws {
        let _: IndexAck = try await send(
            "PUT",
            library("tags"),
            body: try IndexJSON.data(IndexTagSave(videoID: videoID, tags: tags))
        )
    }

    public func thumbnailFetchQueue() async throws -> ThumbnailFetchQueue {
        try await get(library("thumbnails/queue"))
    }

    public func thumbnailFetchTargets(matchingKeys keys: Set<String>) async throws -> [TagFetchTarget] {
        try await send(
            "POST",
            library("thumbnails/targets"),
            body: try IndexJSON.data(IndexTagKeys(keys: Array(keys)))
        )
    }

    /// Stores image bytes for this video. The server picks the file path. Returns that path.
    public func saveThumbnail(videoID: Int64, image: Data) async throws -> String {
        let payload = try await IndexHTTP.send(
            baseURL: baseURL,
            token: token,
            method: "PUT",
            path: library("videos/\(videoID)/thumbnail"),
            body: image,
            contentType: "application/octet-stream"
        )
        let saved = try decode(IndexThumbnailSave.self, from: payload)
        guard !saved.thumbnailPath.isEmpty else {
            throw StoreError(message: "The index server did not store that thumbnail.")
        }
        return saved.thumbnailPath
    }

    /// True the first time this video is recorded as having no thumbnail.
    public func recordThumbnailMiss(videoID: Int64) async throws -> Bool {
        let body: IndexUpdated = try await send("POST", library("videos/\(videoID)/thumbnail/miss"))
        return body.updated
    }

    /// Progress of the frames the server takes itself, and the ones saved after `after`.
    public func frameSnapshotStatus(after: Double) async throws -> FrameSnapshotStatus {
        try await get(library("thumbnails/frames"), query: [URLQueryItem(name: "after", value: String(after))])
    }

    public func startGrouping() async throws -> IndexGroupStatus {
        try await send("POST", library("group"))
    }

    public func stopGrouping() async throws -> IndexGroupStatus {
        try await send("POST", library("group/stop"))
    }

    public func groupingStatus() async throws -> IndexGroupStatus {
        try await get(library("group"))
    }

    /// A playback address for this video. The media URL is `/v1/media/` plus the ticket.
    public func playbackTicket(videoID: Int64) async throws -> String {
        let ticket: IndexMediaTicket = try await send("POST", library("videos/\(videoID)/ticket"))
        return ticket.ticket
    }

    public func thumbnailData(videoID: Int64) async throws -> Data {
        try await IndexHTTP.send(
            baseURL: baseURL,
            token: token,
            method: "GET",
            path: library("videos/\(videoID)/thumbnail")
        )
    }

    /// Whether every rescan of this library looks in subfolders, including the ones the server starts itself.
    public func setIncludeSubfolders(_ included: Bool) async throws {
        let _: IndexAck = try await send(
            "PUT",
            library("rescan/settings"),
            body: try IndexJSON.data(IndexScanSettings(includeSubfolders: included))
        )
    }

    /// `confirmedRemovals` is the number of missing videos the user agreed to remove, from `ScanSummary.withheld`.
    /// `includeSubfolders` is only for a server that does not keep that setting itself.
    public func startRescan(includeSubfolders: Bool? = nil, confirmedRemovals: Int? = nil) async throws -> IndexScanStatus {
        try await send(
            "POST",
            library("rescan"),
            body: try IndexJSON.data(IndexRescanBody(
                includeSubfolders: includeSubfolders,
                confirmedRemovals: confirmedRemovals
            ))
        )
    }

    public func stopRescan() async throws -> IndexScanStatus {
        try await send("POST", library("rescan/stop"))
    }

    public func rescanStatus() async throws -> IndexScanStatus {
        try await get(library("rescan"))
    }

    private func library(_ suffix: String) -> String {
        "/v1/libraries/\(database)/\(suffix)"
    }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let payload = try await IndexHTTP.send(
            baseURL: baseURL,
            token: token,
            method: "GET",
            path: path,
            query: query
        )
        return try decode(T.self, from: payload)
    }

    private func send<T: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> T {
        let payload = try await IndexHTTP.send(
            baseURL: baseURL,
            token: token,
            method: method,
            path: path,
            body: body
        )
        return try decode(T.self, from: payload)
    }

    private func decode<T: Decodable>(_ type: T.Type, from payload: Data) throws -> T {
        do {
            return try IndexJSON.value(T.self, from: payload)
        } catch {
            throw StoreError(message: "The index server sent a response that could not be read.")
        }
    }

    private var missingVideo: String { "That video is not in the index." }
}

public enum IndexDirectory {
    public static func catalog(baseURL: URL, token: String) async throws -> AppDataCatalog {
        try await IndexHTTP.value(
            AppDataCatalog.self,
            baseURL: baseURL,
            token: token,
            method: "GET",
            path: "/v1/catalog"
        )
    }

    public static func createLibrary(
        baseURL: URL,
        token: String,
        archivePath: String,
        playbackURL: String? = nil
    ) async throws -> IndexLibraryInfo {
        try await IndexHTTP.value(
            IndexLibraryInfo.self,
            baseURL: baseURL,
            token: token,
            method: "POST",
            path: "/v1/libraries",
            body: try IndexJSON.data(IndexLibraryCreate(archivePath: archivePath, playbackURL: playbackURL))
        )
    }
}
