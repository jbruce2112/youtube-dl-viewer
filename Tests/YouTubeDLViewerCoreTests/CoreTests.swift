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

    func testIndexedPathKeepsTheSharedArchivePrefix() {
        let stored = LibraryPath.indexedPath(
            localPath: "/private/var/mobile/Containers/X/youtube-dl/Music/Live.webm",
            readRoot: "/var/mobile/Containers/X/youtube-dl",
            storedRoot: "/Volumes/media/videos/youtube-dl"
        )
        XCTAssertEqual(stored, "/Volumes/media/videos/youtube-dl/Music/Live.webm")
        let local = LibraryPath.localPath(
            storedPath: "/Volumes/media/videos/youtube-dl/Music/Live.webm",
            storedRoot: "/Volumes/media/videos/youtube-dl/",
            localRoot: "/private/var/mobile/Containers/X/youtube-dl"
        )
        XCTAssertEqual(local, "/var/mobile/Containers/X/youtube-dl/Music/Live.webm")
        XCTAssertNil(LibraryPath.relativePath(filePath: "/other/a.mkv", rootPath: "/Volumes/media/videos/youtube-dl"))
    }
}

final class NetworkPlaybackTests: XCTestCase {
    func testMediaURLKeepsOneSlashBeforeTheRoute() {
        for root in ["http://192.168.1.20:8765", "http://192.168.1.20:8765/"] {
            XCTAssertEqual(
                URL(string: root).flatMap { NetworkPlayback.mediaURL(baseURL: $0, ticket: "ABC") }?.absoluteString,
                "http://192.168.1.20:8765/v1/media/ABC"
            )
        }
    }

    func testOnlyMP4FilesChangeTheDemuxer() {
        XCTAssertEqual(
            NetworkPlayback.httpDemuxOption(filePath: "/videos/Breaking Bad [seasons 1-5A].mp4"),
            ":demux=avformat"
        )
        XCTAssertEqual(NetworkPlayback.httpDemuxOption(filePath: "/videos/Clip.m4v"), ":demux=avformat")
        XCTAssertEqual(NetworkPlayback.httpDemuxOption(filePath: "/videos/Clip.MOV"), ":demux=avformat")
        XCTAssertNil(NetworkPlayback.httpDemuxOption(filePath: "/videos/Show.mkv"))
        XCTAssertNil(NetworkPlayback.httpDemuxOption(filePath: "/videos/Live.webm"))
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
    func testSearchingRowsSavedOnTheDevice() {
        let row = VideoListRow.make(
            id: 1, path: "/a/clip one.mp4", filename: "clip one.mp4", title: "Björk — Live in Reykjavik", uploader: "",
            channel: "Concerts", uploadDate: nil, fileMTime: 0, duration: 100, fileSize: 1, videoID: "abcdefghijk",
            webpageURL: nil, watchStatus: .unwatched, watchPosition: 0, isFavorite: false, thumbnailPath: nil
        )
        func matches(_ query: String, _ scope: SearchScope = .all) -> Bool {
            SearchQuery.savedRow(row, matches: query, scope: scope)
        }
        XCTAssertTrue(matches("bjork concerts"))
        XCTAssertTrue(matches("\"live in\""))
        XCTAssertTrue(matches("abcdefghijk"))
        XCTAssertTrue(matches("https://youtu.be/abcdefghijk"))
        XCTAssertFalse(matches("https://youtu.be/zzzzzzzzzzz"))
        XCTAssertFalse(matches("bjork oslo"))
        XCTAssertTrue(matches("clip", .filename))
        XCTAssertFalse(matches("bjork", .filename))
        XCTAssertFalse(matches("clip", .metadata))
    }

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
    }

    func testSymbolsBetweenWordsAreLeftOut() {
        XCTAssertEqual(
            SearchQuery.matchExpression(for: "Artist - Song & \"|\" more", scope: .all),
            #""Artist"* AND "Song"* AND "more"*"#
        )
        XCTAssertEqual(SearchQuery.matchExpression(for: "C++", scope: .all), #""C++"*"#)
        XCTAssertNil(SearchQuery.matchExpression(for: "- &", scope: .all))
    }

    func testAPastedTitleAndAWordAsLongAsAnIDAreFound() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("one.mp4", "x")
        try harness.write("one.info.json", #"{"id":"dQw4w9W_X-Q","title":"Artist - Blue Song & More"}"#)
        try harness.write("two.mp4", "x")
        try harness.write("two.info.json", #"{"id":"bbbbbbbbbbb","title":"Best Performances"}"#)
        _ = try await harness.scan()
        func found(_ query: String, _ scope: SearchScope = .all) async throws -> [String] {
            try await harness.rows(matching: query, scope: scope).map(\.title)
        }
        for query in ["Artist - Blue Song & More", "dQw4w9W_X-Q", "https://youtu.be/dQw4w9W_X-Q"] {
            for scope in [SearchScope.all, .metadata] {
                let titles = try await found(query, scope)
                XCTAssertEqual(titles, ["Artist - Blue Song & More"], "\(query) in \(scope)")
            }
        }
        // The filename doesn't have the id here, but a pasted id is still found.
        let byID = try await found("dQw4w9W_X-Q", .filename)
        XCTAssertEqual(byID, ["Artist - Blue Song & More"])
        for query in ["performance", "Performanc", "performances"] {
            let titles = try await found(query)
            XCTAssertEqual(titles, ["Best Performances"], query)
        }
        let inFilenames = try await found("performance", .filename)
        XCTAssertEqual(inFilenames, [])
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
    func testDownloadDateComesFromTheInfoJSONAndNeverFromTheVideoFile() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        let folder = harness.archive
        let noon = 1_600_000_000.0
        func setDate(_ name: String, _ time: TimeInterval) throws {
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: time)],
                ofItemAtPath: folder.appendingPathComponent(name).path
            )
        }
        func detail(_ title: String) async throws -> VideoDetail {
            let rows = try await harness.rows(matching: title, scope: .filename)
            let found = try await harness.detail(XCTUnwrap(rows.first).id)
            return try IndexJSON.value(VideoDetail.self, from: IndexJSON.data(found))
        }
        for name in ["modern", "classic", "future", "bare"] {
            try harness.write("\(name).mp4", "video")
            try setDate("\(name).mp4", noon - 9_000_000)
        }
        try harness.write("modern.info.json", #"{"id":"aaaaaaaaaaa","title":"modern","epoch":1600000000}"#)
        try harness.write("classic.info.json", #"{"id":"bbbbbbbbbbb","title":"classic"}"#)
        try harness.write("future.info.json", #"{"id":"ccccccccccc","title":"future","epoch":99999999999}"#)
        for name in ["modern", "classic", "future"] {
            try setDate("\(name).info.json", noon + 5_000_000)
        }
        _ = try await harness.scan()

        let modern = try await detail("modern")
        XCTAssertEqual(modern.downloadedAt, Date(timeIntervalSince1970: noon))
        XCTAssertNil(modern.downloadedBy)
        XCTAssertEqual(modern.downloadedLabel, Format.isoDay(from: Date(timeIntervalSince1970: noon)))
        // youtube-dl wrote no time, and one in the future is wrong. The date of the .info.json is only a limit.
        for name in ["classic", "future"] {
            let limited = try await detail(name)
            XCTAssertNil(limited.downloadedAt)
            let day = Format.isoDay(from: Date(timeIntervalSince1970: noon + 5_000_000))
            XCTAssertEqual(limited.downloadedLabel, "\(day) or earlier")
        }
        let bare = try await detail("bare")
        XCTAssertNil(bare.downloadedLabel)

        // A library scanned before the date was kept gets it from an ordinary rescan.
        await harness.store.close()
        let database = try SQLiteConnection(path: harness.root.appendingPathComponent("index.sqlite").path)
        try database.exec("DROP TABLE download_time")
        try database.exec("UPDATE videos SET metadata_version = 2")
        database.close()
        let store = try LibraryStore(path: harness.root.appendingPathComponent("index.sqlite").path)
        func scan() async throws -> ScanSummary {
            try await LibraryScanner.scan(root: folder, store: store, session: ScanSession(), progress: { _ in })
        }
        let before = try await store.detail(id: modern.id)
        XCTAssertNil(before?.downloadedAt)
        let rescan = try await scan()
        XCTAssertEqual(rescan.updated, 4)
        let after = try await store.detail(id: modern.id)
        XCTAssertEqual(after?.downloadedAt, Date(timeIntervalSince1970: noon))
        let settled = try await scan()
        XCTAssertEqual(settled.unchanged, 4)

        // The date goes when the .info.json that gave it does.
        try harness.remove("modern.info.json")
        _ = try await scan()
        let gone = try await store.detail(id: modern.id)
        XCTAssertNil(gone?.downloadedLabel)
        await store.close()
    }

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

        try harness.write("zebra-file [ddddddddddd].info.json", """
        {"id":"ddddddddddd","title":"Emerald Lecture","description":"brand new comet fact","extractor_key":"Youtube"}
        """)
        let refreshed = try await harness.scan()
        XCTAssertEqual(refreshed.updated, 1)
        let comet = try await harness.rows(matching: "comet", scope: .metadata)
        XCTAssertEqual(comet.count, 1)

        try harness.remove("Lecture Notes.mp4")
        let pruned = try await harness.scan()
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

    func testEmptyFolderLeavesTheIndexAlone() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Clip.mp4", "video")
        _ = try await harness.scan()
        try harness.remove("Clip.mp4")
        let summary = try await harness.scan()
        XCTAssertEqual(summary.videosFound, 0)
        XCTAssertEqual(summary.removed, 0)
        XCTAssertEqual(summary.withheld, 1)
        XCTAssertFalse(summary.canConfirmRemoval)
        let kept = try await harness.count()
        XCTAssertEqual(kept, 1)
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

final class WatchProgressTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testIgnoresTheOpeningSeconds() {
        XCTAssertNil(WatchRules.record(position: 7.9, duration: 100, now: now))
        XCTAssertNil(WatchRules.record(position: 0, duration: nil, now: now))
    }

    func testRecordsTheMiddleAsInProgress() {
        let progress = WatchRules.record(position: 50, duration: 100, now: now)
        XCTAssertEqual(progress, WatchProgress(status: .inProgress, position: 50, updatedAt: now))
        XCTAssertEqual(progress?.resumePosition, 50)
    }

    func testShortVideoFinishesAtNinetyFivePercent() {
        XCTAssertEqual(WatchRules.record(position: 94, duration: 100, now: now)?.status, .inProgress)
        let done = WatchRules.record(position: 95, duration: 100, now: now)
        XCTAssertEqual(done?.status, .watched)
        XCTAssertEqual(done?.position, 0)
        XCTAssertEqual(done?.resumePosition, 0)
    }

    func testLongVideoFinishesInTheLastFifteenSeconds() {
        XCTAssertEqual(WatchRules.record(position: 7184, duration: 7200, now: now)?.status, .inProgress)
        XCTAssertEqual(WatchRules.record(position: 7185, duration: 7200, now: now)?.status, .watched)
    }

    func testMissingDurationStaysInProgress() {
        let progress = WatchRules.record(position: 1000, duration: nil, now: now)
        XCTAssertEqual(progress?.status, .inProgress)
        XCTAssertEqual(progress?.position, 1000)
    }
}

final class WatchStoreTests: XCTestCase {
    func testWatchProgressSurvivesRescanAndPrune() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Clip.mp4", "clip")
        try harness.write("Other.mp4", "other")
        _ = try await harness.scan()
        let clips = try await harness.rows(matching: "Clip", scope: .filename)
        XCTAssertEqual(clips.count, 1)
        let id = clips[0].id
        let progress = WatchProgress(status: .inProgress, position: 42, updatedAt: Date(timeIntervalSince1970: 100))
        try await harness.store.setWatch(videoID: id, progress: progress)

        let unfinished = try await harness.store.list(matching: "", scope: .all, watch: .unfinished)
        XCTAssertEqual(unfinished.count, 2)
        let started = try await harness.store.list(matching: "", scope: .all, watch: .inProgress)
        XCTAssertEqual(started.map(\.title), ["Clip"])
        let detail = try await harness.detail(id)
        XCTAssertEqual(detail.watchStatus, .inProgress)
        XCTAssertEqual(detail.watchPosition, 42)

        try harness.write("Clip.mp4", "clip changed so the scan rewrites the row")
        _ = try await harness.scan()
        let again = try await harness.detail(id)
        XCTAssertEqual(again.watchStatus, .inProgress)
        XCTAssertEqual(again.watchPosition, 42)

        let saved = WatchRules.markWatched(now: Date(timeIntervalSince1970: 200))
        let wrote = try await harness.store.setWatch(path: clips[0].path, progress: saved)
        XCTAssertNotNil(wrote)
        let watched = try await harness.store.list(matching: "", scope: .all, watch: .watched)
        XCTAssertEqual(watched.map(\.id), [id])
        let stillToWatch = try await harness.store.list(matching: "", scope: .all, watch: .unfinished)
        XCTAssertEqual(stillToWatch.count, 1)

        try harness.remove("Clip.mp4")
        _ = try await harness.scan()
        let remaining = try await harness.count()
        XCTAssertEqual(remaining, 1)
        let watchRows = try await harness.store.watchCount()
        XCTAssertEqual(watchRows, 0)
        let unknown = try await harness.store.setWatch(path: clips[0].path, progress: saved)
        XCTAssertNil(unknown)
        await harness.store.close()
    }

    func testVersionOneIndexGainsAWatchTable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-mig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("index.sqlite").path
        let connection = try SQLiteConnection(path: path)
        try connection.exec(
            """
            CREATE TABLE videos (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                filename TEXT NOT NULL,
                relative_directory TEXT NOT NULL DEFAULT '',
                title TEXT NOT NULL,
                ext TEXT NOT NULL DEFAULT '',
                file_size INTEGER NOT NULL DEFAULT 0,
                file_mtime REAL NOT NULL DEFAULT 0,
                info_mtime REAL NOT NULL DEFAULT 0,
                info_size INTEGER NOT NULL DEFAULT 0,
                duration REAL,
                uploader TEXT NOT NULL DEFAULT '',
                channel TEXT NOT NULL DEFAULT '',
                upload_date TEXT,
                description TEXT NOT NULL DEFAULT '',
                video_id TEXT,
                webpage_url TEXT,
                extractor TEXT,
                tags TEXT NOT NULL DEFAULT '',
                playlist TEXT NOT NULL DEFAULT '',
                view_count INTEGER,
                thumbnail_path TEXT,
                has_info_json INTEGER NOT NULL DEFAULT 0,
                indexed_at REAL NOT NULL
            );
            INSERT INTO videos (path, filename, title, indexed_at) VALUES ('/tmp/a.mp4', 'a.mp4', 'Alpha', 1);
            PRAGMA user_version = 1;
            """
        )
        connection.close()

        let store = try LibraryStore(path: path)
        let rows = try await store.list(matching: "", scope: .all)
        XCTAssertEqual(rows.map(\.title), ["Alpha"])
        XCTAssertEqual(rows[0].watchStatus, .unwatched)
        XCTAssertFalse(rows[0].isFavorite)
        try await store.setWatch(videoID: rows[0].id, progress: WatchRules.markWatched(now: Date(timeIntervalSince1970: 50)))
        let watched = try await store.list(matching: "", scope: .all, watch: .watched)
        XCTAssertEqual(watched.count, 1)
        let unfinished = try await store.list(matching: "", scope: .all, watch: .unfinished)
        XCTAssertEqual(unfinished.count, 0)
        try await store.setFavorite(videoID: rows[0].id, isFavorite: true)
        let favorites = try await store.list(matching: "", scope: .all, favoritesOnly: true)
        XCTAssertEqual(favorites.map(\.id), [rows[0].id])
        XCTAssertTrue(favorites[0].isFavorite)
        await store.close()
    }
}

