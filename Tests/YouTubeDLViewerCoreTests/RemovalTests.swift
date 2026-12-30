import XCTest
@testable import YouTubeDLViewerCore

/// A rescan drops videos whose files are gone. These check that it does not take watch progress with it by mistake.
final class RemovalTests: XCTestCase {
    private struct Library {
        let root: URL
        let archive: URL
        let store: LibraryStore

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("ytv-removal-\(UUID().uuidString)", isDirectory: true)
            archive = root.appendingPathComponent("archive", isDirectory: true)
            try FileManager.default.createDirectory(
                at: archive.appendingPathComponent("Sub", isDirectory: true),
                withIntermediateDirectories: true
            )
            store = try LibraryStore(path: root.appendingPathComponent("index.sqlite").path)
        }

        func write(_ name: String, bytes: Int = 5) throws {
            try Data(repeating: 1, count: bytes).write(to: archive.appendingPathComponent(name))
        }

        func remove(_ name: String) throws {
            try FileManager.default.removeItem(at: archive.appendingPathComponent(name))
        }

        func move(_ name: String, to other: String) throws {
            try FileManager.default.moveItem(
                at: archive.appendingPathComponent(name),
                to: archive.appendingPathComponent(other)
            )
        }

        @discardableResult
        func scan(confirmed: Int = 0) async throws -> ScanSummary {
            try await LibraryScanner.scan(
                root: archive, confirmedRemovals: confirmed,
                store: store, session: ScanSession(), progress: { _ in }
            )
        }

        func detail(_ name: String) async throws -> VideoDetail? {
            guard let id = try await store.videoID(forPath: archive.appendingPathComponent(name).path) else { return nil }
            return try await store.detail(id: id)
        }

        func startWatching(_ name: String, at position: Double = 50) async throws {
            let found = try await detail(name)
            let id = try XCTUnwrap(found?.id)
            try await store.setWatch(
                videoID: id, progress: WatchProgress(status: .inProgress, position: position, updatedAt: Date())
            )
            try await store.setFavorite(videoID: id, isFavorite: true)
        }

