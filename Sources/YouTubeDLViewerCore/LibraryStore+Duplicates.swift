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

    /// Drops the videos a complete scan did not see. Nothing is dropped when so many are gone that a drive is
    /// probably not mounted, unless the user already agreed to at least that many.
    func removeMissing(
        seen: Set<String>,
        includesSubfolders: Bool,
        confirmed: Int
    ) throws -> (removed: Int, withheld: Int) {
        let copies = try duplicateCandidates()
        var keep = seen
        if !includesSubfolders {
            // The scan did not look in subfolders, so it can't say that those videos are gone.
            let nested = try nestedPaths()
            keep.formUnion(nested)
        }
        var missing = copies.filter { !keep.contains($0.path) }
        guard !missing.isEmpty else { return (try prune(keeping: keep), 0) }
        guard !seen.isEmpty else { return (0, missing.count) }

        let successors = Self.successors(of: missing, in: copies.filter { keep.contains($0.path) }, all: copies)
        if !includesSubfolders {
            // It may have moved into a subfolder. A scan that looks there decides.
            let undecided = missing.filter {
                successors[$0.id] == nil && ($0.watchStatus != .unwatched || $0.isFavorite)
            }
            keep.formUnion(undecided.map(\.path))
            missing.removeAll { keep.contains($0.path) }
        }
        let unexplained = missing.count { successors[$0.id] == nil && !$0.isMarked }
        guard unexplained <= max(Self.removalLimit, confirmed) else {
            return (0, unexplained)
        }
        return (try prune(keeping: keep), 0)
    }

    /// This many may go without asking. Marked videos and ones with another copy do not count.
    private static let removalLimit = 10

    private func nestedPaths() throws -> [String] {
        let statement = try connection.prepare("SELECT path FROM videos WHERE relative_directory != ''")
        var paths: [String] = []
        while try statement.step() {
            if let path = statement.columnString(0) { paths.append(path) }
        }
        return paths
    }

    /// Runs before a rescan drops the videos whose files are gone. Each one leaves its progress to the same video
    /// under its new name, or to a copy that is still there.
    func carryOverFromMissing(keeping paths: Set<String>) throws {
        let copies = try duplicateCandidates()
        let missing = copies.filter { !paths.contains($0.path) }
        let successors = Self.successors(of: missing, in: copies.filter { paths.contains($0.path) }, all: copies)
        for copy in missing {
            guard let kept = successors[copy.id] else { continue }
            try carryOver(to: kept, from: [copy.id])
        }
    }

    /// The video that takes over from each missing one: the same file under another name, then a copy with the same
    /// YouTube id, then, for a video the user marked in the duplicate review, one that only looks the same.
    private static func successors(
        of missing: [DuplicateCopy],
        in present: [DuplicateCopy],
        all copies: [DuplicateCopy]
    ) -> [Int64: Int64] {
        guard !missing.isEmpty, !present.isEmpty else { return [:] }
        struct FileStamp: Hashable {
            var size: Int64
            var modified: Double

            /// Nil for a tiny file, because two of those can match by chance.
            init?(_ copy: DuplicateCopy) {
                guard copy.fileSize >= 65_536 else { return nil }
                size = copy.fileSize
                modified = copy.fileMTime
            }
        }
        var byStamp: [FileStamp: [DuplicateCopy]] = [:]
        var byYouTubeID: [String: [DuplicateCopy]] = [:]
        for copy in present {
            if let stamp = FileStamp(copy) { byStamp[stamp, default: []].append(copy) }
            if !copy.youtubeID.isEmpty { byYouTubeID[copy.youtubeID, default: []].append(copy) }
        }
        let groups = missing.contains(where: \.isMarked) ? DuplicateFinder.groups(copies) : []
        let presentIDs = Set(present.map(\.id))
        var result: [Int64: Int64] = [:]
        for copy in missing {
            var candidates = FileStamp(copy).flatMap { byStamp[$0] } ?? []
            if candidates.isEmpty { candidates = byYouTubeID[copy.youtubeID] ?? [] }
            if candidates.isEmpty, copy.isMarked {
                candidates = DuplicateFinder.related(to: copy.id, in: groups).filter { presentIDs.contains($0.id) }
            }
            result[copy.id] = (candidates.first { !$0.isMarked } ?? candidates.first)?.id
        }
        return result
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
