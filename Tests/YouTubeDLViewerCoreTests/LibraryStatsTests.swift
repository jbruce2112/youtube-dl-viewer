import XCTest
@testable import YouTubeDLViewerCore

final class LibraryStatsTests: XCTestCase {
    private func file(
        _ name: String,
        size: Int64,
        modified: TimeInterval,
        info: TimeInterval = 0,
        duration: Double? = nil,
        channel: String = "",
        uploader: String = "",
        youtubeID: String? = nil,
        tags: [String] = [],
        thumbnail: String? = nil
    ) -> IndexedFile {
        IndexedFile(
            path: "/videos/\(name)", filename: name, relativeDirectory: "", title: name, ext: "mkv",
            fileSize: size, fileMTime: modified, infoMTime: info, infoSize: 0, duration: duration,
            uploader: uploader, channel: channel, uploadDate: nil, videoDescription: "", videoID: youtubeID,
            webpageURL: nil, extractor: nil, tags: tags, playlist: "", viewCount: nil,
            thumbnailPath: thumbnail, hasInfoJSON: false, metadataVersion: ContainerTags.metadataVersion
        )
    }

    private func store() throws -> (LibraryStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-stats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (try LibraryStore(path: root.appendingPathComponent("index.sqlite").path), root)
    }

    func testFiguresForASmallLibrary() async throws {
        let (store, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        let december: TimeInterval = 1_797_000_000 // 2026-12-11
        let november: TimeInterval = 1_794_500_000 // 2026-11-12
        try await store.upsert([
            file("a", size: 100, modified: december, duration: 600, channel: "One", youtubeID: "aaaaaaaaaaa",
                 tags: ["Space"], thumbnail: "/videos/a.jpg"),
            file("b", size: 300, modified: november, duration: 1_000, uploader: "One", youtubeID: "aaaaaaaaaaa"),
            file("c", size: 50, modified: 0, info: december, duration: 400, channel: "Two", youtubeID: "ccccccccccc"),
            file("d", size: 10, modified: 1_000_000_000),
        ])
        try await store.refreshLocalTags()
        func id(_ name: String) async throws -> Int64 {
            let found = try await store.videoID(forPath: "/videos/\(name)")
            return try XCTUnwrap(found)
        }
        let (a, b, c, d) = (try await id("a"), try await id("b"), try await id("c"), try await id("d"))
        try await store.setWatch(videoID: a, progress: WatchRules.markWatched())
        try await store.setWatch(videoID: b, progress: WatchProgress(status: .inProgress, position: 200, updatedAt: nil))
        try await store.setWatch(videoID: d, progress: WatchProgress(status: .inProgress, position: 90, updatedAt: nil))
        try await store.assignFetchedThumbnail(videoID: b, path: "/data/thumbnails/x/\(b).webp")
        _ = try await store.recordThumbnailMiss(videoID: c)
        _ = try await store.assignFrameSnapshot(videoID: c, path: "/data/thumbnails/x/\(c)-frame.jpg")
        try await store.saveComments(
            youtubeID: "aaaaaaaaaaa", title: "a", channel: "One", webpageURL: "",
            comments: [SavedComment(id: "1", author: "A", text: "Hi", likeCount: 0, publishedAt: nil)]
        )
        try await store.saveComments(youtubeID: "ccccccccccc", title: "c", channel: "Two", webpageURL: "", comments: [])
        try await store.saveAvailability(youtubeID: "ccccccccccc", gone: true)
        for target in try await store.mediaProbeQueue() {
            if target.id == c { continue }
            let info = MediaInfo(videoCodec: "av1", audioCodec: "opus", width: 1920, height: 1080)
            try await store.saveMediaInfo(target.id == d ? nil : info, for: target)
        }

        let stats = try await store.stats(now: Date(timeIntervalSince1970: december))
        XCTAssertEqual(stats.videos, 4)
        XCTAssertEqual(stats.bytes, 460)
        XCTAssertEqual(stats.totalSeconds, 2_000)
        XCTAssertEqual(stats.unknownLengths, 1)
        XCTAssertEqual(stats.watchedSeconds, 800, "A position in a video of unknown length is left out.")
        XCTAssertEqual(stats.watchedVideos, 1)
        XCTAssertEqual(stats.inProgressVideos, 2)
        XCTAssertEqual(stats.videoCodecs, [.init(name: "AV1", videos: 2, bytes: 400)])
        XCTAssertEqual(stats.audioCodecs, [.init(name: "Opus", videos: 2, bytes: 400)])
        XCTAssertEqual(stats.resolutions, [.init(name: "1080p", videos: 2, bytes: 400)])
        XCTAssertEqual(stats.mediaPending, 1)
        XCTAssertEqual(stats.unreadable.map(\.id), [d])
        XCTAssertEqual(stats.channels.map(\.name), ["One", "Two", "Unknown channel"])
        XCTAssertEqual(stats.channels.first?.videos, 2)
        XCTAssertEqual(stats.withComments, 2, "Copies of one video share its comments.")
        XCTAssertEqual(stats.commentsChecked, 3)
        XCTAssertEqual(stats.withTags, 1)
        XCTAssertEqual(stats.withSubjects, 0)
        XCTAssertEqual(stats.sidecarThumbnails, 1)
        XCTAssertEqual(stats.downloadedThumbnails, 1)
        XCTAssertEqual(stats.serverThumbnails, 1)
        XCTAssertEqual(stats.missingThumbnails, 1)
        XCTAssertEqual(stats.duplicates.map(\.youtubeID), ["aaaaaaaaaaa"])
        XCTAssertEqual(stats.duplicateFiles, 1)
        XCTAssertEqual(stats.duplicateBytes, 100, "The largest copy is not extra.")
        XCTAssertEqual(stats.gone.map(\.id), [c])
        XCTAssertEqual(stats.withYouTubeID, 3)
        XCTAssertEqual(stats.availabilityChecked, 1)
        XCTAssertEqual(stats.addedByMonth.count, 24)
        XCTAssertEqual(stats.addedByMonth.last, .init(month: "2026-12", videos: 2))
        XCTAssertEqual(stats.addedByMonth.dropLast().last, .init(month: "2026-11", videos: 1))
        XCTAssertEqual(stats.addedByMonth.first?.month, "2025-01")

        let again = try IndexJSON.value(LibraryStats.self, from: IndexJSON.data(stats))
        XCTAssertEqual(again, stats)
    }

    func testAChangedFileIsReadAgainAndTheSchemaVersionStays() async throws {
        let (store, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.upsert([file("a", size: 1, modified: 5), file("b", size: 1, modified: 5)])
        for target in try await store.mediaProbeQueue() {
            try await store.saveMediaInfo(target.path.hasSuffix("a") ? MediaInfo(videoCodec: "vp9") : nil, for: target)
        }
        let done = try await store.mediaProbeQueue()
        XCTAssertTrue(done.isEmpty)
        try await store.upsert([file("a", size: 2, modified: 6)])
        let changed = try await store.mediaProbeQueue()
        XCTAssertEqual(changed.map(\.path), ["/videos/a"])
        let stale = try await store.stats()
        XCTAssertEqual(stale.mediaPending, 1)
        XCTAssertTrue(stale.videoCodecs.isEmpty)
        try await store.forgetUnreadableMedia()
        let retried = try await store.mediaProbeQueue()
        XCTAssertEqual(retried.count, 2)
        _ = try await store.prune(keeping: [])
        await store.close()
        let check = try SQLiteConnection(path: root.appendingPathComponent("index.sqlite").path)
        XCTAssertEqual(try check.queryInt64("PRAGMA user_version"), 6)
        XCTAssertEqual(try check.queryInt64("SELECT COUNT(*) FROM media_info"), 0)
        check.close()
    }

    func testDetailsSayTheResolutionAndCodecOfTheCurrentFile() async throws {
        let (store, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        func detail(_ name: String) async throws -> VideoDetail {
            let id = try await store.videoID(forPath: "/videos/\(name)")
            let found = try await store.detail(id: XCTUnwrap(id))
            // What a client gets back from the server.
            return try IndexJSON.value(VideoDetail.self, from: IndexJSON.data(XCTUnwrap(found)))
        }
        try await store.upsert(["video", "sound", "damaged"].map { file($0, size: 1, modified: 5) })
        let unread = try await detail("video")
        XCTAssertNil(unread.resolutionLabel)
        XCTAssertNil(unread.codecLabel)

        for target in try await store.mediaProbeQueue() {
            let info: MediaInfo? = switch (target.path as NSString).lastPathComponent {
            case "video": MediaInfo(videoCodec: "vp9", audioCodec: "opus", width: 1920, height: 1080)
            case "sound": MediaInfo(audioCodec: "opus")
            default: nil
            }
            try await store.saveMediaInfo(info, for: target)
        }
        let video = try await detail("video")
        XCTAssertEqual(video.resolutionLabel, "1080p (1920×1080)")
        XCTAssertEqual(video.codecLabel, "VP9")
        let sound = try await detail("sound")
        XCTAssertNil(sound.resolutionLabel)
        XCTAssertEqual(sound.codecLabel, "Opus (sound only)")
        let damaged = try await detail("damaged")
        XCTAssertNil(damaged.resolutionLabel)
        XCTAssertEqual(damaged.codecLabel, "Couldn't be read")

        // The old answer does not describe a file that has been replaced.
        try await store.upsert([file("video", size: 2, modified: 6)])
        let replaced = try await detail("video")
        XCTAssertNil(replaced.codecLabel)
    }

    func testASoundOnlyFileIsNotMissingAThumbnail() async throws {
        let (store, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.upsert([
            file("sound", size: 1, modified: 5),
            file("sound with a thumbnail", size: 1, modified: 5, thumbnail: "/videos/sound with a thumbnail.jpg"),
            file("damaged", size: 1, modified: 5),
            file("silent video", size: 1, modified: 5),
            file("video", size: 1, modified: 5),
        ])
        for target in try await store.mediaProbeQueue() {
            let info: MediaInfo? = switch (target.path as NSString).lastPathComponent {
            case "damaged": nil
            case "silent video": MediaInfo(videoCodec: "vp9")
            case "video": MediaInfo(videoCodec: "vp9", audioCodec: "opus")
            default: MediaInfo(audioCodec: "opus")
            }
            try await store.saveMediaInfo(info, for: target)
        }
        let soundID = try await store.videoID(forPath: "/videos/sound")
        let sound = try XCTUnwrap(soundID)
        let soundOnly = try await store.soundOnlyVideos()
        XCTAssertEqual(soundOnly.count, 2)
        XCTAssertTrue(soundOnly.contains(sound))
        let queue = try await store.frameSnapshotQueue()
        XCTAssertEqual(Set(queue.map(\.path)), ["/videos/damaged", "/videos/silent video", "/videos/video"])
        let stats = try await store.stats()
        XCTAssertEqual(stats.soundOnlyWithoutThumbnail, 1)
        XCTAssertEqual(stats.missingThumbnails, 3)
        XCTAssertEqual(stats.sidecarThumbnails, 1)
        XCTAssertEqual(stats.unreadable.map(\.title), ["damaged"])

        // A replaced file is unknown again until it has been read.
        try await store.upsert([file("sound", size: 2, modified: 6)])
        let replaced = try await store.soundOnlyVideos()
        XCTAssertFalse(replaced.contains(sound))
        let requeued = try await store.frameSnapshotQueue()
        XCTAssertEqual(requeued.count, 4)
    }

    func testAnswersFromAnOlderServerStillDecode() throws {
        let status = try IndexJSON.value(FrameSnapshotStatus.self, from: Data(
            #"{"running":false,"completed":0,"total":0,"made":0,"failed":0,"ready":[],"newest":0}"#.utf8
        ))
        XCTAssertNil(status.soundOnly)
        let stats = try IndexJSON.value(LibraryStats.self, from: IndexJSON.data(LibraryStats()))
        XCTAssertNil(stats.soundOnlyWithoutThumbnail)
    }

    func testAvailabilityQueueAsksOncePerVideoAndAgainAfterAMonth() async throws {
        let (store, root) = try store()
        defer { try? FileManager.default.removeItem(at: root) }
        try await store.upsert([
            file("a", size: 1, modified: 1, youtubeID: "aaaaaaaaaaa"),
            file("b", size: 1, modified: 1, youtubeID: "aaaaaaaaaaa"),
            file("c", size: 1, modified: 1, youtubeID: "ccccccccccc"),
            file("d", size: 1, modified: 1),
        ])
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        try await store.saveAvailability(youtubeID: "aaaaaaaaaaa", gone: false, at: now)
        let first = try await store.availabilityQueue(now: now)
        XCTAssertEqual(first.map(\.videoID), ["ccccccccccc"])
        let later = try await store.availabilityQueue(now: now.addingTimeInterval(31 * 24 * 60 * 60))
        XCTAssertEqual(later.map(\.videoID), ["ccccccccccc", "aaaaaaaaaaa"])
    }

    func testGoneMeansRemovedAndNotRestricted() {
        func gone(_ text: String, finished: Bool = false) -> Bool? {
            YouTubeTagLine.isGone(stderr: text, finished: finished)
        }
        // With --ignore-no-formats-error the removal is only a warning, and yt-dlp exits normally.
        XCTAssertEqual(gone("WARNING: [youtube] a: Video unavailable. This video has been removed by the uploader", finished: true), true)
        XCTAssertEqual(gone("ERROR: [youtube] a: Private video. Sign in if you've been granted access"), true)
        XCTAssertEqual(gone("ERROR: [youtube] a: Video unavailable. The uploader has not made this video available in your country"), false)
        XCTAssertEqual(gone("ERROR: [youtube] a: Sign in to confirm your age"), false)
        XCTAssertNil(gone("ERROR: [youtube] a: Sign in to confirm you\u{2019}re not a bot"))
        XCTAssertNil(gone("WARNING: [youtube] a: Video unavailable. This content isn't available, try again later", finished: true))
        XCTAssertNil(gone("ERROR: unable to download webpage"))
        XCTAssertEqual(gone("", finished: true), false)
        XCTAssertEqual(YouTubeTagLine.errors(in: "WARNING: x: HTTP Error 404\nERROR: y"), "ERROR: y")
    }

    func testStreamLabels() {
        let json = """
        {"streams":[
          {"codec_type":"video","codec_name":"mjpeg","width":1280,"height":720,"disposition":{"attached_pic":1}},
          {"codec_type":"video","codec_name":"vp9","width":3840,"height":1600,"disposition":{"attached_pic":0}},
          {"codec_type":"audio","codec_name":"opus"}]}
        """
        XCTAssertEqual(
            MediaProbe.parse(Data(json.utf8)),
            MediaInfo(videoCodec: "vp9", audioCodec: "opus", width: 3840, height: 1600)
        )
        XCTAssertNil(MediaProbe.parse(Data(#"{"streams":[]}"#.utf8)))
        XCTAssertNil(MediaProbe.parse(Data()))
        let sizes = [(3840, 1600, "2160p"), (1080, 1920, "1080p"), (1440, 1080, "1080p"), (854, 480, "480p"),
                     (256, 144, "144p"), (3440, 1440, "1440p"), (0, 0, "Unknown"), (64, 36, "Below 144p")]
        for (width, height, label) in sizes {
            XCTAssertEqual(MediaProbe.resolutionLabel(width: width, height: height), label)
        }
        XCTAssertEqual(MediaProbe.audioLabel(nil), "No audio")
        XCTAssertEqual(LibraryStats.percent(1, of: 3_000), "<1%")
        XCTAssertEqual(LibraryStats.percent(2_999, of: 3_000), "99%")
        XCTAssertEqual(LibraryStats.percent(0, of: 0), "0%")
        XCTAssertEqual(Format.hours(59 * 60), "59 minutes")
        XCTAssertEqual(Format.hours(3_600), "1 hour")
    }

    func testTheServerReadsFilesAfterARescan() async throws {
        guard let ffmpeg = FrameSnapshot.executable(), MediaProbe.executable() != nil else {
            throw XCTSkip("ffmpeg is not installed.")
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-stats-server-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clip = Process()
        clip.executableURL = ffmpeg
        clip.arguments = [
            "-nostdin", "-v", "error",
            "-f", "lavfi", "-i", "testsrc=s=640x360:d=2:r=10", "-f", "lavfi", "-i", "sine=d=2",
            "-pix_fmt", "yuv420p", "-c:v", "mpeg4", "-c:a", "aac",
            archive.appendingPathComponent("Good [aaaaaaaaaaa].mp4").path,
        ]
        try clip.run()
        clip.waitUntilExit()
        XCTAssertEqual(clip.terminationStatus, 0)
        try Data("not a video".utf8).write(to: archive.appendingPathComponent("Broken [bbbbbbbbbbb].mp4"))

        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: root.appendingPathComponent("data", isDirectory: true),
            token: "test-token",
            archives: [archive.path]
        ))
        server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let database = try XCTUnwrap(catalog.libraries.first?.database)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: database)
        _ = try await client.startRescan(includeSubfolders: true)
        var stats = LibraryStats()
        for _ in 0..<100 {
            stats = try await client.stats()
            if stats.videos == 2, stats.mediaPending == 0, !stats.mediaReading { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(stats.videoCodecs.map(\.name), ["MPEG-4"])
        XCTAssertEqual(stats.audioCodecs.map(\.name), ["AAC"])
        XCTAssertEqual(stats.resolutions.map(\.name), ["360p"])
        XCTAssertEqual(stats.unreadable.map(\.title), ["Broken"])
        XCTAssertGreaterThan(stats.freeBytes ?? 0, 0)
        XCTAssertGreaterThan(stats.volumeBytes ?? 0, stats.freeBytes ?? 0)
        XCTAssertNotNil(stats.lastScan)

        let queue = try await client.availabilityQueue()
        XCTAssertEqual(queue.count, 2)
        try await client.saveAvailability(youtubeID: "aaaaaaaaaaa", gone: true)
        let after = try await client.stats()
        XCTAssertEqual(after.gone.map(\.title), ["Good"])
    }
}