        func destroy() { try? FileManager.default.removeItem(at: root) }
    }

    private func assertKept(_ detail: VideoDetail?, line: UInt = #line) {
        XCTAssertEqual(detail?.watchPosition, 50, line: line)
        XCTAssertEqual(detail?.isFavorite, true, line: line)
    }

    func testAnUnmountedDriveKeepsTheLibrary() async throws {
        let library = try Library()
        defer { library.destroy() }
        try library.write("One.mp4")
        try library.write("Sub/Two.mp4")
        try await library.scan()
        try await library.startWatching("One.mp4")

        let away = library.root.appendingPathComponent("away", isDirectory: true)
        try FileManager.default.moveItem(at: library.archive, to: away)
        try FileManager.default.createDirectory(at: library.archive, withIntermediateDirectories: true)
        for confirmed in [0, 100] {
            let summary = try await library.scan(confirmed: confirmed)
            XCTAssertEqual(summary.withheld, 2)
            XCTAssertEqual(summary.removed, 0)
            XCTAssertFalse(summary.pruned)
            XCTAssertFalse(summary.canConfirmRemoval, "An empty folder is never taken as a wish to remove everything.")
            XCTAssertTrue(summary.withheldMessage?.contains("mounted") == true)
        }
        try FileManager.default.removeItem(at: library.archive)
        try FileManager.default.moveItem(at: away, to: library.archive)
        let back = try await library.scan()
        XCTAssertNil(back.withheld)
        XCTAssertNil(back.withheldMessage)
        assertKept(try await library.detail("One.mp4"))
    }

    func testRemovingManyVideosNeedsAgreement() async throws {
        let library = try Library()
        defer { library.destroy() }
        for index in 0..<30 { try library.write("Clip \(index).mp4") }
        try await library.scan()
        for index in 0..<10 { try library.remove("Clip \(index).mp4") }
        let few = try await library.scan()
        XCTAssertEqual(few.removed, 10, "A small cleanup needs no question.")

        for index in 10..<22 { try library.remove("Clip \(index).mp4") }
        let asked = try await library.scan()
        XCTAssertEqual(asked.withheld, 12)
        XCTAssertTrue(asked.canConfirmRemoval)
        try library.remove("Clip 22.mp4")
        let more = try await library.scan(confirmed: 12)
        XCTAssertEqual(more.withheld, 13, "Agreeing to 12 does not cover a 13th.")
        let agreed = try await library.scan(confirmed: 13)
        XCTAssertEqual(agreed.removed, 13)
        XCTAssertNil(agreed.withheld)
        let left = try await library.store.count()
        XCTAssertEqual(left, 7)
    }

    /// An app that does not know about `withheld` still gets the reason as the scan's error.
    func testTheServerSaysWhyNothingWasRemoved() async throws {
        let library = try Library()
        defer { library.destroy() }
        for index in 0..<14 { try library.write("Clip \(index).mp4") }
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: library.root.appendingPathComponent("data", isDirectory: true),
            token: "test-token", archives: [library.archive.path]
        ))
        server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let client = RemoteIndex(
            baseURL: base, token: "test-token", database: try XCTUnwrap(catalog.libraries.first?.database)
        )
        func rescan(_ confirmed: Int? = nil) async throws -> IndexScanStatus {
            _ = try await client.startRescan(confirmedRemovals: confirmed)
            for _ in 0..<100 {
                let status = try await client.rescanStatus()
                if !status.running { return status }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw StoreError(message: "The rescan did not finish.")
        }
        let first = try await rescan()
        XCTAssertNil(first.error)
        for index in 0..<12 { try library.remove("Clip \(index).mp4") }
        let refused = try await rescan()
        XCTAssertEqual(refused.summary?.withheld, 12)
        XCTAssertTrue(refused.error?.hasPrefix("12 videos are missing") == true)
        let kept = try await client.count()
        XCTAssertEqual(kept, 14)
        let agreed = try await rescan(12)
        XCTAssertNil(agreed.error)
        XCTAssertEqual(agreed.summary?.removed, 12)
    }

    func testAScheduledRescanWaitsForTheLastOne() {
        let now = Date()
        func due(_ start: TimeInterval?, _ finish: TimeInterval?) -> Bool {
            RescanSchedule.isDue(
                lastStart: start.map { now.addingTimeInterval(-$0) },
                lastFinish: finish.map { now.addingTimeInterval(-$0) },
                interval: 100, now: now
            )
        }
        XCTAssertTrue(due(nil, nil), "Never scanned.")
        XCTAssertTrue(due(nil, 100))
        XCTAssertFalse(due(nil, 99), "A restart does not forget the last rescan.")
        XCTAssertFalse(due(50, 500), "One that failed is not tried again at once.")
        XCTAssertFalse(due(500, 50), "One that took long counts from its end.")
        XCTAssertTrue(due(nil, -1_000), "The clock was wrong.")
    }

    /// Nobody can answer a question, so the scheduled rescan adds new videos and keeps the missing ones.
    func testTheServerRescansByItself() async throws {
        let library = try Library()
        defer { library.destroy() }
        for index in 0..<14 { try library.write("Clip \(index).mp4") }
        try library.write("Sub/Deep.mp4")
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: library.root.appendingPathComponent("data", isDirectory: true),
            token: "test-token", archives: [library.archive.path]
        ))
        server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let client = RemoteIndex(
            baseURL: base, token: "test-token", database: try XCTUnwrap(catalog.libraries.first?.database)
        )
        func wait(_ what: String, until done: (IndexScanStatus) async throws -> Bool) async throws {
            for _ in 0..<200 {
                let status = try await client.rescanStatus()
                if !status.running, try await done(status) { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTFail(what)
        }
        // An older app can still turn subfolders off, and that no longer does anything.
        let route = try "/v1/libraries/\(XCTUnwrap(catalog.libraries.first?.database))"
        for (method, path) in [("PUT", "rescan/settings"), ("POST", "rescan")] {
            _ = try await IndexHTTP.send(
                baseURL: base, token: "test-token", method: method, path: "\(route)/\(path)",
                body: Data(#"{"includeSubfolders":false}"#.utf8)
            )
        }
        try await wait("The first rescan did not finish.") { $0.summary != nil }
        let before = try await client.indexRevision()
        XCTAssertEqual(before.videoCount, 15)

        await server.rescanOnSchedule(every: 3_600)
        try library.write("Early.mp4")
        try await Task.sleep(nanoseconds: 300_000_000)
        let early = try await client.count()
        XCTAssertEqual(early, 15, "The last rescan was just now.")

        await server.rescanOnSchedule(every: 0.2)
        try await wait("The new video did not arrive.") { _ in try await client.count() == 16 }
        let after = try await client.indexRevision()
        XCTAssertTrue(after.hasOtherVideos(than: before))
        XCTAssertTrue(after.hasOtherList(than: before))
        XCTAssertFalse(after.hasOtherList(than: after))

        for index in 0..<12 { try library.remove("Clip \(index).mp4") }
        try await wait("The missing videos were not noticed.") { $0.summary?.withheld == 12 }
        let kept = try await client.count()
        XCTAssertEqual(kept, 16)
    }

    /// Nothing else can delete these, so what earlier rescans left behind goes too.
    func testARescanDropsWhatWasStoredForDeletedVideos() async throws {
        let library = try Library()
        defer { library.destroy() }
        for index in 0..<20 { try library.write("Clip \(index) [clip000\(String(format: "%04d", index))].mp4") }
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: library.root.appendingPathComponent("data", isDirectory: true),
            token: "test-token", archives: [library.archive.path]
        ))
        server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let database = try XCTUnwrap(catalog.libraries.first?.database)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: database)
        func rescan() async throws -> IndexScanStatus {
            _ = try await client.startRescan()
            for _ in 0..<100 {
                let status = try await client.rescanStatus()
                if !status.running { return status }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw StoreError(message: "The rescan did not finish.")
        }
        func hasComments(_ youtubeID: String) async throws -> Bool {
            try await client.comments(for: youtubeID) != nil
        }
        _ = try await rescan()

        let rows = try await client.list(matching: "", scope: .all)
        let gone = try XCTUnwrap(rows.first { $0.filename.hasPrefix("Clip 0 ") })
        let kept = try XCTUnwrap(rows.first { $0.filename.hasPrefix("Clip 1 ") })
        let comment = SavedComment(id: "c", author: "Ada", text: "Hello", likeCount: 1, publishedAt: nil)
        for id in ["clip0000000", "clip0000001", "leftover000"] {
            try await client.saveComments(
                youtubeID: id, title: id, channel: "", webpageURL: "", comments: [comment]
            )
        }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for row in [gone, kept] { _ = try await client.saveThumbnail(videoID: row.id, image: png) }
        let folder = library.root.appendingPathComponent("data/thumbnails/\(database)", isDirectory: true)
        // A frame of a video that is long gone, and a file the server did not name.
        try png.write(to: folder.appendingPathComponent("9999-frame.jpg"))
        try png.write(to: folder.appendingPathComponent("9999 notes.jpg"))
        func stored() throws -> Set<String> {
            Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        }

        // Too many are missing at once, so nothing is removed.
        let away = library.root.appendingPathComponent("away", isDirectory: true)
        try FileManager.default.moveItem(at: library.archive, to: away)
        try FileManager.default.createDirectory(at: library.archive, withIntermediateDirectories: true)
        let unmounted = try await rescan()
        XCTAssertEqual(unmounted.summary?.withheld, 20)
        let safe = try await hasComments("clip0000000")
        XCTAssertTrue(safe)
        XCTAssertEqual(try stored().count, 4)
        try FileManager.default.removeItem(at: library.archive)
        try FileManager.default.moveItem(at: away, to: library.archive)

        try library.remove(gone.filename)
        let status = try await rescan()
        XCTAssertEqual(status.summary?.removed, 1)
        let purged = try await hasComments("clip0000000")
        XCTAssertFalse(purged)
        let leftover = try await hasComments("leftover000")
        XCTAssertFalse(leftover)
        let still = try await hasComments("clip0000001")
        XCTAssertTrue(still)
        XCTAssertEqual(try stored(), ["\(kept.id).png", "9999 notes.jpg"])
    }

    func testARenamedVideoKeepsItsProgress() async throws {
        let library = try Library()
        defer { library.destroy() }
        // One is known by its YouTube id, one only by its size and date.
        try library.write("Talk [aaaaaaaaaaa].mp4")
        try library.write("Home movie.mp4", bytes: 70_000)
        try library.write("Other.mp4", bytes: 70_001)
        try await library.scan()
        try await library.startWatching("Talk [aaaaaaaaaaa].mp4")
        try await library.startWatching("Home movie.mp4")
        try library.move("Talk [aaaaaaaaaaa].mp4", to: "Sub/Better name [aaaaaaaaaaa].mp4")
        try library.move("Home movie.mp4", to: "Summer.mp4")
        let summary = try await library.scan()
        XCTAssertEqual(summary.removed, 2)
        assertKept(try await library.detail("Sub/Better name [aaaaaaaaaaa].mp4"))
        assertKept(try await library.detail("Summer.mp4"))
        let other = try await library.detail("Other.mp4")
        XCTAssertEqual(other?.watchStatus, .unwatched)
        XCTAssertEqual(other?.isFavorite, false)
    }

    func testARenamedVideoKeepsItsDownloads() async throws {
        let library = try Library()
        defer { library.destroy() }
        try library.write("Talk [aaaaaaaaaaa].mp4")
        try library.write("Silent [bbbbbbbbbbb].mp4", bytes: 6)
        try library.write("Zebra [ccccccccccc].mp4", bytes: 7)
        try await library.scan()
        let store = library.store
        let images = library.root.appendingPathComponent("thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        func place(_ name: String, _ file: (Int64) -> String) async throws -> (Int64, String) {
            let found = try await library.detail(name)
            let id = try XCTUnwrap(found?.id)
            let path = images.appendingPathComponent(file(id)).path
            try Data(name.utf8).write(to: URL(fileURLWithPath: path))
            return (id, path)
        }
        let (talk, talkImage) = try await place("Talk [aaaaaaaaaaa].mp4") { "\($0).jpg" }
        try await store.saveFetchedTags(videoID: talk, tags: ["Sailing"])
        try await store.assignFetchedThumbnail(videoID: talk, path: talkImage)
        let (silent, frame) = try await place("Silent [bbbbbbbbbbb].mp4") { FrameSnapshot.fileName(videoID: $0) }
        _ = try await store.recordThumbnailMiss(videoID: silent)
        let framed = try await store.assignFrameSnapshot(videoID: silent, path: frame)
        XCTAssertTrue(framed)
        let candidates = try await store.subjectQueue(limit: 10)
        try await store.saveSubjectAssignments(
            [SubjectAssignment(id: talk, subjects: ["Boats"])], candidates: candidates
        )

        try library.move("Talk [aaaaaaaaaaa].mp4", to: "Sub/Better [aaaaaaaaaaa].mp4")
        try library.move("Silent [bbbbbbbbbbb].mp4", to: "Quiet [bbbbbbbbbbb].mp4")
        try await library.scan()

        let found = try await library.detail("Sub/Better [aaaaaaaaaaa].mp4")
        let moved = try XCTUnwrap(found)
        XCTAssertNotEqual(moved.id, talk)
        XCTAssertTrue(moved.tags.contains("Sailing"), "\(moved.tags)")
        let sailing = try await store.list(matching: "sailing", scope: .all)
        XCTAssertEqual(sailing.map(\.id), [moved.id])
        XCTAssertEqual(moved.subjects.map(\.name), ["Boats"])
        let known = try await store.tagFetchExists(videoID: moved.id)
        XCTAssertTrue(known)
        // The old id can be given to another video, so the file goes by the new one.
        let image = try XCTUnwrap(moved.thumbnailPath)
        XCTAssertEqual((image as NSString).lastPathComponent, "\(moved.id).jpg")
        XCTAssertEqual(FileManager.default.contents(atPath: image), Data("Talk [aaaaaaaaaaa].mp4".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: talkImage))
        let quiet = try await library.detail("Quiet [bbbbbbbbbbb].mp4")
        let frames = try await store.frameSnapshots(after: 0)
        XCTAssertEqual(frames.ready.map(\.id), [quiet?.id])
        XCTAssertEqual(frames.ready.first?.thumbnailPath, quiet?.thumbnailPath)
        let queue = try await store.thumbnailFetchQueue()
        XCTAssertEqual(queue.pending.map(\.videoID), ["ccccccccccc"])
    }

    func testAThumbnailCanComeBackAfterTheImageBesideTheVideoIsDeleted() async throws {
        let library = try Library()
        defer { library.destroy() }
        let video = "Clip [aaaaaaaaaaa].mp4"
        try library.write(video)
        try library.write("Clip [aaaaaaaaaaa].jpg")
        try await library.scan()
        let first = try await library.detail(video)
        let id = try XCTUnwrap(first?.id)
        let image = try XCTUnwrap(first?.thumbnailPath)
        XCTAssertTrue(image.hasSuffix("/Clip [aaaaaaaaaaa].jpg"))
        // What the server records when it finds the image itself.
        try await library.store.assignFetchedThumbnail(videoID: id, path: image)

        try library.remove("Clip [aaaaaaaaaaa].jpg")
        let summary = try await library.scan()
        XCTAssertEqual(summary.updated, 1)
        let without = try await library.detail(video)
        XCTAssertNil(without?.thumbnailPath)
        let pending = try await library.store.thumbnailFetchQueue().pending.map(\.id)
        XCTAssertEqual(pending, [id])
        let isFirstMiss = try await library.store.recordThumbnailMiss(videoID: id)
        XCTAssertTrue(isFirstMiss)
        let frames = try await library.store.frameSnapshotQueue().map(\.id)
        XCTAssertEqual(frames, [id])

        try library.write("Clip [aaaaaaaaaaa].png")
        try await library.scan()
        let replaced = try await library.detail(video)
        XCTAssertEqual(replaced?.thumbnailPath?.hasSuffix("/Clip [aaaaaaaaaaa].png"), true)
        let again = try await library.scan()
        XCTAssertEqual(again.unchanged, 1)
    }

    func testARescanLeavesADownloadedThumbnailAlone() async throws {
        let library = try Library()
        defer { library.destroy() }
        try library.write("Clip [aaaaaaaaaaa].mp4")
        try await library.scan()
        let found = try await library.detail("Clip [aaaaaaaaaaa].mp4")
        let id = try XCTUnwrap(found?.id)
        let stored = library.root.appendingPathComponent("thumbnails/\(id).jpg").path
        try await library.store.assignFetchedThumbnail(videoID: id, path: stored)
        let summary = try await library.scan()
        XCTAssertEqual(summary.unchanged, 1)
        let after = try await library.detail("Clip [aaaaaaaaaaa].mp4")
        XCTAssertEqual(after?.thumbnailPath, stored)
        let pending = try await library.store.thumbnailFetchQueue().pending
        XCTAssertEqual(pending, [])
    }

    func testAnotherCopyKeepsItsOwnTags() async throws {
        let library = try Library()
        defer { library.destroy() }
        try library.write("Talk [aaaaaaaaaaa].mp4")
        try library.write("Talk [aaaaaaaaaaa].mkv", bytes: 9)
        try await library.scan()
        for (name, tag) in [("Talk [aaaaaaaaaaa].mp4", "Older"), ("Talk [aaaaaaaaaaa].mkv", "Newer")] {
            let found = try await library.detail(name)
            try await library.store.saveFetchedTags(videoID: try XCTUnwrap(found?.id), tags: [tag])
        }
        try library.remove("Talk [aaaaaaaaaaa].mp4")
        try await library.scan()
        let kept = try await library.detail("Talk [aaaaaaaaaaa].mkv")
        XCTAssertEqual(kept?.tags, ["Newer"])
    }

    func testUnfinishedDownloadsAreLeftOut() async throws {
        let library = try Library()
        defer { library.destroy() }
        let kept = ["Talk [aaaaaaaaaaa].mkv", "Lens f1.8.mp4", "Temp.mp4", "Part.f1.mp4"]
        for name in kept + [
            "New [bbbbbbbbbbb].f137.mp4", "New [bbbbbbbbbbb].f251-drc.webm", "New [bbbbbbbbbbb].temp.mkv",
        ] { try library.write(name) }
        let summary = try await library.scan()
        XCTAssertEqual(summary.videosFound, kept.count)
        for name in kept {
            let found = try await library.detail(name)
            XCTAssertNotNil(found, name)
        }
    }

    func testReorganizingTheWholeArchiveNeedsNoAgreement() async throws {
        let library = try Library()
        defer { library.destroy() }
        for index in 0..<15 { try library.write("Clip [aaaaaaaaa\(index + 10)].mp4") }
        try await library.scan()
        for index in 0..<15 { try library.move("Clip [aaaaaaaaa\(index + 10)].mp4", to: "Sub/\(index) [aaaaaaaaa\(index + 10)].mp4") }
        let summary = try await library.scan()
        XCTAssertNil(summary.withheld)
        XCTAssertEqual(summary.removed, 15)
    }

    func testDeletingAnUnmarkedCopyLeavesItsProgressToTheOther() async throws {
        let library = try Library()
        defer { library.destroy() }
        try library.write("Talk [aaaaaaaaaaa].mp4")
        try library.write("Talk [aaaaaaaaaaa].mkv", bytes: 9)
        try await library.scan()
        try await library.startWatching("Talk [aaaaaaaaaaa].mp4")
        try library.remove("Talk [aaaaaaaaaaa].mp4")
        try await library.scan()
        assertKept(try await library.detail("Talk [aaaaaaaaaaa].mkv"))
    }

    /// One copy is deleted, nobody rescans, and then the other one is marked.
    func testTheLastCopyIsNeverListedForDeletion() async throws {
        let library = try Library()
        defer { library.destroy() }
        try library.write("Talk [aaaaaaaaaaa].mp4")
        try library.write("Talk [aaaaaaaaaaa].mkv", bytes: 9)
        try await library.scan()
        let found = try await library.detail("Talk [aaaaaaaaaaa].mkv")
        try await library.store.setDuplicateMarks([try XCTUnwrap(found?.id)], marked: true)
        func list() async throws -> DuplicateFileList {
            let groups = DuplicateFinder.groups(try await library.store.duplicateCandidates())
            return DuplicateFiles.list(groups: groups, archive: library.archive.path, archiveFolder: nil)
        }
        let safe = try await list()
        XCTAssertEqual(safe.files, 1)
        try library.remove("Talk [aaaaaaaaaaa].mp4")
        let last = try await list()
        XCTAssertEqual(last.commands, "")
        XCTAssertTrue(last.skipped.first?.contains("copy you keep is missing") == true)
    }
}