final class FavoriteStoreTests: XCTestCase {
    func testFavoriteSurvivesRescanAndPrune() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Clip.mp4", "clip")
        try harness.write("Other.mp4", "other")
        _ = try await harness.scan()
        let clips = try await harness.rows(matching: "Clip", scope: .filename)
        XCTAssertEqual(clips.count, 1)
        let id = clips[0].id
        XCTAssertFalse(clips[0].isFavorite)
        try await harness.store.setFavorite(videoID: id, isFavorite: true)

        let favorites = try await harness.store.list(matching: "", scope: .all, favoritesOnly: true)
        XCTAssertEqual(favorites.map(\.title), ["Clip"])
        XCTAssertTrue(favorites[0].isFavorite)
        let detail = try await harness.detail(id)
        XCTAssertTrue(detail.isFavorite)
        let counted = try await harness.store.favoriteCount()
        XCTAssertEqual(counted, 1)
        let found = try await harness.store.list(matching: "Clip", scope: .all, favoritesOnly: true)
        XCTAssertEqual(found.map(\.id), [id])
        let missed = try await harness.store.list(matching: "Other", scope: .filename, favoritesOnly: true)
        XCTAssertTrue(missed.isEmpty)

        try harness.write("Clip.mp4", "clip changed so the scan rewrites the row")
        _ = try await harness.scan()
        let again = try await harness.detail(id)
        XCTAssertTrue(again.isFavorite)

        try await harness.store.setWatch(videoID: id, progress: WatchRules.markWatched(now: Date(timeIntervalSince1970: 10)))
        let watchedFavorites = try await harness.store.list(matching: "", scope: .all, watch: .watched, favoritesOnly: true)
        XCTAssertEqual(watchedFavorites.map(\.id), [id])
        let unfinishedFavorites = try await harness.store.list(matching: "", scope: .all, watch: .unfinished, favoritesOnly: true)
        XCTAssertTrue(unfinishedFavorites.isEmpty)

        let cleared = try await harness.store.setFavorite(path: clips[0].path, isFavorite: false)
        XCTAssertTrue(cleared)
        let none = try await harness.store.list(matching: "", scope: .all, favoritesOnly: true)
        XCTAssertTrue(none.isEmpty)
        let stillThere = try await harness.detail(id)
        XCTAssertFalse(stillThere.isFavorite)

        try await harness.store.setFavorite(videoID: id, isFavorite: true)
        try harness.remove("Clip.mp4")
        _ = try await harness.scan()
        let remainingFavorites = try await harness.store.favoriteCount()
        XCTAssertEqual(remainingFavorites, 0)
        let unknown = try await harness.store.setFavorite(path: clips[0].path, isFavorite: true)
        XCTAssertFalse(unknown)
        await harness.store.close()
    }

    func testVersionFiveIndexGainsAFavoriteTable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-fav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("index.sqlite").path
        let connection = try SQLiteConnection(path: path)
        try connection.exec(
            """
            CREATE TABLE videos (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL UNIQUE,
                filename TEXT NOT NULL,
                relative_directory TEXT NOT NULL DEFAULT '',
                title TEXT NOT NULL,
                ext TEXT NOT NULL DEFAULT '',
                file_size INTEGER NOT NULL DEFAULT 0,
                file_mtime REAL NOT NULL DEFAULT 0,
                info_mtime REAL NOT NULL DEFAULT 0,
                info_size INTEGER NOT NULL DEFAULT 0,
                duration REAL,
                uploader TEXT NOT NULL DEFAULT '',
                channel TEXT NOT NULL DEFAULT '',
                upload_date TEXT,
                description TEXT NOT NULL DEFAULT '',
                video_id TEXT,
                webpage_url TEXT,
                extractor TEXT,
                tags TEXT NOT NULL DEFAULT '',
                playlist TEXT NOT NULL DEFAULT '',
                view_count INTEGER,
                thumbnail_path TEXT,
                has_info_json INTEGER NOT NULL DEFAULT 0,
                metadata_version INTEGER NOT NULL DEFAULT 0,
                indexed_at REAL NOT NULL
            );
            INSERT INTO videos (path, filename, title, indexed_at) VALUES ('/tmp/a.mp4', 'a.mp4', 'Alpha', 1);
            CREATE TABLE watch (
                video_id INTEGER PRIMARY KEY,
                status TEXT NOT NULL DEFAULT 'unwatched',
                position REAL NOT NULL DEFAULT 0,
                updated_at REAL
            );
            CREATE TABLE video_tag (
                video_id INTEGER NOT NULL,
                tag TEXT NOT NULL,
                display TEXT NOT NULL,
                source TEXT NOT NULL,
                PRIMARY KEY (video_id, tag, source)
            );
            CREATE TABLE tag_fetch (
                video_id INTEGER PRIMARY KEY,
                fetched_at REAL NOT NULL,
                tag_count INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE model_assignment (
                video_id INTEGER PRIMARY KEY,
                fingerprint TEXT NOT NULL,
                assigned_at REAL NOT NULL
            );
            PRAGMA user_version = 5;
            """
        )
        connection.close()

        let store = try LibraryStore(path: path)
        let rows = try await store.list(matching: "", scope: .all)
        XCTAssertEqual(rows.map(\.title), ["Alpha"])
        XCTAssertFalse(rows[0].isFavorite)
        try await store.setFavorite(videoID: rows[0].id, isFavorite: true)
        let favorites = try await store.list(matching: "", scope: .all, favoritesOnly: true)
        XCTAssertEqual(favorites.count, 1)
        let detail = try await store.detail(id: rows[0].id)
        XCTAssertEqual(detail?.isFavorite, true)
        await store.close()
    }
}

final class RecentViewTests: XCTestCase {
    func testRecentViewsStayNewestFirstAndDropRemovedFiles() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Older.mp4", "older")
        try harness.write("Newer.mp4", "newer")
        try harness.write("Unplayed.mp4", "unplayed")
        _ = try await harness.scan()
        let rows = try await harness.store.list(matching: "", scope: .all)
        let older = try XCTUnwrap(rows.first { $0.title == "Older" })
        let newer = try XCTUnwrap(rows.first { $0.title == "Newer" })
        let first = Date(timeIntervalSince1970: 1_000)
        let second = Date(timeIntervalSince1970: 2_000)
        try await harness.store.recordView(videoID: older.id, at: first)
        try await harness.store.recordView(videoID: newer.id, at: second)

        let recent = try await harness.store.list(matching: "", scope: .all, recentOnly: true)
        XCTAssertEqual(recent.map(\.id), [newer.id, older.id])
        XCTAssertEqual(recent[0].viewedSort, second.timeIntervalSince1970, accuracy: 0.001)
        let counted = try await harness.store.recentCount()
        XCTAssertEqual(counted, 2)
        let everyone = try await harness.store.list(matching: "", scope: .all)
        XCTAssertEqual(everyone.count, 3)
        XCTAssertEqual(everyone.first { $0.title == "Unplayed" }?.viewedSort, 0)

        let third = Date(timeIntervalSince1970: 3_000)
        try await harness.store.recordView(videoID: older.id, at: third)
        let again = try await harness.store.list(matching: "", scope: .all, recentOnly: true)
        XCTAssertEqual(again.map(\.id), [older.id, newer.id])

