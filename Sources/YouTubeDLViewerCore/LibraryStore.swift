import Foundation

public actor LibraryStore {
    let connection: SQLiteConnection

    public init(path: String) throws {
        let connection = try SQLiteConnection(path: path)
        try connection.migrateLibrarySchema()
        self.connection = connection
    }

    public func close() {
        try? connection.exec("PRAGMA wal_checkpoint(TRUNCATE)")
        connection.close()
    }

    /// Writes a file-provider index back to the shared folder. A local index has nothing to copy.
    public func flush() throws {
        try connection.publishMirror()
    }

    public func count() throws -> Int {
        Int(try connection.queryInt64("SELECT COUNT(*) FROM videos"))
    }

    public func scanInfo() throws -> ScanInfo {
        let statement = try connection.prepare("SELECT root_path, finished_at FROM scan_state WHERE id = 1")
        guard try statement.step() else { return ScanInfo(rootPath: nil, finishedAt: nil) }
        let finished = statement.columnDouble(1).map { Date(timeIntervalSince1970: $0) }
        return ScanInfo(rootPath: statement.columnString(0), finishedAt: finished)
    }

    public func list(
        matching rawQuery: String,
        scope: SearchScope,
        watch: WatchFilter = .all,
        collection: String? = nil,
        favoritesOnly: Bool = false,
        recentOnly: Bool = false
    ) throws -> [VideoListRow] {
        let match = SearchQuery.matchExpression(for: rawQuery, scope: scope)
        let words = SearchQuery.words(in: rawQuery, scope: scope)
        var conditions: [String] = []
        if let words {
            conditions += words.map { _ in
                """
                v.id IN (
                    SELECT rowid FROM videos_fts WHERE videos_fts MATCH ?
                    UNION SELECT rowid FROM fetched_tags_fts WHERE fetched_tags_fts MATCH ?
                )
                """
            }
        } else if match != nil {
            conditions.append("m.id IS NOT NULL")
        }
        switch watch {
        case .all:
            break
        case .unfinished:
            conditions.append("COALESCE(w.status, 'unwatched') != 'watched'")
        case .inProgress:
            conditions.append("COALESCE(w.status, 'unwatched') = 'inProgress'")
        case .watched:
            conditions.append("COALESCE(w.status, 'unwatched') = 'watched'")
        }
        if favoritesOnly {
            conditions.append("f.video_id IS NOT NULL")
        }
        if recentOnly {
            conditions.append("r.video_id IS NOT NULL")
        }
        if collection != nil {
            conditions.append(
                "v.id IN (SELECT video_id FROM video_tag WHERE tag = ? AND source = 'model')"
            )
        }
        let whereSQL = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        let joins = """
        LEFT JOIN watch w ON w.video_id = v.id
        LEFT JOIN favorite f ON f.video_id = v.id
        LEFT JOIN recent_view r ON r.video_id = v.id
        """
        let matches = match == nil ? "" : """
        WITH m AS MATERIALIZED (
            SELECT rowid AS id, bm25(videos_fts) AS rank FROM videos_fts WHERE videos_fts MATCH ?
        )
        """
        let from = "FROM videos v\n\(joins)" + (match == nil ? "" : "\nLEFT JOIN m ON m.id = v.id")
        let order: String
        if recentOnly {
            order = "ORDER BY r.viewed_at DESC, v.path"
        } else if match == nil {
            order = "ORDER BY v.file_mtime DESC, v.path"
        } else {
            // A video that only its tags from YouTube match has no rank, so it comes after the others.
            order = "ORDER BY m.id IS NULL, m.rank, v.path"
        }
        let sql = """
        \(matches)
        SELECT \(Self.listColumns)
        \(from)
        \(whereSQL)
        \(order)
        """

        let statement = try connection.prepare(sql)
        var bindIndex: Int32 = 1
        if let match {
            statement.bind(bindIndex, match)
            bindIndex += 1
        }
        for word in words ?? [] {
            statement.bind(bindIndex, word.video)
            statement.bind(bindIndex + 1, word.tags)
            bindIndex += 2
        }
        if let collection {
            statement.bind(bindIndex, collection)
        }
        var rows: [VideoListRow] = []
        do {
            while try statement.step() {
                rows.append(Self.readListRow(statement))
            }
        } catch {
            IndexLog.error(category: "index", "Search failed for \(match ?? ""): \(String(describing: error))")
            throw error
        }
        return rows
    }

    public func detail(id: Int64) throws -> VideoDetail? {
        let statement = try connection.prepare(
            """
            SELECT videos.id, videos.path, videos.filename, videos.relative_directory, videos.title,
                   videos.ext, videos.file_size, videos.file_mtime, videos.duration, videos.uploader,
                   videos.channel, videos.upload_date, videos.description, videos.video_id,
                   videos.webpage_url, videos.extractor, videos.tags, videos.playlist, videos.view_count,
                   videos.thumbnail_path, videos.has_info_json,
                   COALESCE(w.status, 'unwatched'), COALESCE(w.position, 0),
                   CASE WHEN f.video_id IS NULL THEN 0 ELSE 1 END,
                   m.readable, m.video_codec, m.audio_codec, m.width, m.height,
                   d.downloaded_at, videos.info_mtime
            FROM videos
            LEFT JOIN watch w ON w.video_id = videos.id
            LEFT JOIN favorite f ON f.video_id = videos.id
            LEFT JOIN media_info m ON m.video_id = videos.id
                AND m.file_size = videos.file_size AND m.file_mtime = videos.file_mtime
            LEFT JOIN download_time d ON d.video_id = videos.id
            WHERE videos.id = ?
            """
        )
        statement.bind(1, id)
        guard try statement.step() else { return nil }
        let storedTags = (statement.columnString(16) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        let tags = mergeTags(storedTags, try displayTags(videoID: id))
        let subjects = try modelSubjects(videoID: id)
        let downloadedAt = statement.columnDouble(29)
        // Zero when there is no .info.json or .description.
        let sidecarTime = statement.columnDouble(30) ?? 0
        return VideoDetail(
            id: statement.columnInt(0) ?? id,
            path: statement.columnString(1) ?? "",
            filename: statement.columnString(2) ?? "",
            relativeDirectory: statement.columnString(3) ?? "",
            title: statement.columnString(4) ?? "",
            ext: statement.columnString(5) ?? "",
            fileSize: statement.columnInt(6) ?? 0,
            fileModified: Date(timeIntervalSince1970: statement.columnDouble(7) ?? 0),
            duration: statement.columnDouble(8),
            uploader: statement.columnString(9) ?? "",
            channel: statement.columnString(10) ?? "",
            uploadDate: statement.columnString(11),
            videoDescription: statement.columnString(12) ?? "",
            videoID: statement.columnString(13),
            webpageURL: statement.columnString(14),
            extractor: statement.columnString(15),
            tags: tags,
            subjects: subjects,
            playlist: statement.columnString(17) ?? "",
            viewCount: statement.columnInt(18),
            thumbnailPath: statement.columnString(19),
            hasInfoJSON: (statement.columnInt(20) ?? 0) != 0,
            watchStatus: WatchStatus(rawValue: statement.columnString(21) ?? "") ?? .unwatched,
            watchPosition: statement.columnDouble(22) ?? 0,
            isFavorite: (statement.columnInt(23) ?? 0) != 0,
            readable: statement.columnInt(24).map { $0 != 0 },
            videoCodec: statement.columnString(25),
            audioCodec: statement.columnString(26),
            width: statement.columnInt(27).map(Int.init),
            height: statement.columnInt(28).map(Int.init),
            downloadedAt: downloadedAt.map(Date.init(timeIntervalSince1970:)),
            downloadedBy: downloadedAt == nil && sidecarTime > 0 ? Date(timeIntervalSince1970: sidecarTime) : nil
        )
    }

    /// Returns the newest change of any video's progress on either side of this one. `age` is how many seconds ago the
    /// video was there. When it changed after that, it stays as it is, and both sides are the same.
    @discardableResult
    public func setWatch(
        videoID: Int64, progress: WatchProgress, age: Double? = nil, now: Date = Date()
    ) throws -> StoredWatch {
        let before = try connection.queryDouble("SELECT COALESCE(MAX(updated_at), 0) FROM watch")
        if let age, age.isFinite, try watchDate(videoID) > now.timeIntervalSince1970 - age + Self.clockLeeway {
            return StoredWatch(before: before, after: before)
        }
        let stamp = Self.stamp(progress.updatedAt, after: before, now: now)
        let statement = try connection.prepare(
            """
            INSERT INTO watch (video_id, status, position, updated_at)
            VALUES (?, ?, ?, ?)
            ON CONFLICT(video_id) DO UPDATE SET
                status = excluded.status,
                position = excluded.position,
                updated_at = excluded.updated_at
            """
        )
        statement.bind(1, videoID)
        statement.bind(2, progress.status.rawValue)
        statement.bind(3, progress.position)
        statement.bind(4, stamp)
        try statement.stepDone()
        return StoredWatch(before: before, after: stamp)
    }

    private func watchDate(_ videoID: Int64) throws -> Double {
        let statement = try connection.prepare("SELECT updated_at FROM watch WHERE video_id = ?")
        statement.bind(1, videoID)
        return try statement.step() ? statement.columnDouble(0) ?? 0 : 0
    }

    /// A stored date can be this many seconds ahead of the server's clock.
    private static let clockLeeway = 5.0

    /// The time that is stored for a change. The apps notice changes by the newest time, so it never goes back,
    /// whatever the clock says on the device that sent it.
    private static func stamp(_ sent: Date?, after newest: Double, now: Date) -> Double {
        let now = now.timeIntervalSince1970
        let sent = sent?.timeIntervalSince1970 ?? now
        // A clock that is a little fast does no harm. One that is further ahead would put this before later changes.
        let time = sent > now + clockLeeway ? now : sent
        return time >= newest ? time : max(now, newest + 0.01)
    }

    /// Stores progress for a library path. Returns nil when that file is not in the index.
    public func setWatch(path: String, progress: WatchProgress, age: Double? = nil) throws -> StoredWatch? {
        guard let videoID = try videoID(forPath: LibraryPath.normalize(path)) else { return nil }
        return try setWatch(videoID: videoID, progress: progress, age: age)
    }

    public func setFavorite(videoID: Int64, isFavorite: Bool) throws {
        if isFavorite {
            let statement = try connection.prepare(
                """
                INSERT INTO favorite (video_id, updated_at)
                VALUES (?, ?)
                ON CONFLICT(video_id) DO UPDATE SET updated_at = excluded.updated_at
                """
            )
            statement.bind(1, videoID)
            statement.bind(2, Date().timeIntervalSince1970)
            try statement.stepDone()
        } else {
            let statement = try connection.prepare("DELETE FROM favorite WHERE video_id = ?")
            statement.bind(1, videoID)
            try statement.stepDone()
        }
    }

    /// Stores a favorite for a library path. Returns false when that file is not in the index.
    public func setFavorite(path: String, isFavorite: Bool) throws -> Bool {
        guard let videoID = try videoID(forPath: LibraryPath.normalize(path)) else { return false }
        try setFavorite(videoID: videoID, isFavorite: isFavorite)
        return true
    }

    public func videoID(forPath path: String) throws -> Int64? {
        let statement = try connection.prepare("SELECT id FROM videos WHERE path = ?")
        statement.bind(1, LibraryPath.normalize(path))
        guard try statement.step() else { return nil }
        return statement.columnInt(0)
    }

    func watchCount() throws -> Int {
        Int(try connection.queryInt64("SELECT COUNT(*) FROM watch"))
    }

    public func favoriteCount() throws -> Int {
        Int(try connection.queryInt64("SELECT COUNT(*) FROM favorite"))
    }

    /// Remembers that this video was played. The newest 100 stay.
    public func recordView(videoID: Int64, at: Date = Date()) throws {
        let newest = try connection.queryDouble("SELECT COALESCE(MAX(viewed_at), 0) FROM recent_view")
        let statement = try connection.prepare(
            """
            INSERT INTO recent_view (video_id, viewed_at)
            VALUES (?, ?)
            ON CONFLICT(video_id) DO UPDATE SET viewed_at = excluded.viewed_at
            """
        )
        statement.bind(1, videoID)
        statement.bind(2, Self.stamp(at, after: newest, now: Date()))
        try statement.stepDone()
        try connection.exec(
            """
            DELETE FROM recent_view
            WHERE video_id NOT IN (
                SELECT video_id FROM recent_view ORDER BY viewed_at DESC LIMIT 100
            )
            """
        )
    }

    public func recentCount() throws -> Int {
        Int(try connection.queryInt64("SELECT COUNT(*) FROM recent_view"))
    }

    /// One small read used to decide whether the startup snapshot is still the whole list.
    public func indexRevision() throws -> IndexRevision {
        let statement = try connection.prepare(
            """
            SELECT
                (SELECT COUNT(*) FROM videos),
                (SELECT COUNT(*) FROM favorite),
                (SELECT COUNT(*) FROM recent_view),
                (SELECT COALESCE(MAX(indexed_at), 0) FROM videos),
                (SELECT COALESCE(MAX(updated_at), 0) FROM watch),
                (SELECT COALESCE(MAX(updated_at), 0) FROM favorite),
                (SELECT COALESCE(MAX(viewed_at), 0) FROM recent_view),
                (SELECT COALESCE(MAX(assigned_at), 0) FROM model_assignment),
                (SELECT COALESCE(MAX(fetched_at), 0) FROM tag_fetch),
                (SELECT COALESCE(MAX(fetched_at), 0) FROM comment_fetch),
                (SELECT COUNT(*) FROM video_comment),
                (SELECT COALESCE(MAX(fetched_at), 0) FROM thumbnail_fetch)
            """
        )
        guard try statement.step() else {
            return IndexRevision(
                videoCount: 0,
                favoriteCount: 0,
                recentCount: 0,
                newestIndexedAt: 0,
                newestWatchUpdate: 0,
                newestFavoriteUpdate: 0,
                newestRecentView: 0,
                newestAssignment: 0,
                newestTagFetch: 0
            )
        }
        return IndexRevision(
            videoCount: Int(statement.columnInt(0) ?? 0),
            favoriteCount: Int(statement.columnInt(1) ?? 0),
            recentCount: Int(statement.columnInt(2) ?? 0),
            newestIndexedAt: statement.columnDouble(3) ?? 0,
            newestWatchUpdate: statement.columnDouble(4) ?? 0,
            newestFavoriteUpdate: statement.columnDouble(5) ?? 0,
            newestRecentView: statement.columnDouble(6) ?? 0,
            newestAssignment: statement.columnDouble(7) ?? 0,
            newestTagFetch: statement.columnDouble(8) ?? 0,
            newestCommentFetch: statement.columnDouble(9) ?? 0,
            commentCount: Int(statement.columnInt(10) ?? 0),
            newestThumbnailFetch: statement.columnDouble(11) ?? 0
        )
    }

    func fingerprints() throws -> [String: FileFingerprint] {
        let statement = try connection.prepare(
            "SELECT path, file_size, file_mtime, info_mtime, info_size, metadata_version, thumbnail_path FROM videos"
        )
        var result: [String: FileFingerprint] = [:]
        while try statement.step() {
            guard let path = statement.columnString(0) else { continue }
            result[path] = FileFingerprint(
                fileSize: statement.columnInt(1) ?? 0,
                fileMTime: statement.columnDouble(2) ?? 0,
                infoMTime: statement.columnDouble(3) ?? 0,
                infoSize: statement.columnInt(4) ?? 0,
                metadataVersion: Int(statement.columnInt(5) ?? 0),
                thumbnailPath: statement.columnString(6)
            )
        }
        return result
    }

    func updateRoot(_ path: String) throws {
        let statement = try connection.prepare("UPDATE scan_state SET root_path = ? WHERE id = 1")
        statement.bind(1, path)
        try statement.stepDone()
    }

    func markFinished(root: String, at date: Date) throws {
        let statement = try connection.prepare(
            "UPDATE scan_state SET root_path = ?, finished_at = ? WHERE id = 1"
        )
        statement.bind(1, root)
        statement.bind(2, date.timeIntervalSince1970)
        try statement.stepDone()
    }

    func upsert(_ files: [IndexedFile]) throws {
        guard !files.isEmpty else { return }
        let sql = """
        INSERT INTO videos (
            path, filename, relative_directory, title, ext,
            file_size, file_mtime, info_mtime, info_size,
            duration, uploader, channel, upload_date, description,
            video_id, webpage_url, extractor, tags, playlist,
            view_count, thumbnail_path, has_info_json, metadata_version, indexed_at
        ) VALUES (
            ?, ?, ?, ?, ?,
            ?, ?, ?, ?,
            ?, ?, ?, ?, ?,
            ?, ?, ?, ?, ?,
            ?, ?, ?, ?, ?
        )
        ON CONFLICT(path) DO UPDATE SET
            filename = excluded.filename,
            relative_directory = excluded.relative_directory,
            title = excluded.title,
            ext = excluded.ext,
            file_size = excluded.file_size,
            file_mtime = excluded.file_mtime,
            info_mtime = excluded.info_mtime,
            info_size = excluded.info_size,
            duration = excluded.duration,
            uploader = excluded.uploader,
            channel = excluded.channel,
            upload_date = excluded.upload_date,
            description = excluded.description,
            video_id = excluded.video_id,
            webpage_url = excluded.webpage_url,
            extractor = excluded.extractor,
            tags = excluded.tags,
            playlist = excluded.playlist,
            view_count = excluded.view_count,
            thumbnail_path = excluded.thumbnail_path,
            has_info_json = excluded.has_info_json,
            metadata_version = excluded.metadata_version,
            indexed_at = excluded.indexed_at
        """
        let now = Date().timeIntervalSince1970
        try connection.transaction {
            let statement = try connection.prepare(sql)
            let forgetDownload = try connection.prepare(
                "DELETE FROM download_time WHERE video_id = (SELECT id FROM videos WHERE path = ?)"
            )
            let saveDownload = try connection.prepare(
                "INSERT INTO download_time (video_id, downloaded_at) SELECT id, ? FROM videos WHERE path = ?"
            )
            let existingThumb = try connection.prepare("SELECT thumbnail_path FROM videos WHERE path = ?")
            for file in files {
                let thumbnailPath = try Self.keptThumbnailPath(file, existing: existingThumb)
                statement.reset()
                var index: Int32 = 1
                statement.bind(index, file.path); index += 1
                statement.bind(index, file.filename); index += 1
                statement.bind(index, file.relativeDirectory); index += 1
                statement.bind(index, file.title); index += 1
                statement.bind(index, file.ext); index += 1
                statement.bind(index, file.fileSize); index += 1
                statement.bind(index, file.fileMTime); index += 1
                statement.bind(index, file.infoMTime); index += 1
                statement.bind(index, file.infoSize); index += 1
                statement.bind(index, file.duration); index += 1
                statement.bind(index, file.uploader); index += 1
                statement.bind(index, file.channel); index += 1
                statement.bind(index, file.uploadDate); index += 1
                statement.bind(index, file.videoDescription); index += 1
                statement.bind(index, file.videoID); index += 1
                statement.bind(index, file.webpageURL); index += 1
                statement.bind(index, file.extractor); index += 1
                statement.bind(index, file.tags.joined(separator: "\n")); index += 1
                statement.bind(index, file.playlist); index += 1
                statement.bind(index, file.viewCount); index += 1
                statement.bind(index, thumbnailPath); index += 1
                statement.bind(index, file.hasInfoJSON ? Int64(1) : Int64(0)); index += 1
                statement.bind(index, Int64(file.metadataVersion)); index += 1
                statement.bind(index, now)
                try statement.stepDone()
                forgetDownload.reset()
                forgetDownload.bind(1, file.path)
                try forgetDownload.stepDone()
                if let downloadedAt = file.downloadedAt {
                    saveDownload.reset()
                    saveDownload.bind(1, downloadedAt)
                    saveDownload.bind(2, file.path)
                    try saveDownload.stepDone()
                }
            }
        }
    }

    /// Removes index rows whose files were not seen. Call this only after a complete, readable scan.
    func prune(keeping paths: Set<String>) throws -> Int {
        try connection.exec("DROP TABLE IF EXISTS temp.seen_paths")
        try connection.exec("CREATE TEMP TABLE seen_paths (path TEXT PRIMARY KEY)")
        try connection.transaction {
            let statement = try connection.prepare("INSERT OR IGNORE INTO temp.seen_paths(path) VALUES (?)")
            for path in paths {
                statement.reset()
                statement.bind(1, path)
                try statement.stepDone()
            }
        }
        let before = try count()
        try carryOverFromMissing(keeping: paths)
        try connection.exec("DELETE FROM videos WHERE path NOT IN (SELECT path FROM temp.seen_paths)")
        try connection.exec("DELETE FROM watch WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM favorite WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM recent_view WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM video_tag WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM tag_fetch WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM thumbnail_fetch WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM model_assignment WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM media_info WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM download_time WHERE video_id NOT IN (SELECT id FROM videos)")
        try connection.exec("DELETE FROM duplicate_mark WHERE video_id NOT IN (SELECT id FROM videos)")
        try discardOrphanedYouTubeData()
        try connection.exec("DELETE FROM content_print WHERE video_id NOT IN (SELECT id FROM videos)")
        try dropOrphanDismissals()
        let after = try count()
        return before - after
    }

    /// Comments and YouTube's last answer are stored by YouTube id, so they stay while any copy of the video is here.
    private func discardOrphanedYouTubeData() throws {
        for table in ["video_comment", "comment_fetch", "youtube_availability"] {
            try connection.exec(
                """
                DELETE FROM \(table) WHERE youtube_id NOT IN (
                    SELECT trim(video_id) FROM videos WHERE trim(COALESCE(video_id, '')) != ''
                )
                """
            )
        }
    }

    public func videoIDs() throws -> Set<Int64> {
        let statement = try connection.prepare("SELECT id FROM videos")
        var ids: Set<Int64> = []
        while try statement.step() {
            if let id = statement.columnInt(0) { ids.insert(id) }
        }
        return ids
    }

    /// Copies the tags in the .info.json files to where grouping and the details read them. Each rescan ends with this.
    /// Fetched YouTube tags are left in place.
    public func refreshLocalTags() throws {
        let read = try connection.prepare("SELECT id, tags FROM videos WHERE COALESCE(tags, '') != ''")
        let insert = try connection.prepare(
            "INSERT OR IGNORE INTO video_tag (video_id, tag, display, source) VALUES (?, ?, ?, ?)"
        )
        try connection.transaction {
            // Earlier versions also stored 'derived' tags, made from titles and descriptions.
            try connection.exec("DELETE FROM video_tag WHERE source IN ('derived', 'indexed')")
            while try read.step() {
                let id = read.columnInt(0) ?? 0
                for tag in TopicTags.storedTags(read.columnString(1) ?? "") {
                    try insertTag(insert, videoID: id, tag: tag, source: "indexed")
                }
            }
        }
    }

    /// "Pumpkins" is not its own collection when "Smashing Pumpkins" already covers those videos.
    private static func withoutCoveredWords(_ rows: [VideoCollection]) -> [VideoCollection] {
        let phrases = rows.filter { $0.tag.contains(" ") }
        return rows.filter { row in
            let words = row.tag.split(separator: " ")
            guard words.count == 1 else { return true }
            let word = words[0]
            return !phrases.contains { phrase in
                phrase.tag.split(separator: " ").contains(word)
                    && phrase.count * 10 >= row.count * 7
            }
        }
    }

    /// Videos with no sidecar tags and no completed fetch. A transient failure stays in this queue.
    public func tagFetchQueue() throws -> [TagFetchTarget] {
        let statement = try connection.prepare(
            """
            SELECT v.id, COALESCE(v.video_id, ''), COALESCE(v.webpage_url, '')
            FROM videos v
            WHERE trim(COALESCE(v.tags, '')) = ''
              AND NOT EXISTS (SELECT 1 FROM tag_fetch f WHERE f.video_id = v.id)
              AND (
                trim(COALESCE(v.webpage_url, '')) != ''
                OR trim(COALESCE(v.video_id, '')) != ''
              )
            ORDER BY v.id
            """
        )
        var targets: [TagFetchTarget] = []
        while try statement.step() {
            targets.append(
                TagFetchTarget(
                    id: statement.columnInt(0) ?? 0,
                    videoID: statement.columnString(1) ?? "",
                    webpageURL: statement.columnString(2) ?? ""
                )
            )
        }
        return targets
    }

    /// YouTube videos that have never had a comment fetch. One row per YouTube id.
    public func commentFetchQueue() throws -> [CommentFetchTarget] {
        let statement = try connection.prepare(
            """
            SELECT trim(v.video_id), v.title,
                   CASE WHEN trim(v.channel) != '' THEN v.channel ELSE v.uploader END,
                   COALESCE(v.webpage_url, '')
            FROM videos v
            WHERE v.id IN (
                SELECT MIN(id) FROM videos
                WHERE trim(COALESCE(video_id, '')) != ''
                GROUP BY trim(video_id)
            )
            AND NOT EXISTS (
                SELECT 1 FROM comment_fetch c WHERE c.youtube_id = trim(v.video_id)
            )
            ORDER BY v.id
            """
        )
        return try commentTargets(from: statement)
    }

    /// Videos still in the library for these YouTube ids. A file that is already gone is not fetched again.
    public func commentTargets(youtubeIDs: [String]) throws -> [CommentFetchTarget] {
        let video = try connection.prepare(
            """
            SELECT trim(video_id), title,
                   CASE WHEN trim(channel) != '' THEN channel ELSE uploader END,
                   COALESCE(webpage_url, '')
            FROM videos
            WHERE trim(video_id) = ?
            ORDER BY id
            LIMIT 1
            """
        )
        var targets: [CommentFetchTarget] = []
        for id in youtubeIDs {
            video.reset()
            video.bind(1, id)
            if try video.step() {
                targets.append(commentTarget(from: video))
            }
        }
        return targets
    }

    /// Nil when this YouTube id has never been fetched.
    public func comments(for youtubeID: String) throws -> [SavedComment]? {
        let fetched = try connection.prepare("SELECT 1 FROM comment_fetch WHERE youtube_id = ? LIMIT 1")
        fetched.bind(1, youtubeID)
        guard try fetched.step() else { return nil }
        let statement = try connection.prepare(
            """
            SELECT comment_id, author, text, like_count, published_at
            FROM video_comment
            WHERE youtube_id = ?
            ORDER BY position
            """
        )
        statement.bind(1, youtubeID)
        var comments: [SavedComment] = []
        while try statement.step() {
            comments.append(
                SavedComment(
                    id: statement.columnString(0) ?? "",
                    author: statement.columnString(1) ?? "",
                    text: statement.columnString(2) ?? "",
                    likeCount: Int(statement.columnInt(3) ?? 0),
                    publishedAt: statement.columnDouble(4)
                )
            )
        }
        return comments
    }

    public func saveComments(
        youtubeID: String,
        title: String,
        channel: String,
        webpageURL: String,
        comments: [SavedComment]
    ) throws {
        try connection.transaction {
            let fetch = try connection.prepare(
                """
                INSERT INTO comment_fetch (
                    youtube_id, title, channel, webpage_url, fetched_at, comment_count
                ) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(youtube_id) DO UPDATE SET
                    title = excluded.title,
                    channel = excluded.channel,
                    webpage_url = excluded.webpage_url,
                    fetched_at = excluded.fetched_at,
                    comment_count = excluded.comment_count
                """
            )
            var stored: [SavedComment] = []
            var seen: Set<String> = []
            for comment in comments where seen.insert(comment.id).inserted {
                stored.append(comment)
            }
            fetch.bind(1, youtubeID)
            fetch.bind(2, title)
            fetch.bind(3, channel)
            fetch.bind(4, webpageURL)
            fetch.bind(5, Date().timeIntervalSince1970)
            fetch.bind(6, Int64(stored.count))
            try fetch.stepDone()

            let delete = try connection.prepare("DELETE FROM video_comment WHERE youtube_id = ?")
            delete.bind(1, youtubeID)
            try delete.stepDone()

            let insert = try connection.prepare(
                """
                INSERT INTO video_comment (
                    youtube_id, comment_id, author, text, like_count, published_at, position
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                """
            )
            for (position, comment) in stored.enumerated() {
                insert.reset()
                insert.bind(1, youtubeID)
                insert.bind(2, comment.id)
                insert.bind(3, comment.author)
                insert.bind(4, comment.text)
                insert.bind(5, Int64(comment.likeCount))
                insert.bind(6, comment.publishedAt)
                insert.bind(7, Int64(position))
                try insert.stepDone()
            }
        }
    }

    /// Removes fetches that stored no comment text, so those videos can be asked again.
    public func discardEmptyCommentFetches() throws -> Int {
        let count = try connection.queryInt64("SELECT COUNT(*) FROM comment_fetch WHERE comment_count = 0")
        try connection.exec(
            """
            DELETE FROM video_comment WHERE youtube_id IN (
                SELECT youtube_id FROM comment_fetch WHERE comment_count = 0
            )
            """
        )
        try connection.exec("DELETE FROM comment_fetch WHERE comment_count = 0")
        return Int(count)
    }

    /// Comments whose video is gone. A rescan deletes these, so the list is empty after one. Older apps still ask for it.
    public func archivedComments() throws -> [CommentArchiveEntry] {
        let statement = try connection.prepare(
            """
            SELECT c.youtube_id, c.title, c.channel, c.webpage_url, c.comment_count
            FROM comment_fetch c
            WHERE c.comment_count > 0
              AND c.youtube_id NOT IN (
                SELECT trim(video_id) FROM videos
                WHERE trim(COALESCE(video_id, '')) != ''
              )
            ORDER BY c.title COLLATE NOCASE
            """
        )
        var entries: [CommentArchiveEntry] = []
        while try statement.step() {
            entries.append(
                CommentArchiveEntry(
                    id: statement.columnString(0) ?? "",
                    title: statement.columnString(1) ?? "",
                    channel: statement.columnString(2) ?? "",
                    webpageURL: statement.columnString(3) ?? "",
                    commentCount: Int(statement.columnInt(4) ?? 0)
                )
            )
        }
        return entries
    }

    private func commentTargets(from statement: Statement) throws -> [CommentFetchTarget] {
        var targets: [CommentFetchTarget] = []
        while try statement.step() {
            targets.append(commentTarget(from: statement))
        }
        return targets
    }

    private func commentTarget(from statement: Statement) -> CommentFetchTarget {
        CommentFetchTarget(
            youtubeID: statement.columnString(0) ?? "",
            title: statement.columnString(1) ?? "",
            channel: statement.columnString(2) ?? "",
            webpageURL: statement.columnString(3) ?? ""
        )
    }

    public func tagFetchExists(videoID: Int64) throws -> Bool {
        let statement = try connection.prepare("SELECT 1 FROM tag_fetch WHERE video_id = ? LIMIT 1")
        statement.bind(1, videoID)
        return try statement.step()
    }

    /// Rows whose YouTube id or page URL matches a key from `YouTubeTagLine.retryKey`.
    public func tagFetchTargets(matchingKeys keys: Set<String>) throws -> [TagFetchTarget] {
        guard !keys.isEmpty else { return [] }
        let statement = try connection.prepare(
            """
            SELECT v.id, COALESCE(v.video_id, ''), COALESCE(v.webpage_url, '')
            FROM videos v
            """
        )
        var targets: [TagFetchTarget] = []
        while try statement.step() {
            let videoID = statement.columnString(1) ?? ""
            let page = statement.columnString(2) ?? ""
            guard keys.contains(YouTubeTagLine.retryKey(videoID: videoID, webpageURL: page)) else { continue }
            targets.append(
                TagFetchTarget(
                    id: statement.columnInt(0) ?? 0,
                    videoID: videoID,
                    webpageURL: page
                )
            )
        }
        return targets
    }

    public func saveFetchedTags(videoID: Int64, tags: [String]) throws {
        var seen: Set<String> = []
        let normalized = tags.compactMap { tag -> TopicTag? in
            guard let tag = TopicTags.normalize(tag), seen.insert(tag.key).inserted else { return nil }
            return tag
        }
        let insert = try connection.prepare(
            "INSERT OR IGNORE INTO video_tag (video_id, tag, display, source) VALUES (?, ?, ?, ?)"
        )
        let delete = try connection.prepare("DELETE FROM video_tag WHERE video_id = ? AND source = 'youtube'")
        let record = try connection.prepare(
            "INSERT OR REPLACE INTO tag_fetch (video_id, fetched_at, tag_count) VALUES (?, ?, ?)"
        )
        try connection.transaction {
            delete.bind(1, videoID)
            try delete.stepDone()
            for tag in normalized {
                try insertTag(insert, videoID: videoID, tag: tag, source: "youtube")
            }
            record.bind(1, videoID)
            record.bind(2, Date().timeIntervalSince1970)
            record.bind(3, Int64(normalized.count))
            try record.stepDone()
        }
    }

    /// Videos with no thumbnail and no completed fetch. A sidecar already on disk is recorded here and left out of `pending`.
    public func thumbnailFetchQueue() throws -> ThumbnailFetchQueue {
        let ready = try adoptSidecarsAlreadyOnDisk()
        return ThumbnailFetchQueue(pending: try pendingThumbnailTargets(), ready: ready)
    }

    /// Rows with no downloaded thumbnail whose YouTube id or page URL matches a key from `YouTubeTagLine.retryKey`.
    public func thumbnailFetchTargets(matchingKeys keys: Set<String>) throws -> [TagFetchTarget] {
        guard !keys.isEmpty else { return [] }
        let statement = try connection.prepare(
            """
            SELECT v.id, COALESCE(v.video_id, ''), COALESCE(v.webpage_url, '')
            FROM videos v
            WHERE trim(COALESCE(v.thumbnail_path, '')) = ''
               OR EXISTS (SELECT 1 FROM thumbnail_fetch f WHERE f.video_id = v.id AND f.found = 0)
            """
        )
        var targets: [TagFetchTarget] = []
        while try statement.step() {
            let videoID = statement.columnString(1) ?? ""
            let page = statement.columnString(2) ?? ""
            guard keys.contains(YouTubeTagLine.retryKey(videoID: videoID, webpageURL: page)) else { continue }
            targets.append(
                TagFetchTarget(
                    id: statement.columnInt(0) ?? 0,
                    videoID: videoID,
                    webpageURL: page
                )
            )
        }
        return targets
    }

    /// Points the video at a thumbnail file and records the fetch. The path is chosen by the server.
    public func assignFetchedThumbnail(videoID: Int64, path: String) throws {
        let exists = try connection.prepare("SELECT 1 FROM videos WHERE id = ? LIMIT 1")
        exists.bind(1, videoID)
        guard try exists.step() else {
            throw StoreError(message: "That video is not in the index.")
        }
        let update = try connection.prepare("UPDATE videos SET thumbnail_path = ? WHERE id = ?")
        let record = try connection.prepare(
            """
            INSERT INTO thumbnail_fetch (video_id, fetched_at, found) VALUES (?, ?, 1)
            ON CONFLICT(video_id) DO UPDATE SET
                fetched_at = excluded.fetched_at,
                found = excluded.found
            """
        )
        let now = Date().timeIntervalSince1970
        try connection.transaction {
            update.bind(1, path)
            update.bind(2, videoID)
            try update.stepDone()
            record.bind(1, videoID)
            record.bind(2, now)
            try record.stepDone()
        }
    }

    /// Records a download that found nothing. A later miss does not rewrite `fetched_at`. Returns true when this is the first record.
    public func recordThumbnailMiss(videoID: Int64) throws -> Bool {
        let video = try connection.prepare("SELECT 1 FROM videos WHERE id = ? LIMIT 1")
        video.bind(1, videoID)
        guard try video.step() else {
            throw StoreError(message: "That video is not in the index.")
        }
        let fetched = try connection.prepare("SELECT 1 FROM thumbnail_fetch WHERE video_id = ? LIMIT 1")
        fetched.bind(1, videoID)
        if try fetched.step() { return false }
        let record = try connection.prepare(
            "INSERT INTO thumbnail_fetch (video_id, fetched_at, found) VALUES (?, ?, 0)"
        )
        record.bind(1, videoID)
        record.bind(2, Date().timeIntervalSince1970)
        try record.stepDone()
        return true
    }

    /// Forgets that a thumbnail was found for a video that no longer has one, such as when the image beside it was deleted.
    /// The video then counts as never asked about, so it can get a download or a frame.
    func forgetLostThumbnails() throws {
        try connection.exec(
            """
            DELETE FROM thumbnail_fetch WHERE found = 1 AND video_id IN (
                SELECT id FROM videos WHERE trim(COALESCE(thumbnail_path, '')) = ''
            )
            """
        )
    }

    /// Videos with no thumbnail whose download found nothing, or that have no page to download from.
    /// A sound-only file is left out, because it has no frame to take.
    public func frameSnapshotQueue() throws -> [FrameSnapshotTarget] {
        let statement = try connection.prepare(
            """
            SELECT v.id, v.path, v.duration
            FROM videos v
            WHERE trim(COALESCE(v.thumbnail_path, '')) = ''
              AND (
                EXISTS (SELECT 1 FROM thumbnail_fetch f WHERE f.video_id = v.id AND f.found = 0)
                OR (
                    trim(COALESCE(v.webpage_url, '')) = ''
                    AND trim(COALESCE(v.video_id, '')) = ''
                )
              )
              AND NOT \(Self.isSoundOnly)
            ORDER BY v.id
            """
        )
        var targets: [FrameSnapshotTarget] = []
        while try statement.step() {
            targets.append(
                FrameSnapshotTarget(
                    id: statement.columnInt(0) ?? 0,
                    path: statement.columnString(1) ?? "",
                    duration: statement.columnDouble(2)
                )
            )
        }
        return targets
    }

    /// Points the video at a frame taken from its file. A thumbnail that arrived in the meantime wins, and this returns false.
    /// `found` stays 0 because the download still found nothing. The new `fetched_at` tells clients the list changed.
    public func assignFrameSnapshot(videoID: Int64, path: String) throws -> Bool {
        let empty = try connection.prepare(
            "SELECT 1 FROM videos WHERE id = ? AND trim(COALESCE(thumbnail_path, '')) = '' LIMIT 1"
        )
        empty.bind(1, videoID)
        guard try empty.step() else { return false }
        let update = try connection.prepare("UPDATE videos SET thumbnail_path = ? WHERE id = ?")
        let record = try connection.prepare(
            """
            INSERT INTO thumbnail_fetch (video_id, fetched_at, found) VALUES (?, ?, 0)
            ON CONFLICT(video_id) DO UPDATE SET fetched_at = excluded.fetched_at
            """
        )
        try connection.transaction {
            update.bind(1, path)
            update.bind(2, videoID)
            try update.stepDone()
            record.bind(1, videoID)
            record.bind(2, Date().timeIntervalSince1970)
            try record.stepDone()
        }
        return true
    }

    /// Frames in use as thumbnails that were saved after `after`, oldest first, with the time of the newest one.
    public func frameSnapshots(after: Double) throws -> (made: Int, ready: [ThumbnailReady], newest: Double) {
        // The name matches `FrameSnapshot.fileName`.
        let statement = try connection.prepare(
            """
            SELECT v.id, v.thumbnail_path, f.fetched_at
            FROM videos v
            JOIN thumbnail_fetch f ON f.video_id = v.id
            WHERE f.found = 0 AND v.thumbnail_path LIKE '%/' || v.id || '-frame.jpg'
            ORDER BY f.fetched_at
            """
        )
        var made = 0
        var ready: [ThumbnailReady] = []
        var newest = after
        while try statement.step() {
            made += 1
            let saved = statement.columnDouble(2) ?? 0
            guard saved > after else { continue }
            newest = max(newest, saved)
            ready.append(
                ThumbnailReady(id: statement.columnInt(0) ?? 0, thumbnailPath: statement.columnString(1) ?? "")
            )
        }
        return (made, ready, newest)
    }

    /// A scan with no sidecar clears a file that used to sit beside the video. A download stored elsewhere stays.
    private static func keptThumbnailPath(_ file: IndexedFile, existing: Statement) throws -> String? {
        if let path = file.thumbnailPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return path
        }
        existing.reset()
        existing.bind(1, file.path)
        guard try existing.step(),
              let current = existing.columnString(0)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !current.isEmpty,
              ThumbnailFile.keepsDownloadedPath(current, videoPath: file.path) else {
            return nil
        }
        return current
    }

    private func pendingThumbnailTargets() throws -> [TagFetchTarget] {
        let statement = try connection.prepare(
            """
            SELECT v.id, COALESCE(v.video_id, ''), COALESCE(v.webpage_url, '')
            FROM videos v
            WHERE trim(COALESCE(v.thumbnail_path, '')) = ''
              AND NOT EXISTS (SELECT 1 FROM thumbnail_fetch f WHERE f.video_id = v.id)
              AND (
                trim(COALESCE(v.webpage_url, '')) != ''
                OR trim(COALESCE(v.video_id, '')) != ''
              )
            ORDER BY v.id
            """
        )
        var targets: [TagFetchTarget] = []
        while try statement.step() {
            targets.append(
                TagFetchTarget(
                    id: statement.columnInt(0) ?? 0,
                    videoID: statement.columnString(1) ?? "",
                    webpageURL: statement.columnString(2) ?? ""
                )
            )
        }
        return targets
    }

    private func adoptSidecarsAlreadyOnDisk() throws -> [ThumbnailReady] {
        let statement = try connection.prepare(
            """
            SELECT v.id, v.path
            FROM videos v
            WHERE trim(COALESCE(v.thumbnail_path, '')) = ''
              AND NOT EXISTS (SELECT 1 FROM thumbnail_fetch f WHERE f.video_id = v.id)
            """
        )
        var found: [(Int64, String)] = []
        while try statement.step() {
            let id = statement.columnInt(0) ?? 0
            let path = statement.columnString(1) ?? ""
            if let sidecar = ThumbnailFile.sidecar(beside: path) {
                found.append((id, sidecar))
            }
        }
        guard !found.isEmpty else { return [] }
        let update = try connection.prepare("UPDATE videos SET thumbnail_path = ? WHERE id = ?")
        let record = try connection.prepare(
            """
            INSERT INTO thumbnail_fetch (video_id, fetched_at, found) VALUES (?, ?, 1)
            ON CONFLICT(video_id) DO UPDATE SET
                fetched_at = excluded.fetched_at,
                found = excluded.found
            """
        )
        let now = Date().timeIntervalSince1970
        try connection.transaction {
            for (id, path) in found {
                update.reset()
                update.bind(1, path)
                update.bind(2, id)
                try update.stepDone()
                record.reset()
                record.bind(1, id)
                record.bind(2, now)
                try record.stepDone()
            }
        }
        return found.map { ThumbnailReady(id: $0.0, thumbnailPath: $0.1) }
    }

    /// Tags were fetched, came with the file, or have no page to be fetched from.
    private static let tagsAreKnown = """
        (EXISTS (SELECT 1 FROM tag_fetch f WHERE f.video_id = v.id)
         OR length(trim(COALESCE(v.tags, ''))) > 0
         OR (length(trim(COALESCE(v.webpage_url, ''))) = 0 AND length(trim(COALESCE(v.video_id, ''))) = 0))
        """

    /// The videos `subjectQueue` leaves out until a client reports their tags.
    public func videosWaitingForTags() throws -> TagWait {
        let statement = try connection.prepare(
            "SELECT COALESCE(v.webpage_url, '') FROM videos v WHERE NOT \(Self.tagsAreKnown)"
        )
        var count = 0
        var sites: Set<String> = []
        while try statement.step() {
            count += 1
            sites.insert(TagWait.site(webpageURL: statement.columnString(0) ?? ""))
        }
        return TagWait(count: count, sites: sites.sorted())
    }

    /// Videos whose YouTube tags are already known, and whose title or tags have not been grouped yet.
    /// A video still waiting on yt-dlp stays out, so it is sent once with its tags rather than twice.
    public func subjectQueue(limit: Int) throws -> [SubjectCandidate] {
        guard limit > 0 else { return [] }
        let ready = try connection.prepare(
            """
            SELECT v.id, v.title, COALESCE(a.fingerprint, '')
            FROM videos v
            LEFT JOIN model_assignment a ON a.video_id = v.id
            WHERE \(Self.tagsAreKnown)
            ORDER BY v.id
            """
        )
        var pending: [(id: Int64, title: String, stored: String)] = []
        while try ready.step() {
            pending.append((ready.columnInt(0) ?? 0, ready.columnString(1) ?? "", ready.columnString(2) ?? ""))
        }
        let tags = try tagsByVideo()
        var queue: [SubjectCandidate] = []
        for row in pending {
            let names = tags[row.id] ?? []
            let fingerprint = SubjectGrouping.fingerprint(title: row.title, tags: names)
            guard fingerprint != row.stored else { continue }
            queue.append(SubjectCandidate(id: row.id, title: row.title, tags: names, fingerprint: fingerprint))
            if queue.count == limit { break }
        }
        return queue
    }

    public func knownSubjectNames(limit: Int) throws -> [String] {
        guard limit > 0 else { return [] }
        let statement = try connection.prepare(
            """
            SELECT MIN(display)
            FROM video_tag
            WHERE source = 'model'
            GROUP BY tag
            ORDER BY COUNT(DISTINCT video_id) DESC, MIN(display)
            LIMIT ?
            """
        )
        statement.bind(1, Int64(limit))
        var names: [String] = []
        while try statement.step() {
            if let name = statement.columnString(0), !name.isEmpty {
                names.append(name)
            }
        }
        return names
    }

    public func saveSubjectAssignments(_ assignments: [SubjectAssignment], candidates: [SubjectCandidate]) throws {
        let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        let deleteTags = try connection.prepare("DELETE FROM video_tag WHERE video_id = ? AND source = 'model'")
        let insert = try connection.prepare(
            "INSERT OR IGNORE INTO video_tag (video_id, tag, display, source) VALUES (?, ?, ?, ?)"
        )
        let record = try connection.prepare(
            "INSERT OR REPLACE INTO model_assignment (video_id, fingerprint, assigned_at) VALUES (?, ?, ?)"
        )
        try connection.transaction {
            for assignment in assignments {
                guard let candidate = byID[assignment.id] else { continue }
                deleteTags.reset()
                deleteTags.bind(1, assignment.id)
                try deleteTags.stepDone()
                var seen: Set<String> = []
                var saved = 0
                for raw in assignment.subjects {
                    guard saved < 3, let tag = SubjectGrouping.subject(from: raw), seen.insert(tag.key).inserted else {
                        continue
                    }
                    try insertTag(insert, videoID: assignment.id, tag: tag, source: "model")
                    saved += 1
                }
                record.reset()
                record.bind(1, assignment.id)
                record.bind(2, candidate.fingerprint)
                record.bind(3, Date().timeIntervalSince1970)
                try record.stepDone()
            }
        }
    }

    public func subjectCollections(minimumSize: Int = TopicTags.minimumCollectionSize) throws -> [VideoCollection] {
        let total = try count()
        let maximum = max(minimumSize, Int((Double(total) * TopicTags.maximumFraction).rounded(.down)))
        let statement = try connection.prepare(
            """
            SELECT tag, MIN(display), COUNT(DISTINCT video_id)
            FROM video_tag
            WHERE source = 'model'
            GROUP BY tag
            HAVING COUNT(DISTINCT video_id) >= ? AND COUNT(DISTINCT video_id) <= ?
            ORDER BY COUNT(DISTINCT video_id) DESC, MIN(display)
            LIMIT 300
            """
        )
        statement.bind(1, Int64(minimumSize))
        statement.bind(2, Int64(maximum))
        var rows: [VideoCollection] = []
        while try statement.step() {
            rows.append(
                VideoCollection(
                    tag: statement.columnString(0) ?? "",
                    name: statement.columnString(1) ?? "",
                    count: Int(statement.columnInt(2) ?? 0)
                )
            )
        }
        return rows
    }

    public func subjectProgress() throws -> SubjectProgress {
        SubjectProgress(
            assigned: Int(try connection.queryInt64("SELECT COUNT(*) FROM model_assignment")),
            total: Int(try connection.queryInt64("SELECT COUNT(*) FROM videos"))
        )
    }

    private func tagsByVideo() throws -> [Int64: [String]] {
        let statement = try connection.prepare(
            """
            SELECT video_id, display FROM video_tag
            WHERE source IN ('indexed', 'youtube')
            ORDER BY video_id, rowid
            """
        )
        var tags: [Int64: [String]] = [:]
        while try statement.step() {
            let id = statement.columnInt(0) ?? 0
            let name = statement.columnString(1) ?? ""
            guard !name.isEmpty else { continue }
            tags[id, default: []].append(name)
        }
        return tags
    }

    private func modelSubjects(videoID: Int64) throws -> [DetailSubject] {
        let statement = try connection.prepare(
            """
            SELECT tag, MIN(display) FROM video_tag
            WHERE video_id = ? AND source = 'model'
            GROUP BY tag
            ORDER BY MIN(display)
            """
        )
        statement.bind(1, videoID)
        var subjects: [DetailSubject] = []
        while try statement.step() {
            guard let tag = statement.columnString(0), !tag.isEmpty else { continue }
            let name = statement.columnString(1) ?? tag
            subjects.append(DetailSubject(tag: tag, name: name.isEmpty ? tag : name))
        }
        return subjects
    }

    private func displayTags(videoID: Int64) throws -> [String] {
        let statement = try connection.prepare(
            """
            SELECT MIN(display) FROM video_tag
            WHERE video_id = ? AND source IN ('indexed', 'youtube')
            GROUP BY tag
            ORDER BY MIN(display)
            """
        )
        statement.bind(1, videoID)
        var names: [String] = []
        while try statement.step() {
            if let name = statement.columnString(0), !name.isEmpty {
                names.append(name)
            }
        }
        return names
    }

    private func mergeTags(_ stored: [String], _ extra: [String]) -> [String] {
        var merged = stored
        var seen = Set(stored.map { $0.lowercased() })
        for name in extra where seen.insert(name.lowercased()).inserted {
            merged.append(name)
        }
        return merged
    }

    private func insertTag(_ statement: Statement, videoID: Int64, tag: TopicTag, source: String) throws {
        statement.reset()
        statement.bind(1, videoID)
        statement.bind(2, tag.key)
        statement.bind(3, tag.name)
        statement.bind(4, source)
        try statement.stepDone()
    }

    private static let listColumns = """
    v.id, v.path, v.filename, v.title, v.uploader, v.channel, v.upload_date,
    v.file_mtime, v.duration, v.file_size, v.video_id, v.webpage_url,
    COALESCE(w.status, 'unwatched'), COALESCE(w.position, 0),
    CASE WHEN f.video_id IS NULL THEN 0 ELSE 1 END, v.thumbnail_path, r.viewed_at
    """

    private static func readListRow(_ statement: Statement) -> VideoListRow {
        VideoListRow.make(
            id: statement.columnInt(0) ?? 0,
            path: statement.columnString(1) ?? "",
            filename: statement.columnString(2) ?? "",
            title: statement.columnString(3) ?? "",
            uploader: statement.columnString(4) ?? "",
            channel: statement.columnString(5) ?? "",
            uploadDate: statement.columnString(6),
            fileMTime: statement.columnDouble(7) ?? 0,
            duration: statement.columnDouble(8),
            fileSize: statement.columnInt(9) ?? 0,
            videoID: statement.columnString(10),
            webpageURL: statement.columnString(11),
            watchStatus: WatchStatus(rawValue: statement.columnString(12) ?? "") ?? .unwatched,
            watchPosition: statement.columnDouble(13) ?? 0,
            isFavorite: (statement.columnInt(14) ?? 0) != 0,
            thumbnailPath: statement.columnString(15),
            viewedAt: statement.columnDouble(16)
        )
    }
}

