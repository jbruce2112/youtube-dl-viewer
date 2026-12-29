import XCTest
@testable import YouTubeDLViewerCore

final class LibraryBackupTests: XCTestCase {
    private let day: TimeInterval = 24 * 60 * 60
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let databaseName = LibraryPath.databaseFileName(for: "/made-up/archive")
    private var root = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("libraries"), withIntermediateDirectories: true
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private var backup: LibraryBackup { LibraryBackup(root: root, database: databaseName) }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backup.directory.path)) ?? []).sorted()
    }

    private func addVideo(_ title: String, to path: String) throws {
        let connection = try SQLiteConnection(path: path)
        defer { connection.close() }
        try connection.exec(
            "INSERT INTO videos (path, filename, title, indexed_at) VALUES ('/tmp/\(title).mp4', '\(title).mp4', '\(title)', 1)"
        )
    }

    func testACopyTakenWhileTheLibraryIsOpenHasTheNewestChangesAndCanBeRestored() async throws {
        let store = try LibraryStore(path: backup.database.path)
        try addVideo("Alpha", to: backup.database.path)
        let rows = try await store.list(matching: "", scope: .all)
        let id = try XCTUnwrap(rows.first?.id)
        try await store.setFavorite(videoID: id, isFavorite: true)
        // The change is still only in the -wal file, where a plain copy of the database would miss it.
        let wal = try Data(contentsOf: URL(fileURLWithPath: backup.database.path + "-wal"))
        XCTAssertFalse(wal.isEmpty)

        let made = try backup.make(.daily, now: start)
        let copy = try XCTUnwrap(made)
        XCTAssertEqual(files(), [copy.lastPathComponent])
        try await store.setFavorite(videoID: id, isFavorite: false)
        await store.close()

        // The steps in docs/index-server.md.
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: backup.database.path + suffix)
        }
        try FileManager.default.copyItem(at: copy, to: backup.database)
        let restored = try LibraryStore(path: backup.database.path)
        let favorites = try await restored.list(matching: "Alpha", scope: .all, favoritesOnly: true)
        XCTAssertEqual(favorites.map(\.title), ["Alpha"])
        await restored.close()
    }

    func testOnlyTheNewestSevenDailyCopiesStay() async throws {
        await (try LibraryStore(path: backup.database.path)).close()
        try addVideo("Alpha", to: backup.database.path)
        try backup.make(.beforeUpgrade, now: start)
        let other = backup.directory.appendingPathComponent("my own copy.sqlite")
        try Data("mine".utf8).write(to: other)
        for number in 0..<9 {
            try backup.make(.daily, now: start.addingTimeInterval(Double(number) * day))
        }
        XCTAssertEqual(backup.dates(.daily), (2..<9).reversed().map { start.addingTimeInterval(Double($0) * day) })
        XCTAssertEqual(backup.dates(.beforeUpgrade), [start])
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))

        // A clock that went back must not cost the copy just made.
        let earlier = start.addingTimeInterval(-day)
        try backup.make(.daily, now: earlier)
        XCTAssertEqual(backup.dates(.daily).count, 7)
        XCTAssertTrue(backup.dates(.daily).contains(earlier))
    }

    func testAFailedCopyLeavesTheOlderOnes() async throws {
        await (try LibraryStore(path: backup.database.path)).close()
        for number in 1...200 { try addVideo("Video \(number)", to: backup.database.path) }
        for number in 0..<7 {
            try backup.make(.daily, now: start.addingTimeInterval(Double(number) * day))
        }
        let before = files()

        // Damage every page after the first few.
        let healthy = try Data(contentsOf: backup.database)
        var damaged = healthy
        for offset in stride(from: 8 * 4096, to: damaged.count, by: 512) {
            damaged.replaceSubrange(offset..<(offset + 64), with: Data(repeating: 0xA5, count: 64))
        }
        try damaged.write(to: backup.database)
        XCTAssertThrowsError(try backup.make(.daily, now: start.addingTimeInterval(8 * day)))
        XCTAssertEqual(files(), before)

        try FileManager.default.removeItem(at: backup.database)
        XCTAssertThrowsError(try backup.make(.daily, now: start.addingTimeInterval(8 * day)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.database.path))
        XCTAssertEqual(files(), before)
    }

    func testAnEmptyLibraryIsNotCopied() async throws {
        await (try LibraryStore(path: backup.database.path)).close()
        XCTAssertNil(try backup.make(.daily, now: start))
        XCTAssertEqual(files(), [])
    }

    func testACopyIsDueOnceADayAndAFailedOneAfterAnHour() {
        func due(_ copies: [TimeInterval], attempt: TimeInterval? = nil) -> Bool {
            LibraryBackup.isDue(
                copies: copies.map { start.addingTimeInterval($0) },
                lastAttempt: attempt.map { start.addingTimeInterval($0) },
                now: start
            )
        }
        XCTAssertTrue(due([]))
        XCTAssertFalse(due([-day + 1]))
        XCTAssertTrue(due([-day]))
        XCTAssertFalse(due([], attempt: -60))
        XCTAssertTrue(due([], attempt: -60 * 60))
        // Copies dated in the future neither hold one back nor hide a recent one.
        XCTAssertTrue(due([day]))
        XCTAssertFalse(due([day, -60]))
    }

    func testABackupIsOverdueOnlyWhenTheScheduleHadTimeForOne() {
        func overdue(copy: TimeInterval? = nil, success: TimeInterval? = nil, running: TimeInterval? = nil) -> Bool {
            func date(_ offset: TimeInterval?) -> Date? { offset.map { start.addingTimeInterval($0) } }
            return LibraryBackup.isOverdue(
                lastCopy: date(copy), lastSuccess: date(success), running: date(running), now: start
            )
        }
        let hour: TimeInterval = 60 * 60
        XCTAssertFalse(overdue())
        XCTAssertFalse(overdue(copy: -day - hour, running: -9 * day))
        XCTAssertTrue(overdue(copy: -day - hour - 1, running: -9 * day))
        XCTAssertTrue(overdue(running: -2 * day))
        // The server was off for a week and has just started.
        XCTAssertFalse(overdue(copy: -7 * day, running: -5))
        // An empty library is looked at every hour and leaves no copy.
        XCTAssertFalse(overdue(success: -hour, running: -9 * day))
    }

    func testTheAppsAreToldAboutTheLastBackupAndAFailedOne() async throws {
        await (try LibraryStore(path: backup.database.path)).close()
        try addVideo("Alpha", to: backup.database.path)
        // A file where the folder belongs makes every copy fail.
        let blocked = root.appendingPathComponent(LibraryBackup.folderName)
        try Data().write(to: blocked)

        func report(until ready: (LibraryStats.Backup) -> Bool) async throws -> LibraryStats.Backup {
            let server = try IndexServer(options: IndexServerOptions(
                dataRoot: root, token: "test-token", archives: ["/made-up/archive"]
            ))
            server.start()
            defer { server.stop() }
            let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
            let client = RemoteIndex(baseURL: base, token: "test-token", database: databaseName)
            let before = try await client.stats().backup
            XCTAssertNil(before?.warning)
            await server.backUpOnSchedule()
            var latest = LibraryStats.Backup()
            for _ in 0..<400 {
                let stats = try await client.stats()
                latest = try XCTUnwrap(stats.backup)
                if ready(latest) { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            return latest
        }

        let failed = try await report { $0.failedAt != nil }
        XCTAssertNil(failed.lastCopy)
        XCTAssertFalse(failed.overdue)
        XCTAssertEqual(failed.line, "No backup yet")
        XCTAssertFalse(try XCTUnwrap(failed.failure).isEmpty)
        XCTAssertTrue(try XCTUnwrap(failed.warning).contains("failed. \(failed.failure ?? "?") The server will try again."))

        try FileManager.default.removeItem(at: blocked)
        let good = try await report { $0.lastCopy != nil }
        XCTAssertEqual(good.lastCopy, backup.dates(.daily).first)
        XCTAssertTrue(good.line.hasPrefix("Last backup: "))
        XCTAssertNil(good.warning)
    }

    func testABackupReportIsOptionalAndSaysWhatIsWrong() throws {
        let old = try IndexJSON.value(LibraryStats.self, from: IndexJSON.data(LibraryStats()))
        XCTAssertNil(old.backup)
        XCTAssertFalse(String(decoding: try IndexJSON.data(LibraryStats()), as: UTF8.self).contains("backup"))
        XCTAssertNil(LibraryStats.Backup(lastCopy: start).warning)
        XCTAssertEqual(
            LibraryStats.Backup(lastCopy: start, overdue: true).warning,
            "The daily backup is late. The server's log may say why."
        )
    }

    func testOnlyAnOlderLibraryNeedsAnUpgrade() async throws {
        let path = backup.database.path
        XCTAssertFalse(try SQLiteConnection.libraryNeedsUpgrade(path: path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        await (try LibraryStore(path: path)).close()
        XCTAssertFalse(try SQLiteConnection.libraryNeedsUpgrade(path: path))

        func change(_ sql: String) throws {
            let connection = try SQLiteConnection(path: path)
            defer { connection.close() }
            try connection.exec(sql)
        }
        try change("DROP TABLE library_setting")
        XCTAssertTrue(try SQLiteConnection.libraryNeedsUpgrade(path: path))
        await (try LibraryStore(path: path)).close()
        XCTAssertFalse(try SQLiteConnection.libraryNeedsUpgrade(path: path))
        try change("PRAGMA user_version = 5")
        XCTAssertTrue(try SQLiteConnection.libraryNeedsUpgrade(path: path))
        try change("PRAGMA user_version = 99")
        XCTAssertFalse(try SQLiteConnection.libraryNeedsUpgrade(path: path))
    }

    func testTheServerCopiesALibraryBeforeItsUpgradeAndThenDaily() async throws {
        let path = backup.database.path
        await (try LibraryStore(path: path)).close()
        try addVideo("Alpha", to: path)
        let connection = try SQLiteConnection(path: path)
        try connection.exec("DROP TABLE library_setting")
        connection.close()

        // No archive folder is needed, because nothing here scans.
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: root, token: "test-token", archives: ["/made-up/archive"]
        ))
        server.start()
        defer { server.stop() }
        await server.backUpOnSchedule()
        for _ in 0..<400 where backup.dates(.daily).isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(backup.dates(.daily).count, 1)
        XCTAssertEqual(backup.dates(.beforeUpgrade).count, 1)
        let old = try XCTUnwrap(files().first { $0.hasPrefix("before-upgrade-") })
        XCTAssertTrue(try SQLiteConnection.libraryNeedsUpgrade(path: backup.directory.appendingPathComponent(old).path))
        let daily = try XCTUnwrap(files().first { $0.hasPrefix("daily-") })
        XCTAssertFalse(try SQLiteConnection.libraryNeedsUpgrade(path: backup.directory.appendingPathComponent(daily).path))
    }
}