        try harness.remove("Older.mp4")
        _ = try await harness.scan()
        let remaining = try await harness.store.recentCount()
        XCTAssertEqual(remaining, 1)
        let left = try await harness.store.list(matching: "", scope: .all, recentOnly: true)
        XCTAssertEqual(left.map(\.title), ["Newer"])
        await harness.store.close()
    }

    func testRecentViewKeepsTheNewestHundredWithoutBumpingTheSchema() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-recent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("index.sqlite").path
        let created = try LibraryStore(path: path)
        await created.close()

        let values = (1...101).map { "('/tmp/\($0).mp4', '\($0).mp4', 'Video \($0)', \($0))" }.joined(separator: ",")
        let connection = try SQLiteConnection(path: path)
        try connection.exec("INSERT INTO videos (path, filename, title, indexed_at) VALUES \(values)")
        connection.close()

        let store = try LibraryStore(path: path)
        let rows = try await store.list(matching: "", scope: .all)
        XCTAssertEqual(rows.count, 101)
        let ordered = rows.sorted { $0.id < $1.id }
        let base = Date(timeIntervalSince1970: 10_000)
        for (offset, row) in ordered.enumerated() {
            try await store.recordView(videoID: row.id, at: base.addingTimeInterval(Double(offset)))
        }
        let counted = try await store.recentCount()
        XCTAssertEqual(counted, 100)
        let recent = try await store.list(matching: "", scope: .all, recentOnly: true)
        XCTAssertEqual(recent.count, 100)
        XCTAssertEqual(recent.first?.id, ordered.last?.id)
        XCTAssertFalse(recent.contains { $0.id == ordered[0].id })
        await store.close()

        let check = try SQLiteConnection(path: path)
        XCTAssertEqual(try check.queryInt64("PRAGMA user_version"), 6)
        check.close()
    }
}

final class ContainerTagTests: XCTestCase {
    func testMatroskaTagsStopBeforeTheCluster() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-tags-\(UUID().uuidString).mkv")
        defer { try? FileManager.default.removeItem(at: url) }
        try matroskaFixture().write(to: url)
        let tags = ContainerTags.read(url: url)
        XCTAssertEqual(tags.artist, "edit_your_friends")
        XCTAssertEqual(tags.channel, "edit_your_friends")
        XCTAssertEqual(tags.uploadDate, "20160223")
        XCTAssertEqual(tags.webpageURL, "https://www.youtube.com/watch?v=yj_48w1pfIk")
        XCTAssertEqual(tags.videoDescription, "Sad but true.")
        XCTAssertEqual(tags.title, "Expectations")
        XCTAssertEqual(tags.duration ?? 0, 212, accuracy: 0.001)
    }

    func testMP4ArtistIsReadFromTheIlst() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-tags-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        try mp4Fixture(artist: "Smashing Pumpkins").write(to: url)
        let tags = ContainerTags.read(url: url)
        XCTAssertEqual(tags.artist, "Smashing Pumpkins")
        XCTAssertEqual(tags.channel, "Smashing Pumpkins")
        XCTAssertEqual(tags.duration ?? 0, 90, accuracy: 0.001)
    }

    func testScanUsesEmbeddedChannelUnlessInfoJSONHasOne() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        let video = harness.archive.appendingPathComponent("Show.mkv")
        try matroskaFixture().write(to: video)
        let indexed = try await harness.scan()
        XCTAssertEqual(indexed.updated, 1)
        let rows = try await harness.rows(matching: "Expectations", scope: .all)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].channel, "edit_your_friends")
        let detail = try await harness.detail(rows[0].id)
        XCTAssertEqual(detail.uploadDate, "20160223")
        XCTAssertEqual(detail.webpageURL, "https://www.youtube.com/watch?v=yj_48w1pfIk")
        XCTAssertEqual(detail.videoDescription, "Sad but true.")
        XCTAssertEqual(detail.duration ?? 0, 212, accuracy: 0.001)

        let again = try await harness.scan()
        XCTAssertEqual(again.updated, 0)
        XCTAssertEqual(again.unchanged, 1)

        try harness.write("Show.info.json", """
        {"id":"yyyyyyyyyyy","title":"From JSON","channel":"JSON Channel","uploader":"JSON Uploader","duration":10,"extractor_key":"Youtube"}
        """)
        let refreshed = try await harness.scan()
        XCTAssertEqual(refreshed.updated, 1)
        let jsonRows = try await harness.rows(matching: "From JSON", scope: .metadata)
        XCTAssertEqual(jsonRows.first?.channel, "JSON Channel")
        XCTAssertEqual(jsonRows.first?.durationLabel, "0:10")
        await harness.store.close()
    }
}

private func matroskaFixture() -> Data {
    let tags = ebml(id: Data([0x12, 0x54, 0xC3, 0x67]), payload:
        ebml(id: Data([0x73, 0x73]), payload:
            simple("ARTIST", "edit_your_friends")
            + simple("DATE", "20160223")
            + simple("PURL", "https://www.youtube.com/watch?v=yj_48w1pfIk")
            + simple("DESCRIPTION", "Sad but true.")
            + simple("TITLE", "Expectations")
        )
    )
    // 212_000 ticks at the default 1 ms scale is 212 seconds. The cluster must not override it.
    let info = ebml(id: Data([0x15, 0x49, 0xA9, 0x66]), payload:
        ebml(id: Data([0x2A, 0xD7, 0xB1]), payload: Data([0x0F, 0x42, 0x40]))
        + ebmlFloat64(Data([0x44, 0x89]), 212_000)
    )
    let cluster = ebml(id: Data([0x1F, 0x43, 0xB6, 0x75]), payload: Data("ARTIST=not this".utf8))
    let segment = ebml(id: Data([0x18, 0x53, 0x80, 0x67]), payload: info + tags + cluster)
    let header = ebml(id: Data([0x1A, 0x45, 0xDF, 0xA3]), payload: Data())
    return header + segment
}

private func simple(_ name: String, _ value: String) -> Data {
    ebml(id: Data([0x67, 0xC8]), payload:
        ebml(id: Data([0x45, 0xA3]), payload: Data(name.utf8))
        + ebml(id: Data([0x44, 0x87]), payload: Data(value.utf8))
    )
}

private func ebml(id: Data, payload: Data) -> Data {
    id + ebmlSize(payload.count) + payload
}

private func ebmlFloat64(_ id: Data, _ value: Double) -> Data {
    var bits = value.bitPattern.bigEndian
    return ebml(id: id, payload: Data(bytes: &bits, count: 8))
}

private func ebmlSize(_ value: Int) -> Data {
    if value < 0x7F {
        return Data([0x80 | UInt8(value)])
    }
    let raw = UInt16(0x4000 | value)
    return Data([UInt8(raw >> 8), UInt8(raw & 0xFF)])
}