extension SQLiteConnection {
    func migrateLibrarySchema() throws {
        let version = try queryInt64("PRAGMA user_version")
        if version == 0 {
            try transaction {
                try exec(Self.librarySchema)
                try exec(Self.watchSchema)
                try exec(Self.tagSchema)
                try exec(Self.modelSchema)
                try exec(Self.favoriteSchema)
                try exec("PRAGMA user_version = 6")
            }
        } else if version == 1 {
            try transaction {
                try exec(Self.watchSchema)
                try exec(Self.metadataVersionColumn)
                try exec("PRAGMA user_version = 3")
            }
        } else if version == 2 {
            try transaction {
                try exec(Self.metadataVersionColumn)
                try exec("PRAGMA user_version = 3")
            }
        } else if version > 6 {
            throw StoreError(message: "This index was written by a newer version of the app.")
        }
        if try queryInt64("PRAGMA user_version") == 3 {
            try transaction {
                try exec(Self.tagSchema)
                try exec("PRAGMA user_version = 4")
            }
        }
        if try queryInt64("PRAGMA user_version") == 4 {
            try transaction {
                try exec(Self.modelSchema)
                try exec("PRAGMA user_version = 5")
            }
        }
        if try queryInt64("PRAGMA user_version") == 5 {
            try transaction {
                try exec(Self.favoriteSchema)
                try exec("PRAGMA user_version = 6")
            }
        }
        // Extra tables on a version-6 index. Older apps ignore them, so the phone
        // can still open a library this Mac has already played from.
        try exec(Self.recentSchema)
        try exec(Self.commentSchema)
        try exec(Self.thumbnailSchema)
        try exec(Self.mediaSchema)
        try exec(Self.downloadSchema)
        try exec(Self.availabilitySchema)
        try exec(Self.duplicateSchema)
        if try queryInt64("SELECT COUNT(*) FROM sqlite_master WHERE name = 'fetched_tags_fts'") == 0 {
            try transaction { try exec(Self.fetchedTagSearchSchema) }
        }
    }

