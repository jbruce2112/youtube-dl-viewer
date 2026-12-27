import Foundation

extension LibraryStore {
    /// Files that have not been read, or that changed since they were.
    func mediaProbeQueue() throws -> [MediaProbeTarget] {
        let statement = try connection.prepare(
            """
            SELECT v.id, v.path, v.file_size, v.file_mtime
            FROM videos v
            LEFT JOIN media_info m ON m.video_id = v.id
                AND m.file_size = v.file_size AND m.file_mtime = v.file_mtime
            WHERE m.video_id IS NULL
            ORDER BY v.id
            """
        )
        var targets: [MediaProbeTarget] = []
        while try statement.step() {
            targets.append(
                MediaProbeTarget(
                    id: statement.columnInt(0) ?? 0,
                    path: statement.columnString(1) ?? "",
                    fileSize: statement.columnInt(2) ?? 0,
                    fileMTime: statement.columnDouble(3) ?? 0
                )
            )
        }
        return targets
    }

    /// Nil records a file that could not be read. It is not read again until it changes or the server restarts.
    func saveMediaInfo(_ info: MediaInfo?, for target: MediaProbeTarget) throws {
        let statement = try connection.prepare(
            """
            INSERT OR REPLACE INTO media_info
                (video_id, file_size, file_mtime, readable, video_codec, audio_codec, width, height)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """
        )
        statement.bind(1, target.id)
        statement.bind(2, target.fileSize)
        statement.bind(3, target.fileMTime)
        statement.bind(4, info == nil ? Int64(0) : Int64(1))
        statement.bind(5, info?.videoCodec)
        statement.bind(6, info?.audioCodec)
        statement.bind(7, info?.width.map(Int64.init))
        statement.bind(8, info?.height.map(Int64.init))
        try statement.stepDone()
    }

    /// Files whose current version has sound and no picture.
    func soundOnlyVideos() throws -> [Int64] {
        let statement = try connection.prepare(
            "SELECT v.id FROM videos v WHERE \(Self.isSoundOnly) ORDER BY v.id"
        )
        var ids: [Int64] = []
        while try statement.step() {
            ids.append(statement.columnInt(0) ?? 0)
        }
        return ids
    }

    /// True for a row of `videos v` that ffprobe found sound and no picture in. Matches `MediaInfo.isSoundOnly`.
    static let isSoundOnly = """
        EXISTS (
            SELECT 1 FROM media_info m
            WHERE m.video_id = v.id AND m.file_size = v.file_size AND m.file_mtime = v.file_mtime
              AND m.readable = 1 AND m.video_codec IS NULL AND m.audio_codec IS NOT NULL
        )
        """

    func forgetUnreadableMedia() throws {
        try connection.exec("DELETE FROM media_info WHERE readable = 0")
    }

    /// One target for each YouTube id that has not been checked in the last 30 days. Never checked comes first.
    func availabilityQueue(now: Date = Date()) throws -> [TagFetchTarget] {
        let statement = try connection.prepare(
            """
            SELECT MIN(v.id), trim(v.video_id), MAX(COALESCE(v.webpage_url, ''))
            FROM videos v
            LEFT JOIN youtube_availability a ON a.youtube_id = trim(v.video_id)
            WHERE trim(COALESCE(v.video_id, '')) != ''
              AND (a.checked_at IS NULL OR a.checked_at < ?)
            GROUP BY trim(v.video_id)
            ORDER BY a.checked_at, MIN(v.id)
            """
        )
        statement.bind(1, now.timeIntervalSince1970 - Self.availabilityPeriod)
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

    func saveAvailability(youtubeID: String, gone: Bool, at now: Date = Date()) throws {
        let id = youtubeID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw StoreError(message: "That video has no YouTube id.") }
        let statement = try connection.prepare(
            "INSERT OR REPLACE INTO youtube_availability (youtube_id, gone, checked_at) VALUES (?, ?, ?)"
        )
        statement.bind(1, id)
        statement.bind(2, gone ? Int64(1) : Int64(0))
        statement.bind(3, now.timeIntervalSince1970)
        try statement.stepDone()
    }

