import XCTest
@testable import YouTubeDLViewerCore

final class IndexServerTests: XCTestCase {
    func testLibraryRoundTripStaysOnTheServer() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-index-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let dataRoot = root.appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data("video".utf8).write(to: archive.appendingPathComponent("Talk [dQw4w9WgXcQ].mkv"))
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: dataRoot,
            token: "test-token",
            listenHost: "127.0.0.1",
            listenPort: 0
        ))
        server.start()
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let created = try await IndexDirectory.createLibrary(
            baseURL: base,
            token: "test-token",
            archivePath: archive.path,
            playbackURL: "smb://user:secret@host.local/media/videos"
        )
        XCTAssertEqual(created.playbackURL, "smb://host.local/media/videos")
        XCTAssertFalse(created.keyConfigured)

        let client = RemoteIndex(baseURL: base, token: "test-token", database: created.database)
        let started = try await client.startRescan(includeSubfolders: true)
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
}