    /// The search index of the tags that came from YouTube, one row per video. `videos_fts` only holds what `videos` does.
    /// The triggers keep it right whichever change adds, moves or removes tags.
    private static let fetchedTagSearchSchema = """
    CREATE VIRTUAL TABLE fetched_tags_fts USING fts5(tags, tokenize = 'unicode61 remove_diacritics 2');
    INSERT INTO fetched_tags_fts(rowid, tags)
        SELECT video_id, group_concat(display, ' ') FROM video_tag WHERE source = 'youtube' GROUP BY video_id;

    CREATE TRIGGER fetched_tags_ai AFTER INSERT ON video_tag WHEN new.source = 'youtube' BEGIN
        DELETE FROM fetched_tags_fts WHERE rowid = new.video_id;
        INSERT INTO fetched_tags_fts(rowid, tags)
            SELECT video_id, group_concat(display, ' ') FROM video_tag
            WHERE video_id = new.video_id AND source = 'youtube' GROUP BY video_id;
    END;

    CREATE TRIGGER fetched_tags_ad AFTER DELETE ON video_tag WHEN old.source = 'youtube' BEGIN
        DELETE FROM fetched_tags_fts WHERE rowid = old.video_id;
        INSERT INTO fetched_tags_fts(rowid, tags)
            SELECT video_id, group_concat(display, ' ') FROM video_tag
            WHERE video_id = old.video_id AND source = 'youtube' GROUP BY video_id;
    END;

    CREATE TRIGGER fetched_tags_au AFTER UPDATE ON video_tag WHEN 'youtube' IN (old.source, new.source) BEGIN
        DELETE FROM fetched_tags_fts WHERE rowid IN (old.video_id, new.video_id);
        INSERT INTO fetched_tags_fts(rowid, tags)
            SELECT video_id, group_concat(display, ' ') FROM video_tag
            WHERE video_id IN (old.video_id, new.video_id) AND source = 'youtube' GROUP BY video_id;
    END;
    """

