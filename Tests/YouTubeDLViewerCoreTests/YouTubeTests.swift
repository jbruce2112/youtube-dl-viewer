import XCTest
@testable import YouTubeDLViewerCore

/// A shell script stands in for yt-dlp, so nothing here can reach YouTube.
final class YouTubeTests: XCTestCase {
    private struct Setup {
        var root: URL
        var server: IndexServer
        var client: RemoteIndex
        var data: URL
        var database: String

        /// The addresses the script was asked for, in order.
        func asked() -> [String] {
            let log = (try? String(contentsOf: root.appendingPathComponent("asked"), encoding: .utf8)) ?? ""
            return log.split(separator: "\n").map(String.init)
        }

        func close() {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// `answers` is the body of a shell `case` on the YouTube id. `$dir` is where a thumbnail goes.
    private func start(
        _ files: [String], answers: String, asksYouTube: Bool = true, spacing: TimeInterval = 0
    ) async throws -> Setup {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-youtube-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        for (index, file) in files.enumerated() {
            try Data("video \(index)".utf8).write(to: archive.appendingPathComponent(file))
        }
        let tool = root.appendingPathComponent("yt-dlp")
        try Self.write(script: """
            for last; do case "$last" in thumbnail:*) dir=$(dirname "${last#thumbnail:}");; esac; done
            id=${last##*=}
            echo "$id" >> '\(root.path)/asked'
            case "$id" in
            \(answers)
            esac
            """, to: tool)
        let data = root.appendingPathComponent("data", isDirectory: true)
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: data, token: "test-token", archives: [archive.path],
            youTube: asksYouTube ? YouTubeTool(executable: tool, spacing: spacing) : nil
        ))
        server.start()
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let database = try XCTUnwrap(catalog.libraries.first?.database)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: database)
        return Setup(root: root, server: server, client: client, data: data, database: database)
    }

    private static func write(script: String, to url: URL) throws {
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func rescan(_ client: RemoteIndex) async throws {
        _ = try await client.startRescan()
        for _ in 0..<200 {
            if try await !client.rescanStatus().running { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("The rescan did not finish.")
    }

    private func wait(
        _ client: RemoteIndex, line: UInt = #line, until isDone: (YouTubeStatus) -> Bool
    ) async throws -> YouTubeStatus {
        var status = try await client.youTubeStatus()
        for _ in 0..<400 {
            if isDone(status) { return status }
            try await Task.sleep(for: .milliseconds(25))
            status = try await client.youTubeStatus()
        }
        XCTFail("Still waiting: \(status)", line: line)
        return status
    }

    private static let video = """
        printf '\\377\\330\\377\\331' > "$dir/thumb.jpg"
        echo '{"id":"x","tags":["Sailing"],"comments":[{"id":"c","text":"Hello","author":"Ada","parent":"root"}]}'
        """

    func testTheServerFetchesEverythingInOneVisitPerVideo() async throws {
        let setup = try await start(
            ["Talk [aaaaaaaaaaa].mkv", "Talk copy [aaaaaaaaaaa].mkv", "Gone [bbbbbbbbbbb].mkv", "Adult [ccccccccccc].mkv"],
            answers: """
                bbbbbbbbbbb) echo 'WARNING: [youtube] Video unavailable' >&2; echo '{"id":"x"}';;
                ccccccccccc) echo 'ERROR: [youtube] Sign in to confirm your age' >&2; exit 1;;
                *) \(Self.video);;
                """
        )
        defer { setup.close() }
        let client = setup.client
        try await rescan(client)
        let status = try await wait(client) { !$0.running && $0.completed == 3 }
        XCTAssertEqual(setup.asked().sorted(), ["aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc"])
        XCTAssertEqual(status.note, "Tags, comments, and thumbnails saved.")
        XCTAssertFalse(status.needsAttention)

        let rows = try await client.list(matching: "", scope: .all)
        for row in rows where row.videoID == "aaaaaaaaaaa" {
            let detail = try await client.detail(id: row.id)
            XCTAssertEqual(detail?.tags, ["Sailing"])
            let image = try await client.thumbnailData(videoID: row.id)
            XCTAssertEqual(image, Data([0xFF, 0xD8, 0xFF, 0xD9]))
        }
        let shown = try XCTUnwrap(status.finished.first { $0.youtubeID == "aaaaaaaaaaa" })
        XCTAssertEqual(shown.thumbnails.count, 2)
        let comments = try await client.comments(for: "aaaaaaaaaaa")
        XCTAssertEqual(comments?.map(\.text), ["Hello"])
        let none = try await client.comments(for: "ccccccccccc")
        XCTAssertEqual(none, [])
        let stats = try await client.stats()
        XCTAssertEqual(stats.gone.map(\.title), ["Gone"])
        XCTAssertEqual(stats.availabilityChecked, 4, "Both copies count.")

        // The video behind an age check is asked about again in a week. The one that is gone is not.
        let retries = BackgroundRetryList.load(
            from: setup.data.appendingPathComponent("youtube-retry-\(setup.database).json")
        )
        XCTAssertEqual(Array(retries.nextRetryByKey.keys), ["id:ccccccccccc"])

        try await rescan(client)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(setup.asked().count, 3, "Nothing is missing any more. \(setup.asked())")
    }

    func testABlockPausesTheServerAndSavesNothing() async throws {
        let files = (0..<8).map { "Clip \($0) [clip000000\($0)].mkv" }
        let setup = try await start(files, answers: """
            *) echo "WARNING: [youtube] Sign in to confirm you're not a bot" >&2; echo '{"id":"x"}';;
            """)
        defer { setup.close() }
        try await rescan(setup.client)
        let status = try await wait(setup.client) { !$0.running && $0.needsAttention }
        XCTAssertEqual(status.note, "YouTube stopped answering. The server tries again in an hour.")
        XCTAssertEqual(setup.asked().count, UnansweredRun.limit)
        for id in Set(setup.asked()) {
            let comments = try await setup.client.comments(for: id)
            XCTAssertNil(comments, "An empty answer during a block says nothing about the video.")
        }
        try await rescan(setup.client)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(setup.asked().count, UnansweredRun.limit, "A rescan does not end the pause.")

        // Someone who asks again does not wait an hour. The videos that got no answer do wait a day.
        _ = try await setup.client.startYouTube()
        let rest = try await wait(setup.client) { !$0.running && $0.completed == 3 }
        XCTAssertEqual(rest.note, "YouTube gave no answer for 3 videos. The server asks again in a day.")
        XCTAssertEqual(Set(setup.asked()).count, 8)
    }

    func testAPauseEndsTheVisitAndTheOpenVideoGoesFirst() async throws {
        let files = (0..<4).map { "Clip \($0) [clip000000\($0)].mkv" }
        let setup = try await start(files, answers: """
            *) if [ ! -e "$0.go" ]; then exec sleep 30; fi; \(Self.video);;
            """)
        defer { setup.close() }
        try await rescan(setup.client)
        let running = try await wait(setup.client) { $0.current != nil && !setup.asked().isEmpty }
        XCTAssertTrue(running.running)
        XCTAssertEqual(running.total, 4)
        let paused = try await setup.client.pauseYouTube()
        XCTAssertFalse(paused.running)
        XCTAssertEqual(paused.needsAttention, true)
        let until = try XCTUnwrap(paused.pausedUntil)
        XCTAssertEqual(until, Date().timeIntervalSince1970 + 7 * 24 * 60 * 60, accuracy: 60)
        XCTAssertEqual(paused.note, PauseNote.youTube(until: until))
        try await rescan(setup.client)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(setup.asked().count, 1, "A rescan does not end a pause.")

        try Data().write(to: setup.root.appendingPathComponent("yt-dlp.go"))
        let open = try XCTUnwrap(["clip0000000", "clip0000001"].first { $0 != setup.asked()[0] })
        _ = try await setup.client.fetchFirst(youtubeID: open)
        let resumed = try await setup.client.startYouTube()
        XCTAssertNil(resumed.pausedUntil)
        _ = try await wait(setup.client) { !$0.running && $0.completed == 4 }
        XCTAssertEqual(setup.asked().dropFirst().first, open)
        XCTAssertEqual(setup.asked().count, 5)
    }

    func testAPauseOutlastsARestartAndEndsByItself() async throws {
        let setup = try await start(["A [aaaaaaaaaaa].mkv"], answers: "*) \(Self.video);;")
        defer { setup.close() }
        _ = try await setup.client.pauseYouTube()
        try await rescan(setup.client)
        setup.server.stop()

        func restart() async throws -> (server: IndexServer, client: RemoteIndex) {
            let server = try IndexServer(options: IndexServerOptions(
                dataRoot: setup.data, token: "test-token", archives: [setup.root.appendingPathComponent("archive").path],
                youTube: YouTubeTool(executable: setup.root.appendingPathComponent("yt-dlp"), spacing: 0)
            ))
            server.start()
            await server.fetchFromYouTube()
            let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
            return (server, RemoteIndex(baseURL: base, token: "test-token", database: setup.database))
        }
        let second = try await restart()
        try await Task.sleep(for: .milliseconds(300))
        let status = try await second.client.youTubeStatus()
        second.server.stop()
        XCTAssertNotNil(status.pausedUntil)
        XCTAssertEqual(setup.asked(), [])

        var pauses = WorkPauses()
        pauses.pause(.youTube, until: Date().addingTimeInterval(2))
        try pauses.write(to: setup.data.appendingPathComponent("paused-\(setup.database).json"))
        let third = try await restart()
        defer { third.server.stop() }
        let waiting = try await third.client.youTubeStatus()
        XCTAssertNotNil(waiting.pausedUntil)
        let done = try await wait(third.client) { $0.pausedUntil == nil && !$0.running && $0.completed == 1 }
        XCTAssertEqual(done.note, "Tags, comments, and thumbnails saved.")
        XCTAssertEqual(setup.asked().count, 1)
    }

    func testVisitsKeepTheirDistance() async throws {
        let setup = try await start(
            ["A [aaaaaaaaaaa].mkv", "B [bbbbbbbbbbb].mkv", "C [ccccccccccc].mkv"],
            answers: "*) \(Self.video);;", spacing: 0.5
        )
        defer { setup.close() }
        try await rescan(setup.client)
        let status = try await wait(setup.client) { !$0.running && $0.completed == 3 }
        let times = status.finished.map(\.at)
        XCTAssertGreaterThanOrEqual(times[1] - times[0], 0.5)
        XCTAssertGreaterThanOrEqual(times[2] - times[1], 0.5)
    }

    /// The Mac app that still runs yt-dlp must find nothing to do, or both would ask YouTube.
    func testAnOlderMacAppIsGivenNoWork() async throws {
        let setup = try await start(["Talk [aaaaaaaaaaa].mkv"], answers: "", asksYouTube: false)
        defer { setup.close() }
        let client = setup.client
        try await rescan(client)
        let keys = try IndexJSON.data(IndexTagKeys(keys: ["id:aaaaaaaaaaa"]))
        let ids = try IndexJSON.data(IndexYouTubeIDs(youtubeIDs: ["aaaaaaaaaaa"]))
        let tags: [TagFetchTarget] = try await client.get(client.library("tags/queue"))
        let comments: [CommentFetchTarget] = try await client.get(client.library("comments/queue"))
        let checks: [TagFetchTarget] = try await client.get(client.library("availability/queue"))
        let thumbnails: ThumbnailFetchQueue = try await client.get(client.library("thumbnails/queue"))
        let oldTags: [TagFetchTarget] = try await client.send("POST", client.library("tags/targets"), body: keys)
        let oldThumbnails: [TagFetchTarget] = try await client.send("POST", client.library("thumbnails/targets"), body: keys)
        let oldComments: [CommentFetchTarget] = try await client.send("POST", client.library("comments/targets"), body: ids)
        XCTAssertTrue(tags.isEmpty && comments.isEmpty && checks.isEmpty && thumbnails.pending.isEmpty)
        XCTAssertTrue(oldTags.isEmpty && oldThumbnails.isEmpty && oldComments.isEmpty)

        let status = try await client.youTubeStatus()
        XCTAssertTrue(status.needsAttention)
        XCTAssertEqual(status.note?.hasPrefix("Install yt-dlp on the index server"), true)
    }

    func testChecksAreSpreadOverThreeMonths() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-checks-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0..<9 {
            try Data("video".utf8).write(to: archive.appendingPathComponent("Clip \(index) [clip000000\(index)].mkv"))
        }
        let store = try LibraryStore(path: root.appendingPathComponent("test.sqlite").path)
        _ = try await LibraryScanner.scan(root: archive, store: store, session: ScanSession(), storedRoot: nil, progress: { _ in })
        let day: TimeInterval = 24 * 60 * 60
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let first = try await store.nextAvailabilityCheck(now: now)
        XCTAssertEqual(first?.at, now)
        XCTAssertEqual(first?.job.isCheck, true)
        try await store.saveAvailability(youtubeID: "clip0000000", gone: false, at: now)
        let second = try await store.nextAvailabilityCheck(now: now)
        XCTAssertNotEqual(second?.job.youtubeID, "clip0000000")
        XCTAssertEqual(second?.at, now.addingTimeInterval(10 * day), "9 videos in 90 days")

        // A video that gives no answer does not hold up the others.
        var waiting = BackgroundRetryList()
        waiting.park(try XCTUnwrap(second?.job.key), now: now)
        let skipped = try await store.nextAvailabilityCheck(waiting: waiting, now: now)
        XCTAssertNotNil(skipped)
        XCTAssertNotEqual(skipped?.job, second?.job)

        for index in 1..<9 { try await store.saveAvailability(youtubeID: "clip000000\(index)", gone: false, at: now) }
        let nothing = try await store.nextAvailabilityCheck(now: now.addingTimeInterval(89 * day))
        XCTAssertNil(nothing)
        let again = try await store.nextAvailabilityCheck(now: now.addingTimeInterval(91 * day))
        XCTAssertNotNil(again)
    }

    func testAnOldVideoIsCheckedWithNothingElseToFetch() async throws {
        let setup = try await start(["Talk [aaaaaaaaaaa].mkv"], answers: """
            *) echo 'ERROR: [youtube] Private video' >&2; echo "$*" > '/dev/null'; exit 1;;
            """, asksYouTube: false)
        try await rescan(setup.client)
        let row = try await setup.client.list(matching: "", scope: .all).first
        let id = try XCTUnwrap(row?.id)
        let image = Data([0xFF, 0xD8, 0xFF, 0xD9])
        _ = try await setup.client.saveThumbnail(videoID: id, image: image)
        let comment = SavedComment(id: "c", author: "Ada", text: "Hello", likeCount: 1, publishedAt: nil)
        try await setup.client.saveComments(
            youtubeID: "aaaaaaaaaaa", title: "Talk", channel: "", webpageURL: "", comments: [comment]
        )
        let tags = try IndexJSON.data(IndexTagSave(videoID: id, tags: ["Sailing"]))
        let _: IndexAck = try await setup.client.send("PUT", setup.client.library("tags"), body: tags)
        setup.server.stop()

        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: setup.data, token: "test-token",
            youTube: YouTubeTool(executable: setup.root.appendingPathComponent("yt-dlp"), spacing: 0)
        ))
        server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: setup.root)
        }
        await server.fetchFromYouTube()
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let client = RemoteIndex(baseURL: base, token: "test-token", database: setup.database)
        var stats = try await client.stats()
        for _ in 0..<200 where stats.gone.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
            stats = try await client.stats()
        }
        XCTAssertEqual(stats.gone.map(\.title), ["Talk"])
        let kept = try await client.comments(for: "aaaaaaaaaaa")
        XCTAssertEqual(kept, [comment], "What was saved while the video was there stays.")
        let detail = try await client.detail(id: id)
        XCTAssertEqual(detail?.tags, ["Sailing"])
        let status = try await client.youTubeStatus()
        XCTAssertEqual(status.completed, 0)
        XCTAssertNil(status.note)
        XCTAssertEqual(setup.asked(), ["aaaaaaaaaaa"])
    }

    func testTheServerKeepsAndRepairsItsOwnCopyOfYTDLP() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-tool-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled")
        try Self.write(script: "exit 0", to: bundled)
        let tool = try YouTubeTool.managed(bundled: bundled, dataRoot: root)
        XCTAssertEqual(tool.executable.path, root.appendingPathComponent("tools/yt-dlp").path)

        // A copy that updated itself is kept, also after a restart.
        try Self.write(script: "exit 0 # newer", to: tool.executable)
        await tool.update()
        _ = try YouTubeTool.managed(bundled: bundled, dataRoot: root)
        XCTAssertTrue(try String(contentsOf: tool.executable, encoding: .utf8).contains("newer"))

        // One that no longer starts is replaced by the copy that came with the server.
        try Self.write(script: "exit 1", to: tool.executable)
        await tool.update()
        XCTAssertEqual(try Data(contentsOf: tool.executable), try Data(contentsOf: bundled))
    }

    func testAVisitAsksOnlyForWhatIsMissing() throws {
        let folder = URL(fileURLWithPath: "/tmp/visit")
        var job = try XCTUnwrap(YouTubeJob(videoID: "aaaaaaaaaaa", webpageURL: ""))
        let check = YouTubeTool.arguments(for: job, directory: folder)
        XCTAssertFalse(check.contains("--write-comments"))
        XCTAssertFalse(check.contains("--write-thumbnail"))
        XCTAssertEqual(check.suffix(2), ["--", "https://www.youtube.com/watch?v=aaaaaaaaaaa"])
        job.thumbnailRows = [1]
        job.comments = CommentFetchTarget(youtubeID: "aaaaaaaaaaa", title: "", channel: "", webpageURL: "")
        let full = YouTubeTool.arguments(for: job, directory: folder)
        XCTAssertTrue(full.contains("--write-comments"))
        XCTAssertTrue(full.contains("--write-thumbnail"))
        XCTAssertTrue(full.contains("--no-simulate"))
        XCTAssertTrue(full.contains { $0.hasSuffix("max_comments=30,30,0,0") })
        XCTAssertNil(YouTubeJob(videoID: " ", webpageURL: ""))
    }
}