    /// Everything the catalog knows for the status view. Disk space and the state of the reader come from the server.
    func stats(now: Date = Date()) throws -> LibraryStats {
        var stats = LibraryStats()
        var soundOnlyWithoutThumbnail = 0
        stats.lastScan = try scanInfo().finishedAt
        let statement = try connection.prepare(
            """
            SELECT v.id, v.path, v.title, v.channel, v.uploader, v.file_size, v.file_mtime, v.info_mtime,
                   v.duration, trim(COALESCE(v.video_id, '')), trim(COALESCE(v.thumbnail_path, '')),
                   COALESCE(w.status, 'unwatched'), COALESCE(w.position, 0),
                   m.readable, m.video_codec, m.audio_codec, m.width, m.height,
                   c.comment_count, a.gone,
                   EXISTS (SELECT 1 FROM video_tag t WHERE t.video_id = v.id AND t.source IN ('youtube', 'indexed')),
                   EXISTS (SELECT 1 FROM video_tag t WHERE t.video_id = v.id AND t.source = 'model')
            FROM videos v
            LEFT JOIN watch w ON w.video_id = v.id
            LEFT JOIN media_info m ON m.video_id = v.id
                AND m.file_size = v.file_size AND m.file_mtime = v.file_mtime
            LEFT JOIN comment_fetch c ON c.youtube_id = trim(v.video_id)
            LEFT JOIN youtube_availability a ON a.youtube_id = trim(v.video_id)
            ORDER BY v.title, v.id
            """
        )
        var videoCodecs = ShareTally()
        var audioCodecs = ShareTally()
        var resolutions = ShareTally()
        var channels = ShareTally()
        var copies: [String: [(item: LibraryStats.Item, bytes: Int64)]] = [:]
        var added: [String: Int] = [:]

        while try statement.step() {
            let item = LibraryStats.Item(id: statement.columnInt(0) ?? 0, title: statement.columnString(2) ?? "")
            let path = statement.columnString(1) ?? ""
            let bytes = statement.columnInt(5) ?? 0
            stats.videos += 1
            stats.bytes += bytes

            let channel = [statement.columnString(3), statement.columnString(4)]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
            channels.add(channel ?? "Unknown channel", bytes: bytes)

            let infoTime = statement.columnDouble(7) ?? 0
            added[LibraryStats.month(of: infoTime > 0 ? infoTime : statement.columnDouble(6) ?? 0), default: 0] += 1

            let length = statement.columnDouble(8).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            stats.totalSeconds += length ?? 0
            if length == nil { stats.unknownLengths += 1 }
            switch WatchStatus(rawValue: statement.columnString(11) ?? "") ?? .unwatched {
            case .watched:
                stats.watchedVideos += 1
                stats.watchedSeconds += length ?? 0
            case .inProgress:
                stats.inProgressVideos += 1
                // Without a length the total does not include this video, so the watched part leaves it out too.
                stats.watchedSeconds += min(max(statement.columnDouble(12) ?? 0, 0), length ?? 0)
            case .unwatched:
                break
            }

            var isSoundOnly = false
            switch statement.columnInt(13) {
            case nil:
                stats.mediaPending += 1
            case 0:
                stats.unreadable.append(item)
            default:
                let videoCodec = statement.columnString(14)
                videoCodecs.add(MediaProbe.videoLabel(videoCodec), bytes: bytes)
                let audioCodec = statement.columnString(15)
                audioCodecs.add(MediaProbe.audioLabel(audioCodec), bytes: bytes)
                isSoundOnly = MediaInfo(videoCodec: videoCodec, audioCodec: audioCodec).isSoundOnly
                if videoCodec != nil {
                    let label = MediaProbe.resolutionLabel(
                        width: statement.columnInt(16).map(Int.init),
                        height: statement.columnInt(17).map(Int.init)
                    )
                    resolutions.add(label, bytes: bytes)
                }
            }

            if let count = statement.columnInt(18) {
                stats.commentsChecked += 1
                if count > 0 { stats.withComments += 1 }
            }
            if let gone = statement.columnInt(19) {
                stats.availabilityChecked += 1
                if gone != 0 { stats.gone.append(item) }
            }
            if statement.columnInt(20) == 1 { stats.withTags += 1 }
            if statement.columnInt(21) == 1 { stats.withSubjects += 1 }

            let thumbnail = statement.columnString(10) ?? ""
            if thumbnail.isEmpty, isSoundOnly {
                soundOnlyWithoutThumbnail += 1
            } else if thumbnail.isEmpty {
                stats.missingThumbnails += 1
            } else if !ThumbnailFile.keepsDownloadedPath(thumbnail, videoPath: path) {
                stats.sidecarThumbnails += 1
            } else if (thumbnail as NSString).lastPathComponent == FrameSnapshot.fileName(videoID: item.id) {
                stats.serverThumbnails += 1
            } else {
                stats.downloadedThumbnails += 1
            }

            let youtubeID = statement.columnString(9) ?? ""
            if !youtubeID.isEmpty {
                stats.withYouTubeID += 1
                copies[youtubeID, default: []].append((item, bytes))
            }
        }

        stats.soundOnlyWithoutThumbnail = soundOnlyWithoutThumbnail
        stats.videoCodecs = videoCodecs.byVideos
        stats.audioCodecs = audioCodecs.byVideos
        let order = MediaProbe.resolutionSteps.map { "\($0)p" } + ["Below 144p", "Unknown"]
        stats.resolutions = resolutions.shares {
            (order.firstIndex(of: $0.name) ?? order.count) < (order.firstIndex(of: $1.name) ?? order.count)
        }
        stats.channelCount = channels.count
        stats.channels = Array(channels.bySize.prefix(LibraryStats.largestChannelCount))
        stats.duplicates = copies.compactMap { id, files in
            guard files.count > 1 else { return nil }
            let total = files.reduce(Int64(0)) { $0 + $1.bytes }
            return LibraryStats.Duplicate(
                youtubeID: id,
                copies: files.map(\.item),
                extraBytes: total - (files.map(\.bytes).max() ?? 0)
            )
        }.sorted { $0.extraBytes == $1.extraBytes ? $0.youtubeID < $1.youtubeID : $0.extraBytes > $1.extraBytes }
        stats.duplicateFiles = stats.duplicates.reduce(0) { $0 + $1.copies.count - 1 }
        stats.duplicateBytes = stats.duplicates.reduce(0) { $0 + $1.extraBytes }
        stats.addedByMonth = LibraryStats.months(endingAt: now).map {
            LibraryStats.Month(month: $0, videos: added[$0] ?? 0)
        }
        return stats
    }
}