    private static let tagSchema = """
    CREATE TABLE IF NOT EXISTS video_tag (
        video_id INTEGER NOT NULL,
        tag TEXT NOT NULL,
        display TEXT NOT NULL,
        source TEXT NOT NULL,
        PRIMARY KEY (video_id, tag, source)
    );
    CREATE INDEX IF NOT EXISTS idx_video_tag_tag ON video_tag(tag);

    CREATE TABLE IF NOT EXISTS tag_fetch (
        video_id INTEGER PRIMARY KEY,
        fetched_at REAL NOT NULL,
        tag_count INTEGER NOT NULL DEFAULT 0
    );
    """

    /// Records that a video's title and tags were sent. The subject names live in video_tag with source 'model'.
    private static let modelSchema = """
    CREATE TABLE IF NOT EXISTS model_assignment (
        video_id INTEGER PRIMARY KEY,
        fingerprint TEXT NOT NULL,
        assigned_at REAL NOT NULL
    );
    """

    private static let metadataVersionColumn = """
    ALTER TABLE videos ADD COLUMN metadata_version INTEGER NOT NULL DEFAULT 0;
    """

    /// Kept off `videos` so marking a favorite does not rewrite the search index.
    private static let favoriteSchema = """
    CREATE TABLE IF NOT EXISTS favorite (
        video_id INTEGER PRIMARY KEY,
        updated_at REAL
    );
    """