private func mp4Fixture(artist: String) -> Data {
    func atom(_ type: Data, _ payload: Data) -> Data {
        var size = UInt32(8 + payload.count).bigEndian
        var data = Data(bytes: &size, count: 4)
        data.append(type)
        data.append(payload)
        return data
    }
    func fourcc(_ text: String) -> Data { Data(text.utf8) }
    let text = Data(artist.utf8)
    var dataPayload = Data(count: 8)
    dataPayload.append(text)
    let dataAtom = atom(fourcc("data"), dataPayload)
    let art = atom(Data([0xA9, 0x41, 0x52, 0x54]), dataAtom)
    let ilst = atom(fourcc("ilst"), art)
    var meta = Data(count: 4)
    meta.append(ilst)
    let metaAtom = atom(fourcc("meta"), meta)
    let udta = atom(fourcc("udta"), metaAtom)
    // Version 0 movie header: timescale 1000, duration 90_000 ticks → 90 seconds.
    var movieHeader = Data(count: 4)
    movieHeader.append(Data(count: 8))
    movieHeader.append(contentsOf: [0x00, 0x00, 0x03, 0xE8])
    movieHeader.append(contentsOf: [0x00, 0x01, 0x5F, 0x90])
    let mvhd = atom(fourcc("mvhd"), movieHeader)
    let moov = atom(fourcc("moov"), mvhd + udta)
    let mdat = atom(fourcc("mdat"), Data(repeating: 0xAB, count: 32))
    let ftyp = atom(fourcc("ftyp"), Data("mp42".utf8))
    return ftyp + mdat + moov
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

    func scan(session: ScanSession = ScanSession(), root: URL? = nil) async throws -> ScanSummary {
        try await LibraryScanner.scan(
            root: root ?? archive,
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

final class AppDataStoreTests: XCTestCase {
    func testDatabasePathLivesInsideTheChosenRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = try AppDataStore.databasePath(archivePath: "/Volumes/media/videos", root: root, createRoot: true)
        XCTAssertTrue(path.hasSuffix("/libraries/" + LibraryPath.databaseFileName(for: "/Volumes/media/videos")))
        XCTAssertTrue(path.hasPrefix(root.path))
    }

    func testMissingRootIsNotCreated() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("ytv-missing-\(UUID().uuidString)", isDirectory: true)
        XCTAssertThrowsError(try AppDataStore.librariesDirectory(root: missing, createRoot: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testCopyKeepsAnIndexTheDestinationAlreadyHas() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        let sourceLibraries = try AppDataStore.librariesDirectory(root: source, createRoot: true)
        let destinationLibraries = try AppDataStore.librariesDirectory(root: destination, createRoot: true)
        try Data("local".utf8).write(to: sourceLibraries.appendingPathComponent("abc.sqlite"))
        try Data("wal".utf8).write(to: sourceLibraries.appendingPathComponent("abc.sqlite-wal"))
        try Data("shared".utf8).write(to: destinationLibraries.appendingPathComponent("abc.sqlite"))
        try Data("other".utf8).write(to: sourceLibraries.appendingPathComponent("def.sqlite"))

        let copy = try AppDataStore.copyMissingLibraries(from: source, to: destination)

        XCTAssertEqual(copy, AppDataCopy(copied: 1, kept: 1))
        let kept = try String(contentsOf: destinationLibraries.appendingPathComponent("abc.sqlite"), encoding: .utf8)
        XCTAssertEqual(kept, "shared")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destinationLibraries.appendingPathComponent("abc.sqlite-wal").path))
        let added = try String(contentsOf: destinationLibraries.appendingPathComponent("def.sqlite"), encoding: .utf8)
        XCTAssertEqual(added, "other")
    }

    func testCatalogRemembersTheArchiveAndLeavesANewerCatalogAlone() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try AppDataStore.record(archivePath: "/Volumes/media/videos", root: root, createRoot: true)
        try AppDataStore.record(archivePath: "/tmp/other", root: root, createRoot: true)
        let file = try AppDataStore.librariesDirectory(root: root, createRoot: true).appendingPathComponent("catalog.json")
        let catalog = try JSONDecoder().decode(AppDataCatalog.self, from: Data(contentsOf: file))
        XCTAssertEqual(catalog.libraries.map(\.archivePath), ["/Volumes/media/videos", "/tmp/other"])
        XCTAssertNil(catalog.libraries.first?.playbackURL)

        try AppDataStore.record(
            archivePath: "/Volumes/media/videos",
            root: root,
            createRoot: true,
            playbackURL: "smb://server/share/videos",
            updatePlaybackURL: true
        )
        try AppDataStore.record(archivePath: "/Volumes/media/videos", root: root, createRoot: true)
        let kept = try XCTUnwrap(try AppDataStore.loadCatalog(root: root))
        XCTAssertEqual(
            kept.libraries.first { $0.archivePath == "/Volumes/media/videos" }?.playbackURL,
            "smb://server/share/videos"
        )
        try AppDataStore.record(
            archivePath: "/Volumes/media/videos",
            root: root,
            createRoot: true,
            playbackURL: nil,
            updatePlaybackURL: true
        )
        let cleared = try XCTUnwrap(try AppDataStore.loadCatalog(root: root))
        XCTAssertNil(cleared.libraries.first { $0.archivePath == "/Volumes/media/videos" }?.playbackURL)

        let newer = #"{"version":2,"libraries":[]}"#
        try newer.write(to: file, atomically: true, encoding: .utf8)
        try AppDataStore.record(archivePath: "/Volumes/media/videos", root: root, createRoot: true)
        let after = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(after, newer)
    }

    func testAnUnchangedCatalogEntryIsNotRewritten() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try AppDataStore.record(
            archivePath: "/Volumes/media/videos",
            root: root,
            createRoot: true,
            playbackURL: "smb://server/share/videos",
            updatePlaybackURL: true
        )
        let file = try AppDataStore.librariesDirectory(root: root, createRoot: true).appendingPathComponent("catalog.json")
        let stamped = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamped], ofItemAtPath: file.path)
        try AppDataStore.record(archivePath: "/Volumes/media/videos", root: root, createRoot: true)
        let kept = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        XCTAssertEqual(kept, stamped)
    }

    func testStoredTagsDropStopwordsAndAddresses() {
        XCTAssertEqual(TopicTags.normalize("Foo Fighters")?.key, "foo fighters")
        XCTAssertNil(TopicTags.normalize("https://youtu.be/abc"))
    }

    func testYouTubeRefusalsAreToldFromBlocks() {
        XCTAssertTrue(YouTubeTagLine.isPermanentFailure("ERROR: [youtube] abc: Video unavailable"))
        XCTAssertTrue(YouTubeTagLine.isPermanentFailure("ERROR: [youtube] abc: Sign in to confirm your age"))
        XCTAssertTrue(YouTubeTagLine.isPermanentFailure("Join this channel to get access to members-only content"))
        XCTAssertTrue(YouTubeTagLine.isPermanentFailure("The uploader has not made this video available in your country"))
        XCTAssertTrue(YouTubeTagLine.isPermanentFailure("ERROR: [vimeo] 1: HTTP Error 404: Not Found"))
        XCTAssertTrue(YouTubeTagLine.isPermanentFailure("This content is currently unavailable"))
        XCTAssertFalse(YouTubeTagLine.isPermanentFailure("Requested format is not available"))
        // A block says nothing about the video, so it is not filed as one that YouTube refused.
        for text in [
            "ERROR: [youtube] abc: Sign in to confirm you\u{2019}re not a bot. Use --cookies",
            "ERROR: [youtube] abc: Video unavailable. This content isn't available, try again later.",
            "ERROR: [youtube] abc: Unable to download webpage: HTTP Error 429: Too Many Requests",
        ] {
            XCTAssertTrue(YouTubeTagLine.isBlocked(text), text)
            XCTAssertFalse(YouTubeTagLine.isPermanentFailure(text), text)
        }
        XCTAssertFalse(YouTubeTagLine.isBlocked("ERROR: [youtube] abc: Video unavailable"))
        XCTAssertFalse(YouTubeTagLine.isPermanentFailure("ERROR: unable to download webpage"))
        XCTAssertEqual(YouTubeTagLine.retryKey(videoID: "abc", webpageURL: "https://youtu.be/abc"), "id:abc")
        XCTAssertEqual(
            YouTubeTagLine.retryKey(videoID: "  ", webpageURL: " https://vimeo.com/1 "),
            "url:https://vimeo.com/1"
        )
    }

    func testFileProviderIndexIsOpenedFromALocalCopy() {
        let provider = "/private/var/mobile/Library/LiveFiles/com.apple.filesystems.userfsd/share/libraries/index.sqlite"
        XCTAssertTrue(SQLiteConnection.needsLocalMirror(provider))
        XCTAssertTrue(SQLiteConnection.needsLocalMirror("/var/mobile/Library/File Provider Storage/index.sqlite"))
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("index.sqlite").path
        XCTAssertFalse(SQLiteConnection.needsLocalMirror(local))
    }

    func testSnapshotWritesADatabaseThatOpens() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        let snapshot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: snapshot)
        }
        let connection = try SQLiteConnection(path: source.path)
        try connection.exec("CREATE TABLE t(id INTEGER)")
        try connection.exec("INSERT INTO t VALUES (4)")
        try connection.writeSnapshot(to: snapshot.path)
        connection.close()
        let opened = try SQLiteConnection(path: snapshot.path)
        defer { opened.close() }
        let statement = try opened.prepare("SELECT id FROM t")
        XCTAssertTrue(try statement.step())
        XCTAssertEqual(statement.columnInt(0), 4)
    }

    func testLocalIndexUsesWriteAheadLogging() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let connection = try SQLiteConnection(path: url.path)
        defer { connection.close() }
        let statement = try connection.prepare("PRAGMA journal_mode")
        XCTAssertTrue(try statement.step())
        XCTAssertEqual(statement.columnString(0)?.lowercased(), "wal")
    }

    func testRollbackConversionKeepsRowsAndDropsTheWALHeader() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
        }
        let connection = try SQLiteConnection(path: url.path)
        try connection.exec("CREATE TABLE t(id INTEGER)")
        try connection.exec("INSERT INTO t VALUES (7)")
        connection.close()
        XCTAssertEqual(try headerWriteVersion(url), 2)

        try SQLiteConnection.convertToRollbackJournalIfNeeded(path: url.path)

        XCTAssertEqual(try headerWriteVersion(url), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path + "-shm"))
        let reopened = try SQLiteConnection(path: url.path)
        defer { reopened.close() }
        let statement = try reopened.prepare("SELECT id FROM t")
        XCTAssertTrue(try statement.step())
        XCTAssertEqual(statement.columnInt(0), 7)
    }

    private func headerWriteVersion(_ url: URL) throws -> UInt8 {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return data[18]
    }
}

final class CollectionStoreTests: XCTestCase {
    func testTagsFromTheFilesAndFromYouTubeAreKept() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Climate [aaaaaaaaaaa].mp4", "x")
        try harness.write("Climate [aaaaaaaaaaa].info.json", #"{"id":"aaaaaaaaaaa","title":"Climate","tags":["Weather","the"]}"#)
        try harness.write("Cooking Pasta [ccccccccccc].mp4", "x")
        _ = try await harness.scan()
        try await harness.store.refreshLocalTags()

        let rows = try await harness.rows(matching: "", scope: .all)
        let climate = try XCTUnwrap(rows.first { $0.title == "Climate" })
        let cooking = try XCTUnwrap(rows.first { $0.title.contains("Cooking") })
        try await harness.store.saveFetchedTags(videoID: cooking.id, tags: ["Italian cooking", "https://example.com"])
        try await harness.store.refreshLocalTags()
        let weather = try await harness.detail(climate.id)
        XCTAssertTrue(weather.tags.contains("Weather"))
        let fetched = try await harness.detail(cooking.id)
        XCTAssertEqual(fetched.tags, ["Italian cooking"])

        let queue = try await harness.store.tagFetchQueue()
        XCTAssertFalse(queue.contains { $0.id == cooking.id })
    }

    func testSearchFindsTagsThatWereFetchedBeforeAnUpdate() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-tags-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("index.sqlite").path
        let created = try LibraryStore(path: path)
        await created.close()

        // As an earlier version left it.
        let connection = try SQLiteConnection(path: path)
        try connection.exec(
            """
            DROP TRIGGER fetched_tags_ai;
            DROP TRIGGER fetched_tags_ad;
            DROP TRIGGER fetched_tags_au;
            DROP TABLE fetched_tags_fts;
            INSERT INTO videos (id, path, filename, title, indexed_at) VALUES (1, '/tmp/a.mp4', 'a.mp4', 'Alpha', 1);
            INSERT INTO video_tag (video_id, tag, display, source) VALUES
                (1, 'sailing', 'Sailing', 'youtube'), (1, 'boats', 'Boats', 'model');
            """
        )
        connection.close()

        let store = try LibraryStore(path: path)
        let found = try await store.list(matching: "sailing", scope: .all)
        XCTAssertEqual(found.map(\.title), ["Alpha"])
        let subject = try await store.list(matching: "boats", scope: .all)
        XCTAssertEqual(subject.count, 0)
        await store.close()
    }

    func testSearchFindsTagsFromYouTube() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Pasta [aaaaaaaaaaa].mp4", "x")
        try harness.write("Sauce [ccccccccccc].mp4", "xy")
        try harness.write("Zest [ddddddddddd].mp4", "xyz")
        try harness.write("Zest [ddddddddddd].info.json", #"{"id":"ddddddddddd","title":"Zest","tags":["Crème"]}"#)
        _ = try await harness.scan()
        func titles(_ query: String, _ scope: SearchScope = .all) async throws -> [String] {
            try await harness.rows(matching: query, scope: scope).map(\.title)
        }
        let listed = try await harness.rows(matching: "", scope: .all)
        let pasta = try XCTUnwrap(listed.first { $0.title == "Pasta" })
        let sauce = try XCTUnwrap(listed.first { $0.title == "Sauce" })
        try await harness.store.saveFetchedTags(videoID: pasta.id, tags: ["Italian cooking", "Crème brûlée"])
        try await harness.store.saveFetchedTags(videoID: sauce.id, tags: ["Pasta night"])

        for scope in [SearchScope.all, .metadata] {
            let found = try await titles("ital", scope)
            XCTAssertEqual(found, ["Pasta"])
            // One word is in the title, the other in a tag.
            let mixed = try await titles("pasta \"italian cooking\"", scope)
            XCTAssertEqual(mixed, ["Pasta"])
        }
        let none = try await titles("pasta zebra")
        XCTAssertEqual(none, [])
        let inFilenames = try await titles("italian", .filename)
        XCTAssertEqual(inFilenames, [])
        // The video's own text counts first.
        let ranked = try await titles("pasta")
        XCTAssertEqual(ranked, ["Pasta", "Sauce"])
        let accents = try await titles("creme")
        XCTAssertEqual(accents, ["Zest", "Pasta"])
        let byAddress = try await titles("https://www.youtube.com/watch?v=aaaaaaaaaaa")
        XCTAssertEqual(byAddress, ["Pasta"])

        try await harness.store.saveFetchedTags(videoID: pasta.id, tags: ["Lasagna"])
        let replaced = try await titles("italian")
        XCTAssertEqual(replaced, [])
        let current = try await titles("lasagna")
        XCTAssertEqual(current, ["Pasta"])
    }
}

final class SubjectGroupingTests: XCTestCase {
    func testFingerprintIgnoresTagOrderAndGenericWords() {
        let band = SubjectGrouping.fingerprint(title: "Tonight", tags: ["Smashing Pumpkins", "music"])
        XCTAssertEqual(band, SubjectGrouping.fingerprint(title: "Tonight", tags: ["music", "Smashing Pumpkins"]))
        XCTAssertNotEqual(
            band,
            SubjectGrouping.fingerprint(title: "Tonight", tags: ["Smashing Pumpkins", "Billy Corgan"])
        )
        XCTAssertNil(SubjectGrouping.subject(from: "Music"))
        XCTAssertNil(SubjectGrouping.subject(from: "Official Video"))
        XCTAssertEqual(SubjectGrouping.subject(from: "Smashing Pumpkins")?.key, "smashing pumpkins")
    }

