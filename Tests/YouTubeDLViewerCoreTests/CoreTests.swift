import XCTest
@testable import YouTubeDLViewerCore

final class LibraryPathTests: XCTestCase {
    func testPrivatePrefixesShareAnIdentity() {
        XCTAssertEqual(
            LibraryPath.normalize("/private/var/folders/abc"),
            LibraryPath.normalize("/var/folders/abc")
        )
        XCTAssertEqual(
            LibraryPath.databaseFileName(for: "/private/tmp/archive"),
            LibraryPath.databaseFileName(for: "/tmp/archive")
        )
        XCTAssertEqual(LibraryPath.normalize("/Volumes/Media/youtube/"), "/Volumes/Media/youtube")
    }

    func testRelativeDirectory() {
        XCTAssertEqual(
            LibraryPath.relativeDirectory(filePath: "/Volumes/Media/youtube/a.mp4", rootPath: "/Volumes/Media/youtube"),
            ""
        )
        XCTAssertEqual(
            LibraryPath.relativeDirectory(
                filePath: "/Volumes/Media/youtube/Music/a.mp4",
                rootPath: "/Volumes/Media/youtube"
            ),
            "Music"
        )
    }
}

final class FormatTests: XCTestCase {
    func testDuration() {
        XCTAssertEqual(Format.duration(nil), "—")
        XCTAssertEqual(Format.duration(-1), "—")
        XCTAssertEqual(Format.duration(0), "0:00")
        XCTAssertEqual(Format.duration(65), "1:05")
        XCTAssertEqual(Format.duration(212), "3:32")
        XCTAssertEqual(Format.duration(3661), "1:01:01")
    }

    func testUploadDateSortKey() {
        let dated = Format.sortDate(uploadDate: "20091025", fileMTime: 10)
        XCTAssertEqual(dated.label, "2009-10-25")
        XCTAssertTrue(dated.isUploadDate)
        let fallback = Format.sortDate(uploadDate: nil, fileMTime: Date(timeIntervalSince1970: 1_700_000_000).timeIntervalSince1970)
        XCTAssertFalse(fallback.isUploadDate)
        XCTAssertEqual(fallback.label.count, 10)
    }
}

final class SearchQueryTests: XCTestCase {
    func testEmptyAndPrefixes() {
        XCTAssertNil(SearchQuery.matchExpression(for: "   ", scope: .all))
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "rick  astley", scope: .all),
            #""rick"* AND "astley"*"#
        )
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "zebra", scope: .filename),
            #"filename : "zebra"*"#
        )
    }

    func testMetadataScopeOmitsFilename() {
        let expression = SearchQuery.matchExpression(for: "parrot", scope: .metadata)
        XCTAssertEqual(
            expression,
            #"(title : "parrot"* OR uploader : "parrot"* OR channel : "parrot"* OR description : "parrot"* OR tags : "parrot"* OR video_id : "parrot"* OR playlist : "parrot"* OR upload_date : "parrot"*)"#
        )
    }

    func testPhrasesQuotesAndYouTubeURLs() {
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "\"quantum bananas\"", scope: .all),
            #""quantum bananas""#
        )
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "say \"hello\"", scope: .all),
            #""say"* AND "hello""#
        )
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=abc", scope: .filename),
            #""dQw4w9WgXcQ""#
        )
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "https://youtu.be/dQw4w9WgXcQ", scope: .metadata),
            #""dQw4w9WgXcQ""#
        )
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "https://www.youtube.com/shorts/dQw4w9WgXcQ", scope: .all),
            #""dQw4w9WgXcQ""#
        )
        XCTAssertEqual(SearchQuery.matchExpression(for: "dQw4w9WgXcQ", scope: .all), #""dQw4w9WgXcQ""#)
    }
}

final class MetadataTests: XCTestCase {
    func testFilenameTitleAndID() {
        XCTAssertEqual(Metadata.videoID(fromFilename: "Hello [dQw4w9WgXcQ].mp4"), "dQw4w9WgXcQ")
        XCTAssertEqual(Metadata.titleFromFilename("Hello [dQw4w9WgXcQ].mp4"), "Hello")
        XCTAssertEqual(Metadata.titleFromFilename("Keep [this] Title [abcdefghijk].webm"), "Keep [this] Title")
        XCTAssertNil(Metadata.videoID(fromFilename: "No Bracket.mkv"))
        XCTAssertEqual(Metadata.titleFromFilename("No Bracket.mkv"), "No Bracket")
    }