    /// Comments are keyed by YouTube id so a rescan can remove the file row and leave the text.
    private static let commentSchema = """
    CREATE TABLE IF NOT EXISTS comment_fetch (
        youtube_id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        channel TEXT NOT NULL,
        webpage_url TEXT NOT NULL,
        fetched_at REAL NOT NULL,
        comment_count INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS video_comment (
        youtube_id TEXT NOT NULL,
        comment_id TEXT NOT NULL,
        author TEXT NOT NULL,
        text TEXT NOT NULL,
        like_count INTEGER NOT NULL,
        published_at REAL,
        position INTEGER NOT NULL,
        PRIMARY KEY (youtube_id, comment_id)
    );
    CREATE INDEX IF NOT EXISTS idx_video_comment_order ON video_comment(youtube_id, position);
    """

    /// One row after a thumbnail download was tried. A miss stays here so YouTube is not asked on every launch.
    private static let thumbnailSchema = """
    CREATE TABLE IF NOT EXISTS thumbnail_fetch (
        video_id INTEGER PRIMARY KEY,
        fetched_at REAL NOT NULL,
        found INTEGER NOT NULL
    );
    """

    /// Streams ffprobe found in each file. The size and date say which version of the file was read.
    private static let mediaSchema = """
    CREATE TABLE IF NOT EXISTS media_info (
        video_id INTEGER PRIMARY KEY,
        file_size INTEGER NOT NULL,
        file_mtime REAL NOT NULL,
        readable INTEGER NOT NULL,
        video_codec TEXT,
        audio_codec TEXT,
        width INTEGER,
        height INTEGER
    );
    """

