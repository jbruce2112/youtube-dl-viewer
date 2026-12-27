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
        confirmed: Int
    ) throws -> (removed: Int, withheld: Int) {
        let copies = try duplicateCandidates()
        let missing = copies.filter { !seen.contains($0.path) }
        guard !missing.isEmpty else { return (try prune(keeping: seen), 0) }
        guard !seen.isEmpty else { return (0, missing.count) }

        let successors = try successors(of: missing, in: copies.filter { seen.contains($0.path) }, all: copies)
        let unexplained = missing.count { successors[$0.id] == nil && !$0.isMarked }
        guard unexplained <= max(Self.removalLimit, confirmed) else {
            return (0, unexplained)
        }
        return (try prune(keeping: seen), 0)
    }

    /// This many may go without asking. Marked videos and ones with another copy do not count.
    private static let removalLimit = 10

    /// Runs before a rescan drops the videos whose files are gone. Each one leaves its progress, and what was
    /// downloaded for it, to the same video under its new name, or to a copy that is still there.
    func carryOverFromMissing(keeping paths: Set<String>) throws {
        let copies = try duplicateCandidates()
        let missing = copies.filter { !paths.contains($0.path) }
        let successors = try successors(of: missing, in: copies.filter { paths.contains($0.path) }, all: copies)
        for copy in missing {
            guard let kept = successors[copy.id] else { continue }
            try carryOver(to: kept, from: [copy.id])
            if let successor = copies.first(where: { $0.id == kept }), Self.isSameVideo(copy, successor) {
                try moveDismissals(from: copy.dismissalKey, to: successor.dismissalKey)
                try carryOverDownloads(to: kept, from: copy)
            }
        }
    }

    /// The same YouTube video, or the same file when a name no longer says which video it is.
    private static func isSameVideo(_ lhs: DuplicateCopy, _ rhs: DuplicateCopy) -> Bool {
        if !lhs.youtubeID.isEmpty, !rhs.youtubeID.isEmpty { return lhs.youtubeID == rhs.youtubeID }
        return lhs.fileSize == rhs.fileSize && lhs.fileMTime == rhs.fileMTime
    }

    /// Moves the YouTube tags, the subjects, and the stored thumbnail to a video that has none of its own.
    /// YouTube may no longer have them.
    private func carryOverDownloads(to keepID: Int64, from old: DuplicateCopy) throws {
        try connection.transaction {
            // An empty answer counts as none, because the video may have been removed before it was asked again.
            let tagged = "SELECT COALESCE((SELECT tag_count FROM tag_fetch WHERE video_id = ?), -1)"
            if try number(tagged, old.id) > number(tagged, keepID) {
                try moveRows(of: "tag_fetch", source: "youtube", from: old.id, to: keepID)
            }
            let grouped = "SELECT COUNT(*) FROM model_assignment WHERE video_id = ?"
            if try number(grouped, old.id) > number(grouped, keepID) {
                try moveRows(of: "model_assignment", source: "model", from: old.id, to: keepID)
            }
            try carryOverThumbnail(to: keepID, from: old)
        }
    }

    private func number(_ sql: String, _ id: Int64) throws -> Int64 {
        let statement = try connection.prepare(sql)
        statement.bind(1, id)
        return try statement.step() ? statement.columnInt(0) ?? 0 : 0
    }

    private func moveRows(of table: String, source: String, from old: Int64, to new: Int64) throws {
        let clear = try connection.prepare("DELETE FROM video_tag WHERE video_id = ? AND source = ?")
        clear.bind(1, new)
        clear.bind(2, source)
        try clear.stepDone()
        let tags = try connection.prepare("UPDATE video_tag SET video_id = ? WHERE video_id = ? AND source = ?")
        tags.bind(1, new)
        tags.bind(2, old)
        tags.bind(3, source)
        try tags.stepDone()
        let record = try connection.prepare("UPDATE OR REPLACE \(table) SET video_id = ? WHERE video_id = ?")
        record.bind(1, new)
        record.bind(2, old)
        try record.stepDone()
    }

    /// The server names a stored image after the video's id, and a later video can be given the old id.
    /// So the file is renamed along with the row.
    private func carryOverThumbnail(to keepID: Int64, from old: DuplicateCopy) throws {
        let current = try thumbnailPath(of: keepID)
        let stored = try thumbnailPath(of: old.id)
        let name = (stored as NSString).lastPathComponent
        let isFrame = name == FrameSnapshot.fileName(videoID: old.id)
        let isDownload = name.hasPrefix("\(old.id).")
        let currentIsFrame = (current as NSString).lastPathComponent == FrameSnapshot.fileName(videoID: keepID)
        if isFrame || isDownload, ThumbnailFile.keepsDownloadedPath(stored, videoPath: old.path) {
            guard current.isEmpty || (currentIsFrame && isDownload) else { return }
            let source = URL(fileURLWithPath: stored)
            let destination = source.deletingLastPathComponent().appendingPathComponent(
                isFrame ? FrameSnapshot.fileName(videoID: keepID) : "\(keepID).\(source.pathExtension)"
            )
            let files = FileManager.default
            guard files.fileExists(atPath: source.path) else { return }
            // A full or read-only disk costs a picture. It does not stop the rescan.
            if files.fileExists(atPath: destination.path) { try? files.removeItem(at: destination) }
            guard (try? files.moveItem(at: source, to: destination)) != nil else { return }
            let update = try connection.prepare("UPDATE videos SET thumbnail_path = ? WHERE id IN (?, ?)")
            update.bind(1, LibraryPath.normalize(destination.path))
            update.bind(2, keepID)
            update.bind(3, old.id)
            try update.stepDone()
        } else if !stored.isEmpty || !current.isEmpty {
            return
        }
        let record = try connection.prepare("UPDATE OR REPLACE thumbnail_fetch SET video_id = ? WHERE video_id = ?")
        record.bind(1, keepID)
        record.bind(2, old.id)
        try record.stepDone()
    }

    private func thumbnailPath(of id: Int64) throws -> String {
        let statement = try connection.prepare("SELECT trim(COALESCE(thumbnail_path, '')) FROM videos WHERE id = ?")
        statement.bind(1, id)
        return try statement.step() ? statement.columnString(0) ?? "" : ""
    }

    /// The video that takes over from each missing one: the same file under another name, then a copy with the same
    /// YouTube id, then, for a video the user marked in the duplicate review, one that only looks the same.
    private func successors(
        of missing: [DuplicateCopy],
        in present: [DuplicateCopy],
        all copies: [DuplicateCopy]
    ) throws -> [Int64: Int64] {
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
        let groups = try missing.contains(where: \.isMarked) ? duplicateGroups(copies) : []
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

    func duplicateGroups(_ copies: [DuplicateCopy]) throws -> [DuplicateGroup] {
        let dismissed = try dismissedPairs()
        let prints = try contentPrints(DuplicateFinder.worthComparing(copies, dismissed: dismissed))
        return DuplicateFinder.groups(copies, evidence: DuplicateEvidence(prints: prints, dismissed: dismissed))
    }

    func duplicateReport() throws -> DuplicateReport {
        let copies = try duplicateCandidates()
        return DuplicateReport(
            groups: try duplicateGroups(copies),
            dismissed: DuplicateFinder.dismissedGroups(copies, pairs: try dismissedPairs())
        )
    }

    /// Likely matches whose picture and sound are not recorded yet.
    func contentPrintQueue() throws -> [DuplicateCopy] {
        let copies = try duplicateCandidates()
        let wanted = DuplicateFinder.worthComparing(copies, dismissed: try dismissedPairs())
        guard !wanted.isEmpty else { return [] }
        let statement = try connection.prepare(
            """
            SELECT p.video_id FROM content_print p
            JOIN videos v ON v.id = p.video_id AND v.file_size = p.file_size AND v.file_mtime = p.file_mtime
            WHERE p.version = ?
            """
        )
        statement.bind(1, Int64(ContentPrint.version))
        var recorded: Set<Int64> = []
        while try statement.step() {
            if let id = statement.columnInt(0) { recorded.insert(id) }
        }
        return copies.filter { wanted.contains($0.id) && !recorded.contains($0.id) }
    }

    /// The size and date say which version of the file was compared.
    func saveContentPrint(_ print: ContentPrint, for copy: DuplicateCopy) throws {
        let statement = try connection.prepare(
            """
            INSERT OR REPLACE INTO content_print (video_id, file_size, file_mtime, version, data)
            SELECT id, ?, ?, ?, ? FROM videos WHERE id = ?
            """
        )
        statement.bind(1, copy.fileSize)
        statement.bind(2, copy.fileMTime)
        statement.bind(3, Int64(ContentPrint.version))
        statement.bind(4, String(decoding: try JSONEncoder().encode(print), as: UTF8.self))
        statement.bind(5, copy.id)
        try statement.stepDone()
    }

    private func contentPrints(_ ids: Set<Int64>) throws -> [Int64: ContentPrint] {
        let statement = try connection.prepare(
            """
            SELECT p.data FROM content_print p
            JOIN videos v ON v.id = p.video_id AND v.file_size = p.file_size AND v.file_mtime = p.file_mtime
            WHERE p.video_id = ? AND p.version = ?
            """
        )
        var prints: [Int64: ContentPrint] = [:]
        for id in ids {
            statement.reset()
            statement.bind(1, id)
            statement.bind(2, Int64(ContentPrint.version))
            guard try statement.step(), let text = statement.columnString(0) else { continue }
            prints[id] = try? JSONDecoder().decode(ContentPrint.self, from: Data(text.utf8))
        }
        return prints
    }

    private func dismissedPairs() throws -> Set<DuplicatePair> {
        let statement = try connection.prepare("SELECT first, second FROM duplicate_dismissal")
        var pairs: Set<DuplicatePair> = []
        while try statement.step() {
            pairs.insert(DuplicatePair(statement.columnString(0) ?? "", statement.columnString(1) ?? ""))
        }
        return pairs
    }

    /// Remembers that videos are different, or forgets it. A video that is no longer compared with any other loses
    /// its mark, because the list no longer shows it.
    func setDismissed(_ ids: [Int64], from others: [Int64], dismissed: Bool) throws {
        let copies = Dictionary(uniqueKeysWithValues: try duplicateCandidates().map { ($0.id, $0) })
        let statement = try connection.prepare(
            dismissed
                ? "INSERT OR IGNORE INTO duplicate_dismissal (first, second) VALUES (?, ?)"
                : "DELETE FROM duplicate_dismissal WHERE first = ? AND second = ?"
        )
        try connection.transaction {
            for lhs in ids.compactMap({ copies[$0] }) {
                for rhs in others.compactMap({ copies[$0] }) where lhs.dismissalKey != rhs.dismissalKey {
                    let pair = DuplicatePair(lhs, rhs)
                    statement.reset()
                    statement.bind(1, pair.first)
                    statement.bind(2, pair.second)
                    try statement.stepDone()
                }
            }
        }
        guard dismissed else { return }
        let listed = Set(try duplicateGroups(Array(copies.values)).flatMap(\.copies).map(\.id))
        try setDuplicateMarks((ids + others).filter { !listed.contains($0) }, marked: false)
    }

    private func moveDismissals(from old: String, to new: String) throws {
        guard old != new else { return }
        for pair in try dismissedPairs() where pair.first == old || pair.second == old {
            let other = pair.first == old ? pair.second : pair.first
            guard other != new else { continue }
            let moved = DuplicatePair(new, other)
            let statement = try connection.prepare(
                "INSERT OR IGNORE INTO duplicate_dismissal (first, second) VALUES (?, ?)"
            )
            statement.bind(1, moved.first)
            statement.bind(2, moved.second)
            try statement.stepDone()
        }
    }

    /// A later video can be given the id of one that is gone. A YouTube id stays, in case the video comes back.
    func dropOrphanDismissals() throws {
        try connection.exec(
            """
            DELETE FROM duplicate_dismissal
            WHERE (first LIKE 'file:%' AND CAST(substr(first, 6) AS INTEGER) NOT IN (SELECT id FROM videos))
               OR (second LIKE 'file:%' AND CAST(substr(second, 6) AS INTEGER) NOT IN (SELECT id FROM videos))
            """
        )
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