    func testInfoJSONAcceptsLooseTypes() throws {
        let json = """
        {
          "id": "abc123XYZ_- ",
          "fulltitle": "  Spaced  ",
          "uploader": "Ada",
          "upload_date": 20091025,
          "duration": 90,
          "view_count": 12.0,
          "tags": ["one", "one", 3],
          "categories": ["Science"],
          "playlist_title": "Lectures",
          "webpage_url": "https://www.youtube.com/watch?v=abcdefghijk",
          "extractor_key": "Youtube",
          "description": "Line one"
        }
        """.data(using: .utf8)!
        // The id above has a trailing space and is longer than a YouTube id; the cleaner trims it.
        let parsed = try XCTUnwrap(Metadata.parse(data: Data("\u{feff}".utf8) + json))
        XCTAssertEqual(parsed.videoID, "abc123XYZ_-")
        XCTAssertEqual(parsed.title, "Spaced")
        XCTAssertEqual(parsed.uploadDate, "20091025")
        XCTAssertEqual(parsed.duration, 90)
        XCTAssertEqual(parsed.viewCount, 12)
        XCTAssertEqual(parsed.tags, ["one", "3", "Science"])
        XCTAssertEqual(parsed.playlist, "Lectures")
        XCTAssertEqual(parsed.videoDescription, "Line one")
        XCTAssertTrue(Metadata.isYouTubeExtractor(parsed.extractor))
        XCTAssertFalse(Metadata.isYouTubeExtractor("Vimeo"))
    }

    func testMalformedJSON() {
        XCTAssertNil(Metadata.parse(data: Data("{".utf8)))
    }
}