    /// When yt-dlp says it fetched each video. No row when the .info.json does not say.
    private static let downloadSchema = """
    CREATE TABLE IF NOT EXISTS download_time (
        video_id INTEGER PRIMARY KEY,
        downloaded_at REAL NOT NULL
    );
    """

    /// What YouTube last said about a video. Keyed by YouTube id, so copies share one answer.
    private static let availabilitySchema = """
    CREATE TABLE IF NOT EXISTS youtube_availability (
        youtube_id TEXT PRIMARY KEY,
        gone INTEGER NOT NULL,
        checked_at REAL NOT NULL
    );
    """

    /// Copies the user plans to delete. The size and date keep a mark from passing to a file that replaced the marked one.
    private static let duplicateSchema = """
    CREATE TABLE IF NOT EXISTS duplicate_mark (
        video_id INTEGER PRIMARY KEY,
        file_size INTEGER NOT NULL,
        file_mtime REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS duplicate_dismissal (
        first TEXT NOT NULL,
        second TEXT NOT NULL,
        PRIMARY KEY (first, second)
    );
    CREATE TABLE IF NOT EXISTS content_print (
        video_id INTEGER PRIMARY KEY,
        file_size INTEGER NOT NULL,
        file_mtime REAL NOT NULL,
        version INTEGER NOT NULL,
        data TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS library_setting (
        name TEXT PRIMARY KEY,
        value TEXT
    );
    """

