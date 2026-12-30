import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import YouTubeDLViewerCore

final class IndexServerTests: XCTestCase {
    /// The one video is still waiting for its tags, so the pass has nothing to send and never calls xAI.
    func testGroupingStatusSaysHowManyVideosWaitForTags() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-index-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: archive.appendingPathComponent("Talk [dQw4w9WgXcQ].mkv"))
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: root.appendingPathComponent("data", isDirectory: true),
            token: "test-token",
            listenHost: "127.0.0.1",
            listenPort: 0,
            xaiKey: "not-a-real-key",
            archives: [archive.path]
        ))
        server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let library = try XCTUnwrap(catalog.libraries.first)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: library.database)
        _ = try await client.startRescan()
        for _ in 0..<50 {
            let scan = try await client.rescanStatus()
            if !scan.running { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        _ = try await client.startGrouping()
        var status = try await client.groupingStatus()
        for _ in 0..<50 where status.running {
            try await Task.sleep(nanoseconds: 100_000_000)
            status = try await client.groupingStatus()
        }
        XCTAssertFalse(status.running)
        XCTAssertEqual(status.total, 1)
        XCTAssertEqual(status.assigned, 0)
        XCTAssertEqual(status.note, "Subjects saved. 1 video is waiting for YouTube tags.")
    }

    /// The one video is still waiting for its tags, so a pass has nothing to send and never calls xAI.
    func testOnlyResumeOrTheEndOfThePauseStartsGroupingAgain() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-index-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: archive.appendingPathComponent("Talk [dQw4w9WgXcQ].mkv"))
        defer { try? FileManager.default.removeItem(at: root) }
        func start() async throws -> (server: IndexServer, client: RemoteIndex, database: String) {
            let server = try IndexServer(options: IndexServerOptions(
                dataRoot: data, token: "test-token", xaiKey: "not-a-real-key", archives: [archive.path]
            ))
            server.start()
            await server.groupAll()
            let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
            let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
            let database = try XCTUnwrap(catalog.libraries.first?.database)
            return (server, RemoteIndex(baseURL: base, token: "test-token", database: database), database)
        }
        func finished(_ client: RemoteIndex) async throws -> IndexGroupStatus {
            var status = try await client.groupingStatus()
            for _ in 0..<200 where status.running || status.pausedUntil != nil || status.note == nil {
                try await Task.sleep(for: .milliseconds(25))
                status = try await client.groupingStatus()
            }
            return status
        }

        let first = try await start()
        defer { first.server.stop() }
        _ = try await first.client.startRescan()
        for _ in 0..<200 where try await first.client.rescanStatus().running {
            try await Task.sleep(for: .milliseconds(25))
        }
        let before = "Subjects saved. 1 video is waiting for YouTube tags."
        let grouped = try await finished(first.client)
        XCTAssertEqual(grouped.note, before)
        let paused = try await first.client.pauseGrouping()
        XCTAssertFalse(paused.running)
        let until = try XCTUnwrap(paused.pausedUntil)
        XCTAssertEqual(until, Date().timeIntervalSince1970 + 7 * 24 * 60 * 60, accuracy: 60)
        XCTAssertEqual(paused.note, PauseNote.grouping(until: until))

        // Mac apps from before the pause send both of these on their own.
        let stopped = try await first.client.stopGrouping()
        XCTAssertEqual(stopped.pausedUntil, until)
        let started = try await first.client.startGrouping()
        XCTAssertFalse(started.running)
        XCTAssertEqual(started.pausedUntil, until)

        let resumed = try await first.client.resumeGrouping()
        XCTAssertNil(resumed.pausedUntil)
        let after = try await finished(first.client).note
        XCTAssertEqual(after, before)

        // An older app's stop is not a pause, because it also comes before each of its rescans.
        let onlyStopped = try await first.client.stopGrouping()
        XCTAssertNil(onlyStopped.pausedUntil)
        _ = try await first.client.pauseGrouping()
        first.server.stop()

        let second = try await start()
        let kept = try await second.client.groupingStatus()
        second.server.stop()
        XCTAssertEqual(kept.running, false)
        XCTAssertNotNil(kept.pausedUntil)

        var pauses = WorkPauses()
        pauses.pause(.grouping, until: Date().addingTimeInterval(2))
        try pauses.write(to: data.appendingPathComponent("paused-\(first.database).json"))
        let third = try await start()
        defer { third.server.stop() }
        // An older app's stop must not cancel the wake at the end of the pause.
        let waiting = try await third.client.stopGrouping()
        XCTAssertNotNil(waiting.pausedUntil)
        let ended = try await finished(third.client)
        XCTAssertNil(ended.pausedUntil)
        XCTAssertEqual(ended.note, before)
    }

    /// Without protection the first write after the player is gone ends the whole test process.
    func testAPlayerThatLeavesEarlyDoesNotStopTheServer() async throws {
        // The shell that starts the tests may have turned the signal off.
        signal(SIGPIPE, SIG_DFL)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-index-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data(count: 30_000_000).write(to: archive.appendingPathComponent("Talk.mkv"))
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: root.appendingPathComponent("data", isDirectory: true),
            token: "test-token", archives: [archive.path]
        ))
        server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let client = RemoteIndex(
            baseURL: base, token: "test-token", database: try XCTUnwrap(catalog.libraries.first?.database)
        )
        _ = try await client.startRescan()
        for _ in 0..<100 {
            if try await !client.rescanStatus().running { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let listed = try await client.list(matching: "", scope: .all)
        let ticket = try await client.playbackTicket(videoID: try XCTUnwrap(listed.first?.id))
        for _ in 0..<3 {
            #if canImport(Glibc)
            let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            #else
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            #endif
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = server.port.bigEndian
            inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            XCTAssertEqual(connected, 0)
            let request = Array("GET /v1/media/\(ticket) HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
            XCTAssertEqual(write(fd, request, request.count), request.count)
            close(fd)
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let count = try await client.count()
        XCTAssertEqual(count, 1)
    }

    func testLibraryRoundTripStaysOnTheServer() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-index-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let dataRoot = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let video = archive.appendingPathComponent("Talk [dQw4w9WgXcQ].mkv")
        try Data("video".utf8).write(to: video)
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: archive.appendingPathComponent("Talk [dQw4w9WgXcQ].jpg"))
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: dataRoot,
            token: "test-token",
            listenHost: "127.0.0.1",
            listenPort: 0,
            archives: [archive.path]
        ))
        server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let created = try XCTUnwrap(catalog.libraries.first)
        XCTAssertEqual(LibraryPath.normalize(created.archivePath), LibraryPath.normalize(archive.path))
        XCTAssertNil(created.playbackURL)
        do {
            _ = try await IndexDirectory.createLibrary(
                baseURL: base,
                token: "test-token",
                archivePath: "/Volumes/media/videos/youtube-dl"
            )
            XCTFail("A client path should be refused.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("archive"))
        }

        let client = RemoteIndex(baseURL: base, token: "test-token", database: created.database)
        let started = try await client.startRescan()
        XCTAssertTrue(started.running)
        var summary: ScanSummary?
        var scanError: String?
        for _ in 0..<50 {
            let status = try await client.rescanStatus()
            if !status.running {
                summary = status.summary
                scanError = status.error
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertNil(scanError)
        let found = try XCTUnwrap(summary)
        XCTAssertFalse(found.cancelled)
        XCTAssertEqual(found.videosFound, 1)

        let rows = try await client.list(matching: "Talk", scope: .filename)
        XCTAssertEqual(rows.count, 1)
        let id = try XCTUnwrap(rows.first?.id)
        let stored = try XCTUnwrap(rows.first?.path)
        XCTAssertNotNil(LibraryPath.relativePath(filePath: stored, rootPath: archive.path))
        XCTAssertTrue(stored.hasSuffix("Talk [dQw4w9WgXcQ].mkv"))
        let info = try await client.info()
        XCTAssertFalse(info.keyConfigured)

        let ticket = try await client.playbackTicket(videoID: id)
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.path = "/v1/media/\(ticket)"
        let media = try XCTUnwrap(components?.url)
        let (body, response) = try await URLSession.shared.data(from: media)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(body, Data("video".utf8))
        var ranged = URLRequest(url: media)
        ranged.setValue("bytes=1-3", forHTTPHeaderField: "Range")
        let (slice, rangedResponse) = try await URLSession.shared.data(for: ranged)
        XCTAssertEqual((rangedResponse as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(slice, Data("ide".utf8))
        let thumbnail = try await client.thumbnailData(videoID: id)
        XCTAssertEqual(thumbnail, Data([0xFF, 0xD8, 0xFF, 0xD9]))
        do {
            _ = try await IndexHTTP.send(baseURL: base, token: nil, method: "GET", path: "/v1/media/not-a-ticket")
            XCTFail("A playback address should be required.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no longer valid"))
        }

        let half = WatchProgress(status: .inProgress, position: 30, updatedAt: Date())
        let watch = try await client.setWatch(videoID: id, progress: half)
        let byPath = try await client.setWatch(path: stored, progress: half)
        XCTAssertTrue(byPath.updated)
        XCTAssertEqual(byPath.watch?.before, watch?.after)
        let unknown = try await client.setWatch(path: "/nowhere.mkv", progress: half)
        XCTAssertFalse(unknown.updated)
        let newest = try await client.indexRevision().newestWatchUpdate
        XCTAssertEqual(newest, byPath.watch?.after)

        try await client.setFavorite(videoID: id, isFavorite: true)
        try await client.recordView(videoID: id, at: Date(timeIntervalSince1970: 1_700_000_000))
        let favorites = try await client.list(matching: "", scope: .all, favoritesOnly: true)
        XCTAssertEqual(favorites.map(\.id), [id])
        let recent = try await client.recentCount()
        XCTAssertEqual(recent, 1)

        try await client.saveComments(
            youtubeID: "dQw4w9WgXcQ",
            title: "Talk",
            channel: "Channel",
            webpageURL: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            comments: [
                SavedComment(id: "c1", author: "A", text: "Hello", likeCount: 2, publishedAt: nil),
            ]
        )
        let comments = try await client.comments(for: "dQw4w9WgXcQ")
        XCTAssertEqual(comments?.map(\.text), ["Hello"])
        let missing = try await client.comments(for: "not-fetched")
        XCTAssertNil(missing)
        let revision = try await client.indexRevision()
        XCTAssertEqual(revision.commentCount, 1)
        XCTAssertEqual(revision.favoriteCount, 1)
        XCTAssertNotEqual(revision.stamp, 0)

        let group = try await client.startGrouping()
        XCTAssertFalse(group.running)
        XCTAssertFalse(group.keyConfigured)
        XCTAssertEqual(group.note, "Add an xAI API key on the index server to group videos by subject.")

        do {
            _ = try await IndexDirectory.catalog(baseURL: base, token: "wrong")
            XCTFail("A wrong token should be refused.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("refused"))
        }

        let escaped = RemoteIndex(baseURL: base, token: "test-token", database: "not-a-library.sqlite")
        do {
            _ = try await escaped.count()
            XCTFail("A database name outside the server folder should be refused.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not on this server"))
        }

        let health = try await IndexHTTP.send(
            baseURL: base,
            token: nil,
            method: "GET",
            path: "/v1/health"
        )
        let ack = try IndexJSON.value(IndexAck.self, from: health)
        XCTAssertTrue(ack.ok)
    }

    func testThumbnailUploadStaysInTheServerDataFolder() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-thumb-server-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let dataRoot = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        let upload = archive.appendingPathComponent("Upload [aaaaaaaaaaa].mp4")
        let miss = archive.appendingPathComponent("Miss [bbbbbbbbbbb].mp4")
        let sidecarVideo = archive.appendingPathComponent("Sidecar [ccccccccccc].mp4")
        try Data("video".utf8).write(to: upload)
        try Data("miss".utf8).write(to: miss)
        try Data("side".utf8).write(to: sidecarVideo)
        try Data("notes".utf8).write(to: archive.appendingPathComponent("Notes.mp4"))
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: dataRoot,
            token: "test-token",
            listenHost: "127.0.0.1",
            listenPort: 0,
            archives: [archive.path]
        ))
        server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let created = try XCTUnwrap(catalog.libraries.first)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: created.database)
        _ = try await client.startRescan()
        var summary: ScanSummary?
        for _ in 0..<50 {
            let status = try await client.rescanStatus()
            if !status.running {
                summary = status.summary
                XCTAssertNil(status.error)
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(summary?.videosFound, 4)

        let listed = try await client.list(matching: "", scope: .all)
        func id(_ videoID: String) throws -> Int64 {
            try XCTUnwrap(listed.first { $0.videoID == videoID }?.id)
        }
        let uploadID = try id("aaaaaaaaaaa")
        let missID = try id("bbbbbbbbbbb")
        let sidecarID = try id("ccccccccccc")

        let sidecarBytes = Data([0xFF, 0xD8, 0xFF, 0x11])
        try sidecarBytes.write(to: archive.appendingPathComponent("Sidecar [ccccccccccc].jpg"))
        let adoptedPath = try await client.saveThumbnail(videoID: sidecarID, image: Data([0xFF, 0xD8, 0xFF, 0x22]))
        XCTAssertNotNil(LibraryPath.relativePath(filePath: adoptedPath, rootPath: archive.path))
        let adopted = try await client.thumbnailData(videoID: sidecarID)
        XCTAssertEqual(adopted, sidecarBytes)

        let image = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let storedPath = try await client.saveThumbnail(videoID: uploadID, image: image)
        XCTAssertNil(LibraryPath.relativePath(filePath: storedPath, rootPath: archive.path))
        XCTAssertTrue(storedPath.contains("/thumbnails/"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.appendingPathComponent("Upload [aaaaaaaaaaa].jpg").path))
        let downloaded = try await client.thumbnailData(videoID: uploadID)
        XCTAssertEqual(downloaded, image)

        do {
            _ = try await client.saveThumbnail(videoID: missID, image: Data("hello".utf8))
            XCTFail("A text body should be refused.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("JPEG"))
        }
        let recorded = try await client.recordThumbnailMiss(videoID: missID)
        XCTAssertTrue(recorded)
        let repeated = try await client.recordThumbnailMiss(videoID: missID)
        XCTAssertFalse(repeated)
        let revision = try await client.indexRevision()
        XCTAssertGreaterThan(revision.newestThumbnailFetch, 0)

        try Data("video-edited".utf8).write(to: upload)
        _ = try await client.startRescan()
        var rescanned = false
        for _ in 0..<50 {
            let status = try await client.rescanStatus()
            if !status.running {
                XCTAssertNil(status.error)
                rescanned = true
                break
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(rescanned)
        let after = try await client.thumbnailData(videoID: uploadID)
        XCTAssertEqual(after, image)
        let rows = try await client.list(matching: "Upload", scope: .filename)
        XCTAssertEqual(rows.first?.thumbnailPath, storedPath)
    }

    func testAVideoWithNoDownloadGetsAFrameFromItsFile() async throws {
        guard let ffmpeg = FrameSnapshot.executable() else {
            throw XCTSkip("ffmpeg is not installed.")
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-frame-server-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Black for the first six of ten seconds, then a picture.
        let clip = Process()
        clip.executableURL = ffmpeg
        clip.arguments = [
            "-nostdin", "-v", "error",
            "-f", "lavfi", "-i", "color=black:s=320x180:d=6:r=10",
            "-f", "lavfi", "-i", "testsrc=s=320x180:d=4:r=10",
            "-filter_complex", "[0:v][1:v]concat=n=2:v=1,format=yuv420p",
            "-c:v", "mpeg4", archive.appendingPathComponent("Gone [aaaaaaaaaaa].mp4").path,
        ]
        try clip.run()
        clip.waitUntilExit()
        XCTAssertEqual(clip.terminationStatus, 0)
        try FileManager.default.copyItem(
            at: archive.appendingPathComponent("Gone [aaaaaaaaaaa].mp4"),
            to: archive.appendingPathComponent("Waiting [bbbbbbbbbbb].mp4")
        )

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
        _ = try await client.startRescan()
        for _ in 0..<50 {
            if try await !client.rescanStatus().running { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let listed = try await client.list(matching: "", scope: .all)
        let id = try XCTUnwrap(listed.first { $0.videoID == "aaaaaaaaaaa" }?.id)
        let idle = try await client.frameSnapshotStatus(after: 0)
        XCTAssertFalse(idle.running)
        XCTAssertNil(idle.idleCaption)
        _ = try await client.recordThumbnailMiss(videoID: id)
        let working = try await client.frameSnapshotStatus(after: 0)
        XCTAssertTrue(working.running)
        XCTAssertEqual(working.completed, 0)
        XCTAssertEqual(working.total, 1)
        let missed = try await client.indexRevision()

        var path: String?
        for _ in 0..<200 {
            path = try await client.list(matching: "Gone", scope: .filename).first?.thumbnailPath
            if path != nil { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(path?.hasSuffix("/\(id)-frame.jpg"), true)
        let image = try await client.thumbnailData(videoID: id)
        XCTAssertEqual(ThumbnailFile.imageExtension(for: image), "jpg")
        XCTAssertGreaterThan(image.count, 5_000, "The black opening should not be picked.")
        let saved = try await client.indexRevision()
        XCTAssertGreaterThan(saved.newestThumbnailFetch, missed.newestThumbnailFetch)
        let waiting = try await client.list(matching: "Waiting", scope: .filename)
        XCTAssertNil(waiting.first?.thumbnailPath, "A download that has not been tried yet comes first.")

        let made = try await client.frameSnapshotStatus(after: 0)
        XCTAssertFalse(made.running)
        XCTAssertEqual(made.completed, 1)
        XCTAssertEqual(made.total, 1)
        XCTAssertEqual(made.ready, [ThumbnailReady(id: id, thumbnailPath: try XCTUnwrap(path))])
        XCTAssertEqual(made.idleCaption, "The server made 1 thumbnail from video files.")
        let nothingNew = try await client.frameSnapshotStatus(after: made.newest)
        XCTAssertEqual(nothingNew.ready, [])
        XCTAssertEqual(nothingNew.made, 1)
        XCTAssertEqual(nothingNew.newest, made.newest)

        let real = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let realPath = try await client.saveThumbnail(videoID: id, image: real)
        XCTAssertNotEqual(realPath, path)
        let replaced = try await client.thumbnailData(videoID: id)
        XCTAssertEqual(replaced, real)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(path)))
        let downloaded = try await client.frameSnapshotStatus(after: 0)
        XCTAssertEqual(downloaded.made, 0)
        XCTAssertEqual(downloaded.ready, [])
    }

    func testADamagedFileIsCountedAsUnreadableAndASoundOnlyFileIsNot() async throws {
        guard let ffmpeg = FrameSnapshot.executable(), MediaProbe.executable() != nil else {
            throw XCTSkip("ffmpeg is not installed.")
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-frame-broken-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("not a video".utf8).write(to: archive.appendingPathComponent("Broken [ccccccccccc].mp4"))
        let sound = Process()
        sound.executableURL = ffmpeg
        sound.arguments = [
            "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=d=2",
            archive.appendingPathComponent("Sound [ddddddddddd].webm").path,
        ]
        try sound.run()
        sound.waitUntilExit()
        XCTAssertEqual(sound.terminationStatus, 0)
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
        _ = try await client.startRescan()
        for _ in 0..<50 {
            if try await !client.rescanStatus().running { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let listed = try await client.list(matching: "", scope: .all)
        XCTAssertEqual(listed.count, 2)
        let soundID = try XCTUnwrap(listed.first { $0.videoID == "ddddddddddd" }?.id)
        for row in listed {
            _ = try await client.recordThumbnailMiss(videoID: row.id)
        }
        var status = try await client.frameSnapshotStatus(after: 0)
        for _ in 0..<200 where status.running {
            try await Task.sleep(nanoseconds: 100_000_000)
            status = try await client.frameSnapshotStatus(after: 0)
        }
        XCTAssertFalse(status.running)
        XCTAssertEqual(status.failed, 1)
        XCTAssertEqual(status.completed, status.total)
        XCTAssertEqual(status.idleCaption, "1 video could not be read.")
        XCTAssertEqual(status.soundOnly, [soundID])

        // The file is readable now, so the next rescan tries it again without a restart.
        let brokenID = try XCTUnwrap(listed.first { $0.videoID == "ccccccccccc" }?.id)
        let clip = Process()
        clip.executableURL = ffmpeg
        clip.arguments = [
            "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=s=320x180:d=2:r=10",
            "-c:v", "mpeg4", archive.appendingPathComponent("Broken [ccccccccccc].mp4").path,
        ]
        try clip.run()
        clip.waitUntilExit()
        XCTAssertEqual(clip.terminationStatus, 0)
        _ = try await client.startRescan()
        for _ in 0..<200 {
            status = try await client.frameSnapshotStatus(after: 0)
            if status.made == 1 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(status.ready.map(\.id), [brokenID])
        XCTAssertEqual(status.failed, 0)
    }
}