final class LibraryScannerTests: XCTestCase {
    func testScanIndexesMetadataAndScopesSearch() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }

        try harness.write("zebra-file [ddddddddddd].mp4", "video")
        try harness.write("zebra-file [ddddddddddd].jpg", "not really a jpeg")
        try harness.write("zebra-file [ddddddddddd].info.json", """
        {
          "id": "ddddddddddd",
          "title": "Emerald Lecture",
          "description": "He said \\"quantum bananas\\" while discussing parrot habitat.",
          "channel": "Ada Lovelace",
          "uploader": "Ada",
          "upload_date": "20091025",
          "duration": 212,
          "view_count": 42,
          "tags": ["physics"],
          "categories": ["Education"],
          "playlist_title": "Autumn Term",
          "webpage_url": "https://www.youtube.com/watch?v=ddddddddddd",
          "extractor_key": "Youtube"
        }
        """)
        try harness.write("Lecture Notes.mp4", "video")
        try harness.write("Lecture Notes.description", "A sidecar description about archival tape.")
        try harness.write("nested/Keep [this] Title [abcdefghijk].webm", "video")
        try harness.write("notes.txt", "ignore me")
        try harness.write("Bad [zzzzzzzzzz1].webm", "video")
        try harness.write("Bad [zzzzzzzzzz1].info.json", "{")
        try harness.write("Other Site [eeeeeeeeeee].mkv", "video")
        try harness.write("Other Site [eeeeeeeeeee].info.json", """
        {"id":"12345","title":"Vimeo Clip","extractor_key":"Vimeo"}
        """)

        let first = try await harness.scan()
        XCTAssertEqual(first.videosFound, 5)
        XCTAssertEqual(first.updated, 5)
        XCTAssertEqual(first.unchanged, 0)
        XCTAssertEqual(first.removed, 0)
        XCTAssertTrue(first.pruned)
        let indexed = try await harness.count()
        XCTAssertEqual(indexed, 5)

        let second = try await harness.scan()
        XCTAssertEqual(second.updated, 0)
        XCTAssertEqual(second.unchanged, 5)
        XCTAssertEqual(second.removed, 0)

        let emerald = try await harness.rows(matching: "parrot", scope: .metadata)
        XCTAssertEqual(emerald.map(\.title), ["Emerald Lecture"])
        let parrotInFilename = try await harness.rows(matching: "parrot", scope: .filename)
        XCTAssertTrue(parrotInFilename.isEmpty)
        let zebraFile = try await harness.rows(matching: "zebra", scope: .filename)
        XCTAssertEqual(zebraFile.map(\.title), ["Emerald Lecture"])
        let zebraMeta = try await harness.rows(matching: "zebra", scope: .metadata)
        XCTAssertTrue(zebraMeta.isEmpty)
        let phrase = try await harness.rows(matching: "\"quantum bananas\"", scope: .all)
        XCTAssertEqual(phrase.count, 1)
        let bjorkMiss = try await harness.rows(matching: "bjork", scope: .all)
        XCTAssertEqual(bjorkMiss.count, 0)
        let pasted = try await harness.rows(matching: "https://youtu.be/ddddddddddd", scope: .filename)
        XCTAssertEqual(pasted.map(\.videoID), ["ddddddddddd"])
        let lovelace = try await harness.rows(matching: "lovelace", scope: .metadata)
        XCTAssertEqual(lovelace.count, 1)
        let archival = try await harness.rows(matching: "archival", scope: .metadata)
        XCTAssertEqual(archival.map(\.title), ["Lecture Notes"])
        let physics = try await harness.rows(matching: "physics", scope: .metadata)
        XCTAssertEqual(physics.count, 1)
        let education = try await harness.rows(matching: "education", scope: .metadata)
        XCTAssertEqual(education.count, 1)

        let detail = try await harness.detail(emerald[0].id)
        XCTAssertEqual(detail.uploadDate, "20091025")
        XCTAssertEqual(detail.channel, "Ada Lovelace")
        XCTAssertEqual(emerald[0].dateLabel, "2009-10-25")
        XCTAssertTrue(emerald[0].dateIsUploadDate)
        XCTAssertEqual(emerald[0].durationLabel, "3:32")
        XCTAssertEqual(detail.playlist, "Autumn Term")
        XCTAssertEqual(detail.tags, ["physics", "Education"])
        XCTAssertEqual(detail.viewCount, 42)
        XCTAssertEqual(detail.webpageURL, "https://www.youtube.com/watch?v=ddddddddddd")
        XCTAssertTrue(detail.hasInfoJSON)
        XCTAssertEqual(detail.thumbnailPath?.hasSuffix("zebra-file [ddddddddddd].jpg"), true)

        let notes = try await harness.rows(matching: "Lecture Notes", scope: .filename)
        let notesDetail = try await harness.detail(notes[0].id)
        XCTAssertFalse(notesDetail.hasInfoJSON)
        XCTAssertTrue(notesDetail.videoDescription.contains("archival tape"))

        let nested = try await harness.rows(matching: "Reykjavik", scope: .all)
        // Nested file has no metadata in this fixture; title comes from the filename.
        XCTAssertEqual(nested.count, 0)
        let byFile = try await harness.rows(matching: "abcdefghijk", scope: .all)
        XCTAssertEqual(byFile.count, 1)
        let nestedDetail = try await harness.detail(byFile[0].id)
        XCTAssertEqual(nestedDetail.relativeDirectory, "nested")
        XCTAssertEqual(nestedDetail.title, "Keep [this] Title")
        XCTAssertEqual(nestedDetail.videoID, "abcdefghijk")
        XCTAssertEqual(nestedDetail.webpageURL, "https://www.youtube.com/watch?v=abcdefghijk")

        let bad = try await harness.rows(matching: "Bad", scope: .filename)
        let badDetail = try await harness.detail(bad[0].id)
        XCTAssertFalse(badDetail.hasInfoJSON)
        XCTAssertEqual(badDetail.title, "Bad")
        XCTAssertEqual(badDetail.videoID, "zzzzzzzzzz1")

        let vimeo = try await harness.rows(matching: "Vimeo", scope: .metadata)
        XCTAssertEqual(vimeo.count, 1)
        let vimeoDetail = try await harness.detail(vimeo[0].id)
        XCTAssertNil(vimeoDetail.webpageURL)

        let topOnly = try await harness.scan(subfolders: false)
        XCTAssertEqual(topOnly.videosFound, 4)
        XCTAssertEqual(topOnly.removed, 1)
        let topCount = try await harness.count()
        XCTAssertEqual(topCount, 4)

        try harness.write("zebra-file [ddddddddddd].info.json", """
        {"id":"ddddddddddd","title":"Emerald Lecture","description":"brand new comet fact","extractor_key":"Youtube"}
        """)
        let refreshed = try await harness.scan(subfolders: false)
        XCTAssertEqual(refreshed.updated, 1)
        let comet = try await harness.rows(matching: "comet", scope: .metadata)
        XCTAssertEqual(comet.count, 1)

        try harness.remove("Lecture Notes.mp4")
        let pruned = try await harness.scan(subfolders: false)
        XCTAssertEqual(pruned.removed, 1)
        let archivalGone = try await harness.rows(matching: "archival", scope: .all)
        XCTAssertTrue(archivalGone.isEmpty)

        let session = ScanSession()
        session.cancel()
        let stopped = try await harness.scan(session: session)
        XCTAssertTrue(stopped.cancelled)
        XCTAssertEqual(stopped.removed, 0)
        let surviving = try await harness.store.count()
        XCTAssertGreaterThan(surviving, 0)

        await harness.store.close()
    }

    func testMissingFolderDoesNotWipeTheIndex() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Clip.mp4", "video")
        _ = try await harness.scan()
        let beforeMissing = try await harness.count()
        XCTAssertEqual(beforeMissing, 1)

        let missing = harness.archive.appendingPathComponent("no-such-folder", isDirectory: true)
        do {
            _ = try await harness.scan(root: missing)
            XCTFail("Expected the missing folder to fail")
        } catch {
            XCTAssertTrue(error is ScanError)
        }
        let afterMissing = try await harness.count()
        XCTAssertEqual(afterMissing, 1)
        await harness.store.close()
    }

    func testEmptyReadableFolderClearsTheIndex() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Clip.mp4", "video")
        _ = try await harness.scan()
        try harness.remove("Clip.mp4")
        let summary = try await harness.scan()
        XCTAssertEqual(summary.videosFound, 0)
        XCTAssertEqual(summary.removed, 1)
        let cleared = try await harness.count()
        XCTAssertEqual(cleared, 0)
        let info = try await harness.store.scanInfo()
        XCTAssertNotNil(info.finishedAt)
        await harness.store.close()
    }

    func testDiacriticsAndQuotedTitle() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("concert.mp4", "video")
        try harness.write("concert.info.json", """
        {"id":"concert1234","title":"Björk — Live","description":"Say \\"hello\\" today","extractor_key":"Youtube"}
        """)
        _ = try await harness.scan()
        let folded = try await harness.rows(matching: "bjork", scope: .metadata)
        XCTAssertEqual(folded.count, 1)
        let accented = try await harness.rows(matching: "Björk", scope: .all)
        XCTAssertEqual(accented.count, 1)
        let quoted = try await harness.rows(matching: "\"hello\"", scope: .metadata)
        XCTAssertEqual(quoted.count, 1)
        await harness.store.close()
    }
}

private final class TestHarness {
    let root: URL
    let store: LibraryStore
    var archive: URL { root.appendingPathComponent("archive", isDirectory: true) }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-\(UUID().uuidString)", isDirectory: true)
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        store = try LibraryStore(path: root.appendingPathComponent("index.sqlite").path)
    }

    func write(_ relative: String, _ contents: String) throws {
        let url = archive.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    func remove(_ relative: String) throws {
        try FileManager.default.removeItem(at: archive.appendingPathComponent(relative))
    }

    func scan(subfolders: Bool = true, session: ScanSession = ScanSession(), root: URL? = nil) async throws -> ScanSummary {
        try await LibraryScanner.scan(
            root: root ?? archive,
            includeSubfolders: subfolders,
            store: store,
            session: session,
            progress: { _ in }
        )
    }

    func rows(matching query: String, scope: SearchScope) async throws -> [VideoListRow] {
        try await store.list(matching: query, scope: scope)
    }

    func count() async throws -> Int {
        try await store.count()
    }

    func detail(_ id: Int64) async throws -> VideoDetail {
        let value = try await store.detail(id: id)
        return try XCTUnwrap(value)
    }

    func destroy() {
        try? FileManager.default.removeItem(at: root)
    }
}

