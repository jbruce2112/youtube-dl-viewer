import Foundation

extension LibraryStore {
    /// Every video, with what the server knows about its file.
    func duplicateCandidates() throws -> [DuplicateCopy] {
        let statement = try connection.prepare(
            """
            SELECT v.id, v.path, v.title, v.channel, v.uploader, trim(COALESCE(v.video_id, '')), v.upload_date,
                   v.duration, v.file_size, v.file_mtime,
                   m.readable, m.video_codec, m.audio_codec, m.width, m.height, a.gone,
                   v.has_info_json, trim(COALESCE(v.thumbnail_path, '')) != '',
                   COALESCE(w.status, 'unwatched'), COALESCE(w.position, 0), f.video_id IS NOT NULL,
                   d.video_id IS NOT NULL
            FROM videos v
            LEFT JOIN watch w ON w.video_id = v.id
            LEFT JOIN favorite f ON f.video_id = v.id
            LEFT JOIN media_info m ON m.video_id = v.id
                AND m.file_size = v.file_size AND m.file_mtime = v.file_mtime
            LEFT JOIN duplicate_mark d ON d.video_id = v.id
                AND d.file_size = v.file_size AND d.file_mtime = v.file_mtime
            LEFT JOIN youtube_availability a ON a.youtube_id = trim(v.video_id)
            ORDER BY v.id
            """
        )
        var copies: [DuplicateCopy] = []
        while try statement.step() {
            copies.append(
                DuplicateCopy(
                    id: statement.columnInt(0) ?? 0,
                    path: statement.columnString(1) ?? "",
                    title: statement.columnString(2) ?? "",
                    channel: Metadata.preferredChannel(
                        channel: statement.columnString(3) ?? "",
                        uploader: statement.columnString(4) ?? ""
                    ),
                    youtubeID: statement.columnString(5) ?? "",
                    uploadDate: statement.columnString(6),
                    duration: statement.columnDouble(7),
                    fileSize: statement.columnInt(8) ?? 0,
                    fileMTime: statement.columnDouble(9) ?? 0,
                    readable: statement.columnInt(10).map { $0 != 0 },
                    videoCodec: statement.columnString(11),
                    audioCodec: statement.columnString(12),
                    width: statement.columnInt(13).map(Int.init),
                    height: statement.columnInt(14).map(Int.init),
                    goneFromYouTube: statement.columnInt(15).map { $0 != 0 },
                    hasInfoJSON: statement.columnInt(16) == 1,
                    hasThumbnail: statement.columnInt(17) == 1,
                    watchStatus: WatchStatus(rawValue: statement.columnString(18) ?? "") ?? .unwatched,
                    watchPosition: statement.columnDouble(19) ?? 0,
                    isFavorite: statement.columnInt(20) == 1,
                    isMarked: statement.columnInt(21) == 1
                )
            )
        }
        return copies
    }

    /// Gives the kept copy the furthest watch progress, the favorite, and the last viewing of the others.
    func carryOver(to keepID: Int64, from ids: [Int64]) throws {
        func rank(_ progress: (status: WatchStatus, position: Double)) -> (Int, Double) {
            switch progress.status {
            case .unwatched: (0, 0)
            case .inProgress: (1, progress.position)
            case .watched: (2, 0)
            }
        }
        let watch = try connection.prepare("SELECT status, position FROM watch WHERE video_id = ?")
        func progress(_ id: Int64) throws -> (status: WatchStatus, position: Double) {
            watch.reset()
            watch.bind(1, id)
            guard try watch.step() else { return (.unwatched, 0) }
            return (WatchStatus(rawValue: watch.columnString(0) ?? "") ?? .unwatched, watch.columnDouble(1) ?? 0)
        }
        let views = try connection.prepare(
            """
            INSERT INTO recent_view (video_id, viewed_at)
            SELECT ?, viewed_at FROM recent_view WHERE video_id = ?
            ON CONFLICT(video_id) DO UPDATE SET viewed_at = MAX(viewed_at, excluded.viewed_at)
            """
        )
        let favorite = try connection.prepare("SELECT 1 FROM favorite WHERE video_id = ?")
        func isFavorite(_ id: Int64) throws -> Bool {
            favorite.reset()
            favorite.bind(1, id)
            return try favorite.step()
        }
        try connection.transaction {
            let current = try progress(keepID)
            var best = current
            for id in ids {
                let other = try progress(id)
                if rank(other) > rank(best) { best = other }
                views.reset()
                views.bind(1, keepID)
                views.bind(2, id)
                try views.stepDone()
            }
            if rank(best) > rank(current) {
                try setWatch(
                    videoID: keepID,
                    progress: WatchProgress(status: best.status, position: best.position, updatedAt: Date())
                )
            }
            if try !isFavorite(keepID), try ids.contains(where: isFavorite) {
                try setFavorite(videoID: keepID, isFavorite: true)
            }
        }
    }

    /// Runs before a rescan drops the videos whose files are gone. A marked one leaves its progress to a copy that is still there.
    func carryOverFromDeletedCopies(keeping paths: Set<String>) throws {
        let copies = try duplicateCandidates()
        let deleted = copies.filter { $0.isMarked && !paths.contains($0.path) }
        guard !deleted.isEmpty else { return }
        let groups = DuplicateFinder.groups(copies)
        for copy in deleted {
            let present = DuplicateFinder.related(to: copy.id, in: groups).filter { paths.contains($0.path) }
            guard let kept = present.first(where: { !$0.isMarked }) ?? present.first else { continue }
            try carryOver(to: kept.id, from: [copy.id])
        }
    }

    func setDuplicateMarks(_ ids: [Int64], marked: Bool) throws {
        let statement = try connection.prepare(
            marked
                ? """
                INSERT OR REPLACE INTO duplicate_mark (video_id, file_size, file_mtime)
                SELECT id, file_size, file_mtime FROM videos WHERE id = ?
                """
                : "DELETE FROM duplicate_mark WHERE video_id = ?"
        )
        try connection.transaction {
            for id in ids {
                statement.reset()
                statement.bind(1, id)
                try statement.stepDone()
            }
        }
    }

    /// The archive folder on the machine that holds it, which the server can't see from inside a container.
    func archiveFolder() throws -> String? {
        let statement = try connection.prepare("SELECT value FROM library_setting WHERE name = 'archive_folder'")
        return try statement.step() ? statement.columnString(0) : nil
    }

    func setArchiveFolder(_ folder: String?) throws {
        let statement = try connection.prepare(
            "INSERT OR REPLACE INTO library_setting (name, value) VALUES ('archive_folder', ?)"
        )
        statement.bind(1, folder)
        try statement.stepDone()
    }
}