    func testRequestSendsTitleAndYouTubeTags() throws {
        let video = SubjectCandidate(
            id: 12,
            title: "Tonight, Tonight",
            tags: ["Smashing Pumpkins", "music", "https://example.com/a"],
            fingerprint: "abc"
        )
        let data = try SubjectGrouping.requestBody(videos: [video], existingSubjects: ["Billy Corgan"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "grok-4.3")
        XCTAssertEqual(json["store"] as? Bool, false)
        let reasoning = try XCTUnwrap(json["reasoning"] as? [String: Any])
        XCTAssertEqual(reasoning["effort"] as? String, "none")
        let input = try XCTUnwrap(json["input"] as? [[String: Any]])
        let user = try XCTUnwrap(input.last?["content"] as? String)
        XCTAssertTrue(user.contains("Tonight, Tonight"))
        XCTAssertTrue(user.contains("Smashing Pumpkins"))
        XCTAssertTrue(user.contains("music"))
        XCTAssertTrue(user.contains("Billy Corgan"))
        XCTAssertFalse(user.contains("https://example.com"))
        XCTAssertFalse(user.contains("abc"))
    }

    func testResponseParserReadsAssignmentText() throws {
        let body = """
        {"output":[
          {"type":"reasoning","encrypted_content":"hidden"},
          {"type":"message","content":[{"type":"output_text","text":"{\\"assignments\\":[{\\"id\\":7,\\"subjects\\":[\\"Smashing Pumpkins\\"]}]}"}]}
        ]}
        """
        let text = try XCTUnwrap(SubjectGrouping.outputText(in: Data(body.utf8)))
        XCTAssertEqual(
            SubjectGrouping.assignments(in: text),
            [SubjectAssignment(id: 7, subjects: ["Smashing Pumpkins"])]
        )
        let direct = #"{"output_text":"{\"assignments\":[{\"id\":3,\"subjects\":[\"Tesla\"]}]}"}"#
        let directText = try XCTUnwrap(SubjectGrouping.outputText(in: Data(direct.utf8)))
        XCTAssertEqual(SubjectGrouping.assignments(in: directText).map(\.id), [3])

        let loose = """
        {"output":[{"type":"output_text","text":"Subjects follow.\\n{\\"assignments\\":[{\\"id\\":9,\\"subjects\\":\\"Björk\\"}]}"}]}
        """
        let looseText = try XCTUnwrap(SubjectGrouping.outputText(in: Data(loose.utf8)))
        XCTAssertEqual(SubjectGrouping.assignments(in: looseText).map(\.id), [9])
        let watermarked = "{\"assign\u{200B}ments\":[{\"id\":4,\"subjects\":[\"Radiohead\"]}]}"
        XCTAssertEqual(SubjectGrouping.assignments(in: watermarked).map(\.subjects), [["Radiohead"]])
        XCTAssertEqual(
            SubjectGrouping.assignments(in: #"[{"id":"11","subjects":["Aphex Twin"]}]"#).map(\.id),
            [11]
        )
        XCTAssertEqual(
            SubjectGrouping.assignments(in: #"{"assignments":[{"id":1,"subjects":["Bill Maher","Ronald Reagan"]}]}"#).map(\.id),
            [1]
        )
        XCTAssertEqual(
            SubjectGrouping.assignments(in: #"{"assignments":[{"id":0,"subjects":["Zero"]}]}"#).map(\.id),
            [0]
        )
        XCTAssertTrue(SubjectGrouping.assignments(in: #"{"assignments":[{"id":true,"subjects":["Nope"]}]}"#).isEmpty)
    }

    func testUnreadableRepliesShrinkTheBatchInsteadOfStopping() {
        var run = GroupingRun(batchSize: 32)
        let batch = Array(1...32).map { Int64($0) }
        XCTAssertEqual(run.record(batchIDs: batch, matched: 0, busy: false), .retry)
        XCTAssertEqual(run.limit, 32)
        XCTAssertEqual(run.record(batchIDs: batch, matched: 0, busy: false), .retry)
        XCTAssertEqual(run.limit, 16)
        XCTAssertTrue(run.deferred.isEmpty)

        XCTAssertEqual(run.record(batchIDs: [8], matched: 0, busy: false), .retry)
        XCTAssertFalse(run.deferred.contains(8))
        XCTAssertEqual(run.record(batchIDs: [8], matched: 0, busy: false), .retry)
        XCTAssertTrue(run.deferred.contains(8))
        XCTAssertEqual(run.limit, 32)

        XCTAssertEqual(run.record(batchIDs: batch, matched: 0, busy: true), .retry)
        XCTAssertEqual(run.limit, 32)
        XCTAssertEqual(run.deferred, [8])
        XCTAssertEqual(run.record(batchIDs: [8], matched: 1, busy: false), .advance)
        XCTAssertEqual(run.limit, 32)
    }

    func testFinishedNoteSaysHowManyVideosAreWaitingAndWhy() {
        func note(_ count: Int, _ sites: [String], deferred: Int = 0) -> String? {
            SubjectGrouping.finishedNote(total: 40, waiting: TagWait(count: count, sites: sites), deferred: deferred)
        }
        XCTAssertEqual(note(0, []), "Subjects saved.")
        XCTAssertEqual(note(1, ["YouTube"]), "Subjects saved. 1 video is waiting for YouTube tags.")
        XCTAssertEqual(
            note(2, ["tubitv.com", "vimeo.com"]),
            "Subjects saved. 2 videos are waiting for tags from tubitv.com and vimeo.com."
        )
        XCTAssertEqual(note(9, ["a.com", "b.com", "c.com", "d.com"]), "Subjects saved. 9 videos are waiting for tags.")
        XCTAssertEqual(
            note(0, [], deferred: 1),
            "Subjects saved. 1 video could not be grouped and will be tried again within a week."
        )
        XCTAssertNil(SubjectGrouping.finishedNote(total: 0, waiting: TagWait(), deferred: 0))
    }

    func testAFinishedPassIsSettledEvenWithVideosLeftForARetry() throws {
        func isSettled(waiting: Int, deferred: Int) throws -> Bool {
            let wait = TagWait(count: waiting, sites: waiting > 0 ? ["YouTube"] : [])
            let note = try XCTUnwrap(SubjectGrouping.finishedNote(total: 40, waiting: wait, deferred: deferred))
            return SubjectGrouping.isSettled(note: note)
        }
        XCTAssertTrue(try isSettled(waiting: 0, deferred: 0))
        XCTAssertTrue(try isSettled(waiting: 2, deferred: 0))
        XCTAssertTrue(try isSettled(waiting: 0, deferred: 1))
        for problem in [
            "The xAI API key was rejected. Check it on the index server.",
            "Grouping paused. The server is busy. Subjects already saved stay on the index server.",
            "Grouping stopped. Subjects already saved stay on the index server.",
            "Add an xAI API key on the index server to group videos by subject.",
        ] {
            XCTAssertFalse(SubjectGrouping.isSettled(note: problem), problem)
        }
    }

    func testTagWaitNamesTheSite() {
        XCTAssertEqual(TagWait.site(webpageURL: ""), "YouTube")
        XCTAssertEqual(TagWait.site(webpageURL: "https://www.youtube.com/watch?v=aaaaaaaaaaa"), "YouTube")
        XCTAssertEqual(TagWait.site(webpageURL: "https://youtu.be/aaaaaaaaaaa"), "YouTube")
        XCTAssertEqual(TagWait.site(webpageURL: "https://vimeo.com/1"), "vimeo.com")
        XCTAssertEqual(TagWait.site(webpageURL: "https://notyoutube.com/1"), "notyoutube.com")
    }

    func testServerThumbnailCaptionReportsProblems() {
        func status(failed: Int, note: String?) -> FrameSnapshotStatus {
            FrameSnapshotStatus(
                running: false, completed: 3, total: 3, made: 3, failed: failed, note: note, ready: [], newest: 0
            )
        }
        XCTAssertFalse(status(failed: 0, note: nil).hasProblem)
        XCTAssertTrue(status(failed: 1, note: nil).hasProblem)
        XCTAssertTrue(status(failed: 0, note: "Install ffmpeg.").hasProblem)
    }

    func testSubjectQueueWaitsForYouTubeTagsAndKeepsTheAssignment() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Tonight Tonight [aaaaaaaaaaa].mp4", "x")
        try harness.write("No Source Title.mp4", "x")
        _ = try await harness.scan()

        var queue = try await harness.store.subjectQueue(limit: 10)
        XCTAssertEqual(queue.map(\.title), ["No Source Title"])

        let rows = try await harness.rows(matching: "", scope: .all)
        let tonight = try XCTUnwrap(rows.first { $0.filename.contains("Tonight") })
        XCTAssertFalse(queue.contains { $0.id == tonight.id })

        var waiting = try await harness.store.videosWaitingForTags()
        XCTAssertEqual(waiting, TagWait(count: 1, sites: ["YouTube"]))
        // A video that is gone is saved with no tags, which ends the wait and leaves only its title to go on.
        try await harness.store.saveFetchedTags(videoID: tonight.id, tags: [])
        waiting = try await harness.store.videosWaitingForTags()
        XCTAssertEqual(waiting, TagWait())
        queue = try await harness.store.subjectQueue(limit: 10)
        XCTAssertTrue(queue.contains { $0.id == tonight.id })

        try await harness.store.saveFetchedTags(videoID: tonight.id, tags: ["Smashing Pumpkins", "music"])
        queue = try await harness.store.subjectQueue(limit: 10)
        let ready = try XCTUnwrap(queue.first { $0.id == tonight.id })
        XCTAssertTrue(ready.tags.contains("Smashing Pumpkins"))

        try await harness.store.saveSubjectAssignments(
            [SubjectAssignment(id: tonight.id, subjects: ["Smashing Pumpkins", "Music", "Official Video"])],
            candidates: [ready]
        )
        let after = try await harness.store.subjectQueue(limit: 10)
        XCTAssertFalse(after.contains { $0.id == tonight.id })

        let collections = try await harness.store.subjectCollections(minimumSize: 1)
        XCTAssertEqual(collections.map(\.tag), ["smashing pumpkins"])
        let listed = try await harness.store.list(matching: "", scope: .all, collection: "smashing pumpkins")
        XCTAssertEqual(listed.map(\.id), [tonight.id])
        let names = try await harness.store.knownSubjectNames(limit: 10)
        XCTAssertEqual(names, ["Smashing Pumpkins"])
    }
}

final class BackgroundRetryListTests: XCTestCase {
    func testParkedKeyWaitsAWeekAndRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        var list = BackgroundRetryList()
        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(list.waitSeconds(now: now))
        list.park("id:abc", now: now)
        list.write(to: url)
        let loaded = BackgroundRetryList.load(from: url)
        XCTAssertTrue(loaded.isWaiting("id:abc", now: now.addingTimeInterval(10)))
        XCTAssertFalse(loaded.isWaiting("id:abc", now: now.addingTimeInterval(BackgroundRetryList.week)))
        XCTAssertEqual(loaded.dueKeys(now: now.addingTimeInterval(BackgroundRetryList.week)), ["id:abc"])
        XCTAssertEqual(loaded.waitSeconds(now: now), BackgroundRetryList.week)
        var cleared = loaded
        cleared.clear("id:abc")
        XCTAssertTrue(cleared.dueKeys(now: now).isEmpty)
        try Data("{".utf8).write(to: url)
        XCTAssertEqual(BackgroundRetryList.load(from: url).nextRetryByKey, [:])
    }
}

final class SharedArchivePathTests: XCTestCase {
    func testLoadCatalogMatchesTheFolderName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(try AppDataStore.loadCatalog(root: root))
        try AppDataStore.record(archivePath: "/Volumes/media/videos/youtube-dl", root: root, createRoot: true)
        try AppDataStore.record(archivePath: "/tmp/other", root: root, createRoot: true)
        let catalog = try XCTUnwrap(try AppDataStore.loadCatalog(root: root))
        XCTAssertEqual(
            AppDataStore.archives(matchingFolderName: "YouTube-DL", in: catalog).map(\.archivePath),
            ["/Volumes/media/videos/youtube-dl"]
        )
        XCTAssertTrue(AppDataStore.archives(matchingFolderName: "videos", in: catalog).isEmpty)
    }

    func testScanStoresTheCatalogArchivePath() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Clip.mp4", "not a real video")
        try harness.write("Clip.jpg", "thumb")
        try harness.write("Nested/Other.mkv", "x")
        let stored = "/Volumes/media/videos/youtube-dl"

        let summary = try await scan(harness, storedRoot: stored)
        XCTAssertEqual(summary.videosFound, 2)
        XCTAssertTrue(summary.pruned)
        let rows = try await harness.store.list(matching: "", scope: .all)
        XCTAssertEqual(
            Set(rows.map(\.path)),
            ["\(stored)/Clip.mp4", "\(stored)/Nested/Other.mkv"]
        )
        let clip = try await harness.detail(try XCTUnwrap(rows.first { $0.filename == "Clip.mp4" }).id)
        XCTAssertEqual(clip.thumbnailPath, "\(stored)/Clip.jpg")
        XCTAssertEqual(clip.relativeDirectory, "")
        let nested = try await harness.detail(try XCTUnwrap(rows.first { $0.filename == "Other.mkv" }).id)
        XCTAssertEqual(nested.relativeDirectory, "Nested")
        let info = try await harness.store.scanInfo()
        XCTAssertEqual(info.rootPath, stored)

        let again = try await scan(harness, storedRoot: stored)
        XCTAssertEqual(again.updated, 0)
        XCTAssertEqual(again.unchanged, 2)
        XCTAssertEqual(again.removed, 0)

        try harness.remove("Nested/Other.mkv")
        let pruned = try await scan(harness, storedRoot: stored)
        XCTAssertEqual(pruned.removed, 1)
        let remaining = try await harness.count()
        XCTAssertEqual(remaining, 1)
        let left = try await harness.store.list(matching: "", scope: .all)
        XCTAssertEqual(left.map(\.path), ["\(stored)/Clip.mp4"])
    }

    private func scan(_ harness: TestHarness, storedRoot: String) async throws -> ScanSummary {
        try await LibraryScanner.scan(
            root: harness.archive,
            store: harness.store,
            session: ScanSession(),
            storedRoot: storedRoot,
            progress: { _ in }
        )
    }
}

final class StartupCacheTests: XCTestCase {
    func testSnapshotMatchesUntilTheIndexChanges() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-startup-\(UUID().uuidString)", isDirectory: true)
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("index.sqlite").path
        let created = try LibraryStore(path: path)
        await created.close()
        let connection = try SQLiteConnection(path: path)
        try connection.exec(
            "INSERT INTO videos (path, filename, title, indexed_at) VALUES ('/tmp/a.mp4', 'a.mp4', 'Alpha', 10)"
        )
        connection.close()

        let store = try LibraryStore(path: path)
        let before = try await store.indexRevision()
        XCTAssertEqual(before.videoCount, 1)
        XCTAssertEqual(before.favoriteCount, 0)
        XCTAssertEqual(before.newestIndexedAt, 10, accuracy: 0.001)
        let rows = try await store.list(matching: "", scope: .all)
        let size = try XCTUnwrap(StartupCache.byteSize(path))
        let snapshot = StartupSnapshot(
            revision: before,
            databaseSize: size,
            rows: rows,
            collections: [VideoCollection(tag: "alpha", name: "Alpha", count: 1)],
            scan: ScanInfo(rootPath: "/tmp", finishedAt: nil)
        )
        try StartupCache.write(snapshot, databasePath: path, root: cache)
        let loaded = try XCTUnwrap(StartupCache.load(databasePath: path, root: cache))
        XCTAssertEqual(loaded, snapshot)
        XCTAssertTrue(loaded.matches(revision: before, databaseSize: size))
        XCTAssertEqual(loaded.displayedRows(watch: .all, favoritesOnly: false, recentOnly: false, searching: false, collection: nil)?.map(\.title), ["Alpha"])
        XCTAssertNil(loaded.displayedRows(watch: .all, favoritesOnly: false, recentOnly: false, searching: true, collection: nil))

        let id = try XCTUnwrap(rows.first?.id)
        try await store.setFavorite(videoID: id, isFavorite: true)
        let favorited = try await store.indexRevision()
        XCTAssertEqual(favorited.favoriteCount, 1)
        XCTAssertFalse(loaded.matches(revision: favorited, databaseSize: size))
        let watchedAt = Date(timeIntervalSince1970: 80)
        try await store.setWatch(videoID: id, progress: WatchProgress(status: .inProgress, position: 12, updatedAt: watchedAt))
        let watched = try await store.indexRevision()
        XCTAssertEqual(watched.newestWatchUpdate, watchedAt.timeIntervalSince1970, accuracy: 0.001)
        try await store.recordView(videoID: id, at: Date(timeIntervalSince1970: 90))
        let played = try await store.indexRevision()
        XCTAssertEqual(played.recentCount, 1)
        XCTAssertEqual(played.newestRecentView, 90, accuracy: 0.001)
        let favorites = loaded.displayedRows(watch: .all, favoritesOnly: true, recentOnly: false, searching: false, collection: nil)
        XCTAssertEqual(favorites?.count, 0)
        await store.close()
    }
}

final class LibraryChangeTests: XCTestCase {
    private func row(_ id: Int64, viewed: Double = 0) -> VideoListRow {
        VideoListRow.make(
            id: id, path: "/a/\(id).mp4", filename: "\(id).mp4", title: "\(id)", uploader: "", channel: "",
            uploadDate: nil, fileMTime: 0, duration: 100, fileSize: 1, videoID: nil, webpageURL: nil,
            watchStatus: .unwatched, watchPosition: 0, isFavorite: false, thumbnailPath: nil, viewedAt: viewed
        )
    }