    /// Last time a video was played. Kept off `videos` so playback does not rewrite the search index.
    private static let recentSchema = """
    CREATE TABLE IF NOT EXISTS recent_view (
        video_id INTEGER PRIMARY KEY,
        viewed_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_recent_view_at ON recent_view(viewed_at);
    """

    /// Kept off `videos` so playback updates do not rewrite the search index.
    private static let watchSchema = """
    CREATE TABLE IF NOT EXISTS watch (
        video_id INTEGER PRIMARY KEY,
        status TEXT NOT NULL DEFAULT 'unwatched',
        position REAL NOT NULL DEFAULT 0,
        updated_at REAL
    );
    """

    private static let librarySchema = """
    CREATE TABLE videos (
        id INTEGER PRIMARY KEY,
        path TEXT NOT NULL UNIQUE,
        filename TEXT NOT NULL,
        relative_directory TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL,
        ext TEXT NOT NULL DEFAULT '',
        file_size INTEGER NOT NULL DEFAULT 0,
        file_mtime REAL NOT NULL DEFAULT 0,
        info_mtime REAL NOT NULL DEFAULT 0,
        info_size INTEGER NOT NULL DEFAULT 0,
        duration REAL,
        uploader TEXT NOT NULL DEFAULT '',
        channel TEXT NOT NULL DEFAULT '',
        upload_date TEXT,
        description TEXT NOT NULL DEFAULT '',
        video_id TEXT,
        webpage_url TEXT,
        extractor TEXT,
        tags TEXT NOT NULL DEFAULT '',
        playlist TEXT NOT NULL DEFAULT '',
        view_count INTEGER,
        thumbnail_path TEXT,
        has_info_json INTEGER NOT NULL DEFAULT 0,
        metadata_version INTEGER NOT NULL DEFAULT 0,
        indexed_at REAL NOT NULL
    );

    CREATE INDEX idx_videos_mtime ON videos(file_mtime);

    CREATE VIRTUAL TABLE videos_fts USING fts5(
        filename,
        title,
        uploader,
        channel,
        description,
        tags,
        video_id,
        playlist,
        upload_date,
        content='videos',
        content_rowid='id',
        tokenize = 'unicode61 remove_diacritics 2'
    );

    CREATE TRIGGER videos_ai AFTER INSERT ON videos BEGIN
        INSERT INTO videos_fts(
            rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            new.id,
            COALESCE(new.filename, ''),
            COALESCE(new.title, ''),
            COALESCE(new.uploader, ''),
            COALESCE(new.channel, ''),
            COALESCE(new.description, ''),
            COALESCE(new.tags, ''),
            COALESCE(new.video_id, ''),
            COALESCE(new.playlist, ''),
            COALESCE(new.upload_date, '')
        );
    END;

    CREATE TRIGGER videos_ad AFTER DELETE ON videos BEGIN
        INSERT INTO videos_fts(
            videos_fts, rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            'delete',
            old.id,
            COALESCE(old.filename, ''),
            COALESCE(old.title, ''),
            COALESCE(old.uploader, ''),
            COALESCE(old.channel, ''),
            COALESCE(old.description, ''),
            COALESCE(old.tags, ''),
            COALESCE(old.video_id, ''),
            COALESCE(old.playlist, ''),
            COALESCE(old.upload_date, '')
        );
    END;

    CREATE TRIGGER videos_au AFTER UPDATE ON videos BEGIN
        INSERT INTO videos_fts(
            videos_fts, rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            'delete',
            old.id,
            COALESCE(old.filename, ''),
            COALESCE(old.title, ''),
            COALESCE(old.uploader, ''),
            COALESCE(old.channel, ''),
            COALESCE(old.description, ''),
            COALESCE(old.tags, ''),
            COALESCE(old.video_id, ''),
            COALESCE(old.playlist, ''),
            COALESCE(old.upload_date, '')
        );
        INSERT INTO videos_fts(
            rowid, filename, title, uploader, channel, description, tags, video_id, playlist, upload_date
        ) VALUES (
            new.id,
            COALESCE(new.filename, ''),
            COALESCE(new.title, ''),
            COALESCE(new.uploader, ''),
            COALESCE(new.channel, ''),
            COALESCE(new.description, ''),
            COALESCE(new.tags, ''),
            COALESCE(new.video_id, ''),
            COALESCE(new.playlist, ''),
            COALESCE(new.upload_date, '')
        );
    END;

    CREATE TABLE scan_state (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        root_path TEXT,
        finished_at REAL
    );
    INSERT INTO scan_state (id, root_path, finished_at) VALUES (1, NULL, NULL);
    """
}
