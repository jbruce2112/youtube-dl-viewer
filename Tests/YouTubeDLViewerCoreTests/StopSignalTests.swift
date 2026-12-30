import XCTest
@testable import YouTubeDLViewerCore

/// Starts the real server program, because the signal handling is part of it and not of the library.
final class StopSignalTests: XCTestCase {
    func testTheServerStopsWhenAskedAndClosesItsDatabase() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-stop-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("video".utf8).write(to: archive.appendingPathComponent("Clip.mp4"))

        let server = Process()
        // Beside the test bundle on a Mac. On Linux the bundle is the build folder itself.
        let bundle = Bundle(for: StopSignalTests.self).bundleURL
        server.executableURL = try XCTUnwrap(
            [bundle, bundle.deletingLastPathComponent()]
                .map { $0.appendingPathComponent("YouTubeDLIndexServer") }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) },
            "Build the server before this test."
        )
        server.environment = [
            "INDEX_CONFIG": root.appendingPathComponent("config.json").path,
            "INDEX_DATA_ROOT": data.path,
            "INDEX_LISTEN_HOST": "127.0.0.1",
            "INDEX_LISTEN_PORT": "0",
            "INDEX_TOKEN": "test-token",
            "INDEX_ARCHIVES": archive.path,
            "INDEX_YTDLP": "off",
            "LD_LIBRARY_PATH": ProcessInfo.processInfo.environment["LD_LIBRARY_PATH"] ?? "",
        ]
        let output = Pipe()
        server.standardOutput = output
        try server.run()
        defer { if server.isRunning { kill(server.processIdentifier, SIGKILL) } }

        var text = ""
        while !text.contains("Library data:") {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty else { return XCTFail("The server did not start. \(text)") }
            text += String(decoding: chunk, as: UTF8.self)
        }
        let line = try XCTUnwrap(text.split(separator: "\n").first { $0.hasPrefix("Index server listening") })
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(line.split(separator: ":").last ?? "")"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let database = try XCTUnwrap(catalog.libraries.first?.database)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: database)
        _ = try await client.startRescan()
        var count = 0
        for _ in 0..<100 where count == 0 {
            try await Task.sleep(nanoseconds: 50_000_000)
            count = try await client.count()
        }
        XCTAssertEqual(count, 1)
        let file = data.appendingPathComponent("libraries/\(database)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path + "-wal"))

        let asked = Date()
        kill(server.processIdentifier, SIGTERM)
        while server.isRunning, Date().timeIntervalSince(asked) < 10 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(server.isRunning)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 4)
        guard !server.isRunning else { return }
        XCTAssertEqual(server.terminationReason, .exit)
        XCTAssertEqual(server.terminationStatus, 0)
        // Closing moves everything from the "-wal" file into the database. The file itself stays on a Mac.
        let copy = root.appendingPathComponent("copy.sqlite")
        try FileManager.default.copyItem(at: file, to: copy)
        let closed = try SQLiteConnection(path: copy.path)
        defer { closed.close() }
        XCTAssertEqual(try closed.queryInt64("SELECT count(*) FROM videos"), 1)
    }
}