    private func snapshot(_ rows: [VideoListRow]) -> StartupSnapshot {
        let revision = IndexRevision(
            videoCount: rows.count, favoriteCount: 0, recentCount: rows.count { $0.viewedSort > 0 },
            newestIndexedAt: 1, newestWatchUpdate: 50, newestFavoriteUpdate: 0,
            newestRecentView: rows.map(\.viewedSort).max() ?? 0, newestAssignment: 0, newestTagFetch: 0
        )
        return StartupSnapshot(
            revision: revision, databaseSize: revision.stamp, rows: rows, collections: [],
            scan: ScanInfo(rootPath: "/a", finishedAt: nil)
        )
    }

    func testAChangeIsAppliedWithoutReadingTheListAgain() throws {
        let start = snapshot([row(1), row(2)])
        var after = start.revision
        after.newestWatchUpdate = 60
        let watched = WatchProgress(status: .watched, position: 0, updatedAt: Date(timeIntervalSince1970: 60))
        let marked = try XCTUnwrap(start.applying(.watch(watched), to: [2], before: start.revision, after: after))
        XCTAssertEqual(marked.rows.map(\.watchStatus), [.unwatched, .watched])
        XCTAssertTrue(marked.matches(revision: after, databaseSize: after.stamp))

        var favorite = after
        favorite.favoriteCount = 1
        favorite.newestFavoriteUpdate = 61
        let liked = try XCTUnwrap(marked.applying(.favorite(true), to: [1], before: after, after: favorite))
        XCTAssertEqual(liked.rows.map(\.isFavorite), [true, false])
    }

    func testAChangeFromAnotherDeviceReadsTheListAgain() {
        let start = snapshot([row(1), row(2)])
        let date = Date(timeIntervalSince1970: 60)
        let watched = WatchProgress(status: .watched, position: 0, updatedAt: date)
        var earlier = start.revision
        earlier.newestWatchUpdate = 55
        var after = start.revision
        after.newestWatchUpdate = 60
        XCTAssertNil(start.applying(.watch(watched), to: [1], before: earlier, after: after))
        // Comments that arrived since the list was read do not make it old. Anything it shows does.
        var commented = start.revision
        commented.newestCommentFetch = 90
        commented.commentCount = 30
        commented.newestWatchUpdate += 0.0000001
        XCTAssertFalse(start.matches(revision: commented, databaseSize: commented.stamp))
        XCTAssertTrue(start.caughtUp(with: commented).matches(revision: commented, databaseSize: commented.stamp))
        XCTAssertFalse(start.caughtUp(with: earlier).matches(revision: earlier, databaseSize: earlier.stamp))
        after.newestWatchUpdate = 62
        XCTAssertNil(start.applying(.watch(watched), to: [1], before: start.revision, after: after))
        after.newestWatchUpdate = 60
        after.videoCount = 3
        XCTAssertNil(start.applying(.watch(watched), to: [1], before: start.revision, after: after))
        after = start.revision
        after.favoriteCount = 2
        XCTAssertNil(start.applying(.favorite(true), to: [1], before: start.revision, after: after))
        XCTAssertNil(start.applying(.favorite(true), to: [9], before: start.revision, after: after))
    }

    func testTheOldestViewMakesRoomForANewOne() throws {
        let start = snapshot([row(1, viewed: 10), row(2, viewed: 20), row(3)])
        var after = start.revision
        after.newestRecentView = 30
        let seen = try XCTUnwrap(start.applying(
            .viewed(Date(timeIntervalSince1970: 30)), to: [3], before: start.revision, after: after
        ))
        XCTAssertEqual(seen.rows.map(\.viewedSort), [0, 20, 30])
    }

    func testAnEarlyEndIsNotTheEndOfTheVideo() {
        XCTAssertFalse(WatchRules.reachedEnd(position: 45, duration: 600))
        XCTAssertFalse(WatchRules.reachedEnd(position: 3000, duration: 3600))
        XCTAssertFalse(WatchRules.reachedEnd(position: 0, duration: nil))
        XCTAssertTrue(WatchRules.reachedEnd(position: 598, duration: 600))
        XCTAssertTrue(WatchRules.reachedEnd(position: 56, duration: 60))
        XCTAssertTrue(WatchRules.reachedEnd(position: 0, duration: 3))
        XCTAssertTrue(WatchRules.reachedEnd(position: 90, duration: nil))
    }

    func testDownloadsStopAfterFiveWithoutAnAnswer() {
        var run = UnansweredRun()
        for index in 0..<4 { run.unanswered("\(index)") }
        XCTAssertFalse(run.shouldStop)
        run.answered()
        for index in 0..<5 { run.unanswered("\(index)") }
        XCTAssertTrue(run.shouldStop)
        XCTAssertEqual(run.keys.count, 5)
    }
}

final class CommentTests: XCTestCase {
    func testParseKeepsALikeCountOfOneAndSkipsReplies() throws {
        let json = """
        {
          "id": "abc",
          "title": "Hello",
          "comments": [
            {"id": "c1", "author": "Ada", "text": "Nice", "like_count": 1, "timestamp": 1700000000, "parent": "root"},
            {"id": "c2", "author": "Bob", "text": "A reply", "parent": "c1", "like_count": 3},
            {"id": "c1", "author": "Ada", "text": "Duplicate", "like_count": 9},
            {"id": "c3", "author": "Cam", "text": "   ", "like_count": 4},
            {"author": "Dee", "text": "No id", "like_count": true}
          ]
        }
        """.data(using: .utf8)!
        let comments = try XCTUnwrap(YouTubeComments.parse(data: json))
        XCTAssertEqual(comments.map(\.id), ["c1", "comment-2"])
        XCTAssertEqual(comments[0].author, "Ada")
        XCTAssertEqual(comments[0].text, "Nice")
        XCTAssertEqual(comments[0].likeCount, 1)
        XCTAssertEqual(comments[0].publishedAt, 1_700_000_000)
        XCTAssertEqual(comments[1].author, "Dee")
        XCTAssertEqual(comments[1].likeCount, 0)
        XCTAssertNil(comments[1].publishedAt)
    }

