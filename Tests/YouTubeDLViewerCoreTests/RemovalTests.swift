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
        func scan(subfolders: Bool = true, confirmed: Int = 0) async throws -> ScanSummary {
            try await LibraryScanner.scan(
                root: archive, includeSubfolders: subfolders, confirmedRemovals: confirmed,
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
            _ = try await client.startRescan(includeSubfolders: true, confirmedRemovals: confirmed)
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

    func testAScanWithoutSubfoldersLeavesTheirVideos() async throws {
        let library = try Library()
        defer { library.destroy() }
        for (index, name) in ["Top.mp4", "Gone.mp4", "Sub/Deep.mp4", "Moves.mp4"].enumerated() {
            try library.write(name, bytes: 70_000 + index)
        }
        try await library.scan()
        try await library.startWatching("Sub/Deep.mp4")
        try await library.startWatching("Moves.mp4")
        try library.remove("Gone.mp4")
        try library.move("Moves.mp4", to: "Sub/Moved.mp4")

        let top = try await library.scan(subfolders: false)
        XCTAssertEqual(top.removed, 1)
        assertKept(try await library.detail("Sub/Deep.mp4"))
        try await library.scan()
        assertKept(try await library.detail("Sub/Deep.mp4"))
        assertKept(try await library.detail("Sub/Moved.mp4"))
        let count = try await library.store.count()
        XCTAssertEqual(count, 3)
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