    func testParseReturnsEmptyWhenTheVideoHasNoCommentsKey() {
        let json = #"{"id":"abc","title":"Hello"}"#.data(using: .utf8)!
        XCTAssertEqual(YouTubeComments.parse(data: json), [])
        let nulls = #"{"id":"abc","comments":null}"#.data(using: .utf8)!
        XCTAssertEqual(YouTubeComments.parse(data: nulls), [])
    }

    func testParseReturnsNilForGarbage() {
        XCTAssertNil(YouTubeComments.parse(data: Data("nope".utf8)))
        XCTAssertNil(YouTubeComments.parse(data: Data("[1,2]".utf8)))
        XCTAssertNil(YouTubeComments.parse(data: #"{"id":"abc","comments":{"bad":true}}"#.data(using: .utf8)!))
    }

    func testSavedCommentsGoWithTheLastCopyAndStayOnSchemaSix() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytviewer-comments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("index.sqlite").path
        let created = try LibraryStore(path: path)
        await created.close()

        let connection = try SQLiteConnection(path: path)
        try connection.exec(
            """
            INSERT INTO videos (path, filename, title, channel, uploader, video_id, webpage_url, indexed_at) VALUES
            ('/tmp/a.mkv', 'a.mkv', 'Kept Title', 'Channel Name', '', 'abc123', 'https://www.youtube.com/watch?v=abc123', 10),
            ('/tmp/b.mkv', 'b.mkv', 'Second Copy', 'Other Channel', '', 'abc123', '', 11),
            ('/tmp/c.mkv', 'c.mkv', 'Uploader Title', '', 'Just Uploader', 'def456', '', 12);
            """
        )
        connection.close()

        let store = try LibraryStore(path: path)
        let queue = try await store.commentFetchQueue()
        XCTAssertEqual(queue.map(\.youtubeID), ["abc123", "def456"])
        XCTAssertEqual(queue[0].title, "Kept Title")
        XCTAssertEqual(queue[0].channel, "Channel Name")
        XCTAssertEqual(queue[1].channel, "Just Uploader")
        let missing = try await store.comments(for: "abc123")
        XCTAssertNil(missing)

        try await store.saveComments(
            youtubeID: "abc123",
            title: "Kept Title",
            channel: "Channel Name",
            webpageURL: "https://www.youtube.com/watch?v=abc123",
            comments: [
                SavedComment(id: "c1", author: "Ada", text: "Nice", likeCount: 1, publishedAt: 1_700_000_000),
                SavedComment(id: "c1", author: "Dup", text: "Ignored", likeCount: 2, publishedAt: nil),
                SavedComment(id: "c2", author: "Bea", text: "Second", likeCount: 0, publishedAt: nil),
            ]
        )
        let loaded = try await store.comments(for: "abc123")
        let saved = try XCTUnwrap(loaded)
        XCTAssertEqual(saved.map(\.id), ["c1", "c2"])
        XCTAssertEqual(saved[0].likeCount, 1)
        XCTAssertEqual(saved[0].publishedAt, 1_700_000_000)
        XCTAssertNil(saved[1].publishedAt)
        let afterSave = try await store.commentFetchQueue()
        XCTAssertEqual(afterSave.map(\.youtubeID), ["def456"])
        let stillOnDisk = try await store.archivedComments()
        XCTAssertEqual(stillOnDisk, [])

        try await store.saveComments(
            youtubeID: "def456",
            title: "Uploader Title",
            channel: "Just Uploader",
            webpageURL: "",
            comments: []
        )
        let emptyFetch = try await store.comments(for: "def456")
        XCTAssertEqual(emptyFetch, [])
        let caughtUp = try await store.commentFetchQueue()
        XCTAssertEqual(caughtUp, [])

        let discarded = try await store.discardEmptyCommentFetches()
        XCTAssertEqual(discarded, 1)
        let retried = try await store.comments(for: "def456")
        XCTAssertNil(retried)
        let again = try await store.commentFetchQueue()
        XCTAssertEqual(again.map(\.youtubeID), ["def456"])
        let keptBeforePrune = try await store.comments(for: "abc123")
        XCTAssertEqual(keptBeforePrune?.map(\.id), ["c1", "c2"])

        try await store.saveAvailability(youtubeID: "abc123", gone: true)
        let first = try await store.prune(keeping: ["/tmp/b.mkv", "/tmp/c.mkv"])
        XCTAssertEqual(first, 1)
        let shared = try await store.comments(for: "abc123")
        XCTAssertEqual(shared?.map(\.text), ["Nice", "Second"], "Another copy still uses them.")

        let removed = try await store.prune(keeping: ["/tmp/c.mkv"])
        XCTAssertEqual(removed, 1)
        let left = try await store.count()
        XCTAssertEqual(left, 1)
        let archived = try await store.archivedComments()
        XCTAssertEqual(archived, [])
        let gone = try await store.comments(for: "abc123")
        XCTAssertNil(gone)
        let targets = try await store.commentTargets(youtubeIDs: ["abc123", "def456"])
        XCTAssertEqual(targets.map(\.youtubeID), ["def456"])
        await store.close()

        let check = try SQLiteConnection(path: path)
        XCTAssertEqual(try check.queryInt64("PRAGMA user_version"), 6)
        XCTAssertEqual(try check.queryInt64("SELECT COUNT(*) FROM video_comment"), 0)
        XCTAssertEqual(try check.queryInt64("SELECT COUNT(*) FROM youtube_availability"), 0)
        check.close()
    }
}

final class ThumbnailFetchTests: XCTestCase {
    func testImageBytesRejectAnythingThatIsNotAThumbnail() {
        XCTAssertEqual(ThumbnailFile.imageExtension(for: Data([0xFF, 0xD8, 0xFF, 0xD9])), "jpg")
        XCTAssertEqual(
            ThumbnailFile.imageExtension(for: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])),
            "png"
        )
        var webp = Data("RIFF".utf8)
        webp.append(contentsOf: [0, 0, 0, 0])
        webp.append(contentsOf: "WEBP".utf8)
        XCTAssertEqual(ThumbnailFile.imageExtension(for: webp), "webp")
        XCTAssertNil(ThumbnailFile.imageExtension(for: Data("GIF89a".utf8)))
        XCTAssertNil(ThumbnailFile.imageExtension(for: Data()))
        var huge = Data([0xFF, 0xD8, 0xFF])
        huge.append(Data(count: ThumbnailFile.maximumBytes))
        XCTAssertNil(ThumbnailFile.imageExtension(for: huge))
    }

    func testPreferredImageSkipsAFileWhoseBytesDoNotMatch() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-thumbs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        try Data("not a webp".utf8).write(to: directory.appendingPathComponent("thumb.webp"))
        try jpeg.write(to: directory.appendingPathComponent("thumb.jpg"))
        try Data("notes".utf8).write(to: directory.appendingPathComponent("yt-dlp.err"))
        XCTAssertEqual(ThumbnailFile.preferredImageData(in: directory), jpeg)
        XCTAssertFalse(ThumbnailFile.keepsDownloadedPath("/videos/Clip.jpg", videoPath: "/videos/Clip.mp4"))
        XCTAssertTrue(ThumbnailFile.keepsDownloadedPath("/var/lib/thumbnails/1.jpg", videoPath: "/videos/Clip.mp4"))
    }

    func testRevisionWithoutAThumbnailFetchStillDecodes() throws {
        let json = """
        {"videoCount":2,"favoriteCount":1,"recentCount":0,"newestIndexedAt":3,"newestWatchUpdate":4,"newestFavoriteUpdate":5,"newestRecentView":6,"newestAssignment":7,"newestTagFetch":8,"newestCommentFetch":9,"commentCount":10}
        """.data(using: .utf8)!
        let revision = try JSONDecoder().decode(IndexRevision.self, from: json)
        XCTAssertEqual(revision.videoCount, 2)
        XCTAssertEqual(revision.commentCount, 10)
        XCTAssertEqual(revision.newestThumbnailFetch, 0)
        let again = try JSONDecoder().decode(IndexRevision.self, from: JSONEncoder().encode(revision))
        XCTAssertEqual(again, revision)
    }

    func testQueueAdoptsASidecarAndKeepsADownloadedThumbnail() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Missing [aaaaaaaaaaa].mp4", "one")
        try harness.write("Adopt [bbbbbbbbbbb].mp4", "two")
        try harness.write("Sidecar [ccccccccccc].mp4", "three")
        try harness.write("Sidecar [ccccccccccc].jpg", "picture")
        try harness.write("Notes.mp4", "local")
        _ = try await harness.scan()

        let first = try await harness.store.thumbnailFetchQueue()
        XCTAssertEqual(Set(first.pending.map(\.videoID)), ["aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertTrue(first.ready.isEmpty)
        let withSidecar = try await harness.rows(matching: "Sidecar", scope: .filename)
        XCTAssertEqual(withSidecar.first?.thumbnailPath?.hasSuffix("Sidecar [ccccccccccc].jpg"), true)

        let adoptURL = harness.archive.appendingPathComponent("Adopt [bbbbbbbbbbb].jpg")
        try Data([0xFF, 0xD8, 0xFF, 0x10]).write(to: adoptURL)
        let adopted = try await harness.store.thumbnailFetchQueue()
        XCTAssertEqual(adopted.pending.map(\.videoID), ["aaaaaaaaaaa"])
        XCTAssertEqual(adopted.ready.count, 1)
        let adoptedDetail = try await harness.detail(adopted.ready[0].id)
        XCTAssertEqual(adoptedDetail.thumbnailPath?.hasSuffix("Adopt [bbbbbbbbbbb].jpg"), true)

        let missing = try XCTUnwrap(adopted.pending.first)
        let recorded = try await harness.store.recordThumbnailMiss(videoID: missing.id)
        XCTAssertTrue(recorded)
        let afterMiss = try await harness.store.indexRevision()
        XCTAssertGreaterThan(afterMiss.newestThumbnailFetch, 0)
        let again = try await harness.store.recordThumbnailMiss(videoID: missing.id)
        XCTAssertFalse(again)
        let still = try await harness.store.indexRevision()
        XCTAssertEqual(still.newestThumbnailFetch, afterMiss.newestThumbnailFetch, accuracy: 0.001)
        let empty = try await harness.store.thumbnailFetchQueue()
        XCTAssertTrue(empty.pending.isEmpty)

        let targets = try await harness.store.thumbnailFetchTargets(
            matchingKeys: ["id:aaaaaaaaaaa", "id:missing-from-library"]
        )
        XCTAssertEqual(targets.map(\.videoID), ["aaaaaaaaaaa"])

        let storedThumb = harness.root.appendingPathComponent("kept/1.jpg").path
        try await harness.store.assignFetchedThumbnail(videoID: missing.id, path: storedThumb)
        let assigned = try await harness.detail(missing.id)
        XCTAssertEqual(assigned.thumbnailPath, storedThumb)
        let unchanged = try await harness.scan()
        XCTAssertEqual(unchanged.updated, 0)
        let kept = try await harness.detail(missing.id)
        XCTAssertEqual(kept.thumbnailPath, storedThumb)

        try Data("one-more".utf8).write(to: harness.archive.appendingPathComponent("Missing [aaaaaaaaaaa].mp4"))
        _ = try await harness.scan()
        let afterEdit = try await harness.detail(missing.id)
        XCTAssertEqual(afterEdit.thumbnailPath, storedThumb)

        try harness.remove("Sidecar [ccccccccccc].jpg")
        try Data("three-more".utf8).write(to: harness.archive.appendingPathComponent("Sidecar [ccccccccccc].mp4"))
        _ = try await harness.scan()
        let cleared = try await harness.rows(matching: "Sidecar", scope: .filename)
        XCTAssertNil(cleared.first?.thumbnailPath)

        let found = try await harness.store.thumbnailFetchTargets(matchingKeys: ["id:aaaaaaaaaaa"])
        XCTAssertTrue(found.isEmpty, "A video whose download worked is not asked for again.")

        let removed = try await harness.store.prune(keeping: [])
        XCTAssertEqual(removed, 4)
        await harness.store.close()
        let check = try SQLiteConnection(path: harness.root.appendingPathComponent("index.sqlite").path)
        XCTAssertEqual(try check.queryInt64("PRAGMA user_version"), 6)
        XCTAssertEqual(try check.queryInt64("SELECT COUNT(*) FROM thumbnail_fetch"), 0)
        check.close()
    }

    func testFrameSnapshotQueueWaitsForTheDownloadAndGivesWayToIt() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("Gone [aaaaaaaaaaa].mp4", "one")
        try harness.write("Notes.mp4", "local")
        _ = try await harness.scan()
        let pending = try await harness.store.thumbnailFetchQueue().pending
        let gone = try XCTUnwrap(pending.first?.id)

        let before = try await harness.store.frameSnapshotQueue()
        XCTAssertEqual(before.map { ($0.path as NSString).lastPathComponent }, ["Notes.mp4"])
        _ = try await harness.store.recordThumbnailMiss(videoID: gone)
        let after = try await harness.store.frameSnapshotQueue()
        XCTAssertEqual(after.count, 2)

        let frame = harness.root.appendingPathComponent("kept/1-frame.jpg").path
        let assigned = try await harness.store.assignFrameSnapshot(videoID: gone, path: frame)
        XCTAssertTrue(assigned)
        _ = try await harness.scan()
        let kept = try await harness.detail(gone)
        XCTAssertEqual(kept.thumbnailPath, frame)

        let downloaded = harness.root.appendingPathComponent("kept/1.webp").path
        try await harness.store.assignFetchedThumbnail(videoID: gone, path: downloaded)
        let late = try await harness.store.assignFrameSnapshot(videoID: gone, path: frame)
        XCTAssertFalse(late)
        let final = try await harness.detail(gone)
        XCTAssertEqual(final.thumbnailPath, downloaded)
    }

    func testFrameScorePrefersAPictureOverAFlatFrame() {
        let count = FrameSnapshot.sampleWidth * FrameSnapshot.sampleHeight
        let black = Data(count: count)
        let picture = Data((0..<count).map { UInt8(60 + ($0 * 37) % 120) })
        XCTAssertGreaterThan(FrameSnapshot.score(gray: picture), FrameSnapshot.score(gray: black))
        XCTAssertEqual(FrameSnapshot.score(gray: Data([1, 2, 3])), 0)
        for time in FrameSnapshot.sampleTimes(duration: 100) {
            XCTAssertTrue((15...75).contains(time))
        }
    }

    func testReplacingAFileKeepsTheNewBytes() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-replace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("list.json")
        let temporary = directory.appendingPathComponent("list.json.tmp")
        try Data("old".utf8).write(to: file)
        try Data("new".utf8).write(to: temporary)
        try FileReplacement.replace(file, with: temporary)
        XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))

        let retryURL = directory.appendingPathComponent("retry.json")
        var retries = BackgroundRetryList.load(from: retryURL)
        retries.park("1")
        retries.write(to: retryURL)
        retries.park("2")
        retries.write(to: retryURL)
        let loaded = BackgroundRetryList.load(from: retryURL)
        XCTAssertTrue(loaded.isWaiting("1", now: Date()))
        XCTAssertTrue(loaded.isWaiting("2", now: Date()))
    }
}

final class ReviewFixTests: XCTestCase {
    func testAbsurdNumbersInAnInfoFileAreLeftOut() throws {
        for number in ["1e30", "9.3e18", "9223372036854775808", "-1e30", "1e308"] {
            let json = #"{"id":"a","title":"T","view_count":N,"duration":N,"upload_date":N,"epoch":N,"tags":[N]}"#
                .replacingOccurrences(of: "N", with: number)
            let parsed = try XCTUnwrap(Metadata.parse(data: Data(json.utf8)), number)
            XCTAssertNil(parsed.viewCount, number)
            XCTAssertNil(parsed.duration, number)
            XCTAssertNil(parsed.fetchedAt, number)
        }
        let usual = try XCTUnwrap(Metadata.parse(data: Data(#"{"id":7,"view_count":12.0,"duration":61.5}"#.utf8)))
        XCTAssertEqual(usual.viewCount, 12)
        XCTAssertEqual(usual.duration, 61.5)
        XCTAssertEqual(usual.videoID, "7")
        // A length that an earlier version stored.
        XCTAssertEqual(Format.duration(1e30), "—")
        XCTAssertEqual(Format.duration(3_661), "1:01:01")
        XCTAssertEqual(Format.hours(1e30), "0 minutes")
    }

    func testFileSizesReadLikeTheSystemFormatter() {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        #if os(Linux)
        var counts: [Int64] = [0, 1, 2, 999]
        var power: Int64 = 1_000
        while power <= 1_000_000_000_000_000 {
            for step: Int64 in [0, 1, 4, 5, 9] {
                counts.append(power + step * power / 100)
                counts.append(power + step * power / 10)
                counts.append(power * 999 + step * power / 10)
            }
            if power < 1_000_000_000_000_000 { counts.append(power * 1_000 - 1) }
            counts += [power * 5 / 4, power * 7 / 2]
            power *= 1_000
        }
        var seed: UInt64 = 7
        for _ in 0..<3_000 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            counts.append(Int64(seed >> 24) >> Int64((seed >> 3) % 31))
        }
        for count in counts { XCTAssertEqual(Format.fileSize(count), formatter.string(fromByteCount: count), "\(count)") }
        #endif
    }

    func testAFastClockDoesNotHideLaterChanges() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("A.mp4", "a")
        try harness.write("B.mp4", "b")
        _ = try await harness.scan()
        let ids = try await harness.rows(matching: "", scope: .all).map(\.id)
        let now = Date()
        func save(_ id: Int64, _ position: Double, ahead: Double) async throws -> StoredWatch {
            try await harness.store.setWatch(
                videoID: id,
                progress: WatchProgress(status: .inProgress, position: position, updatedAt: now.addingTimeInterval(ahead)),
                now: now
            )
        }
        let fast = try await save(ids[0], 60, ahead: 600)
        XCTAssertEqual(fast.after, now.timeIntervalSince1970, accuracy: 0.001)
        let first = try await harness.store.indexRevision()
        XCTAssertEqual(first.newestWatchUpdate, fast.after)
        // This device's clock is behind.
        let slow = try await save(ids[1], 90, ahead: -30)
        XCTAssertEqual(slow.before, fast.after)
        let second = try await harness.store.indexRevision()
        XCTAssertTrue(second.hasOtherList(than: first))

        try await harness.store.recordView(videoID: ids[0], at: now.addingTimeInterval(600))
        let third = try await harness.store.indexRevision()
        try await harness.store.recordView(videoID: ids[0], at: now.addingTimeInterval(-30))
        let fourth = try await harness.store.indexRevision()
        XCTAssertTrue(fourth.hasOtherList(than: third))
        await harness.store.close()
    }

    func testOwnProgressDoesNotHideAnotherDevicesChange() {
        var known = IndexRevision.empty
        known.newestWatchUpdate = 100
        var alone = known
        alone.note(StoredWatch(before: 100, after: 110), at: Date(timeIntervalSince1970: 110))
        XCTAssertEqual(alone.newestWatchUpdate, 110)
        // Another device stored something at 105 that this one has not read yet.
        var late = known
        late.note(StoredWatch(before: 105, after: 110), at: Date(timeIntervalSince1970: 110))
        XCTAssertEqual(late.newestWatchUpdate, 100)
        var olderServer = known
        olderServer.note(nil, at: Date(timeIntervalSince1970: 110))
        XCTAssertEqual(olderServer.newestWatchUpdate, 110)
    }
}

final class LatePlaceTests: XCTestCase {
    func testALatePlaceDoesNotReplaceWhatAnotherDeviceStoredSince() async throws {
        let harness = try TestHarness()
        defer { harness.destroy() }
        try harness.write("A.mp4", "a")
        try harness.write("B.mp4", "b")
        _ = try await harness.scan()
        let ids = try await harness.rows(matching: "", scope: .all).map(\.id)
        let now = Date()
        func save(_ id: Int64, _ position: Double, age: Double?, clock: Double = 0) async throws -> StoredWatch {
            let made = now.addingTimeInterval(clock - (age ?? 0))
            return try await harness.store.setWatch(
                videoID: id, progress: WatchProgress(status: .inProgress, position: position, updatedAt: made),
                age: age, now: now
            )
        }
        func position(_ id: Int64) async throws -> Double? { try await harness.store.detail(id: id)?.watchPosition }

        // The TV went on 10 minutes ago. The phone stopped an hour ago and only now reaches the server.
        _ = try await harness.store.setWatch(
            videoID: ids[0],
            progress: WatchProgress(status: .inProgress, position: 900, updatedAt: now.addingTimeInterval(-600)),
            now: now.addingTimeInterval(-600)
        )
        let late = try await save(ids[0], 300, age: 3_600)
        XCTAssertFalse(late.isChange)
        let kept = try await position(ids[0])
        XCTAssertEqual(kept, 900)
        // The age counts, so a clock that is an hour fast makes no difference.
        let fast = try await save(ids[0], 300, age: 3_600, clock: 3_600)
        XCTAssertFalse(fast.isChange)

        // Another video of the same library changed since, but not this one.
        let other = try await save(ids[1], 300, age: 3_600)
        XCTAssertTrue(other.isChange)
        let stored = try await position(ids[1])
        XCTAssertEqual(stored, 300)
        // The place that was reached last wins, and a place without an age does as before.
        let newer = try await save(ids[0], 1_000, age: 60)
        XCTAssertTrue(newer.isChange)
        let older = try await save(ids[0], 10, age: nil)
        XCTAssertTrue(older.isChange)
        await harness.store.close()
    }

    func testUnsavedPlacesOutliveTheApp() throws {
        let suite = "unsaved-watch-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = WatchProgress(status: .inProgress, position: 40, updatedAt: Date(timeIntervalSince1970: 1_000.25))
        let second = WatchProgress(status: .inProgress, position: 50, updatedAt: Date(timeIntervalSince1970: 1_010))

        var unsaved = UnsavedWatches(library: "a", defaults: defaults)
        unsaved.keep(first, for: "7")
        XCTAssertEqual(UnsavedWatches(library: "a", defaults: defaults).waiting, ["7": first])
        XCTAssertTrue(UnsavedWatches(library: "b", defaults: defaults).waiting.isEmpty)

        // Still paused there, an hour later.
        let again = WatchProgress(status: .inProgress, position: 40.1, updatedAt: Date(timeIntervalSince1970: 4_600))
        XCTAssertEqual(unsaved.keep(again, for: "7"), first)
        // The answer for the first place comes after the video went on.
        unsaved.keep(second, for: "7")
        XCTAssertFalse(unsaved.forget(first, for: "7"))
        XCTAssertEqual(unsaved.waiting, ["7": second])
        XCTAssertTrue(unsaved.forget(second, for: "7"))
        XCTAssertTrue(UnsavedWatches(library: "a", defaults: defaults).waiting.isEmpty)
    }
}
