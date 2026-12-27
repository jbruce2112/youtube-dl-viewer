import XCTest
@testable import YouTubeDLViewerCore

final class DuplicatesTests: XCTestCase {
    private func copy(
        _ id: Int64, _ title: String = "Same", yt: String = "", length: Double? = 100, size: Int64 = 1_000_000,
        codec: String = "h264", height: Int = 1080, read: Bool? = true, uploaded: String? = nil,
        marked: Bool = false, name: String? = nil
    ) -> DuplicateCopy {
        DuplicateCopy(
            id: id, path: name ?? "/videos/\(id).mkv", title: title, youtubeID: yt, uploadDate: uploaded,
            duration: length, fileSize: size, readable: read, videoCodec: codec, audioCodec: "opus",
            width: height * 16 / 9, height: height, isMarked: marked
        )
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-duplicates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    func testSuggestionPrefersResolutionThenQualityForTheCodec() {
        let resolution = DuplicateFinder.makeGroup(.sameVideo, [copy(1, size: 9_000_000, height: 720), copy(2)])
        XCTAssertEqual(resolution.suggestedID, 2)
        XCTAssertEqual(resolution.suggestionReason, "Higher resolution")
        XCTAssertNil(resolution.caution)

        let codec = DuplicateFinder.makeGroup(.sameVideo, [copy(1, size: 1_200_000), copy(2, codec: "av1")])
        XCTAssertEqual(codec.suggestedID, 2, "A smaller AV1 file can look better than a larger H.264 one.")

        let cut = DuplicateFinder.makeGroup(.sameVideo, [copy(1, length: 40, height: 2160), copy(2)])
        XCTAssertEqual(cut.suggestedID, 2)
        XCTAssertTrue(cut.caution?.contains("1:00") == true)

        let broken = DuplicateFinder.makeGroup(.sameVideo, [copy(1, size: 9_000_000, read: false), copy(2)])
        XCTAssertEqual(broken.suggestedID, 2)
        let unread = DuplicateFinder.makeGroup(.sameVideo, [copy(1, size: 9_000_000, read: nil), copy(2)])
        XCTAssertEqual(unread.suggestedID, 1, "A copy that has not been read does not lose for that reason.")
        XCTAssertNotNil(unread.caution)
        XCTAssertEqual(
            DuplicateFinder.makeGroup(.sameVideo, [copy(2), copy(1)]).suggestionReason, "The copies look the same"
        )
        XCTAssertEqual(
            DuplicateFinder.makeGroup(.likely, [copy(1, uploaded: "20200101"), copy(2, uploaded: "20100101")]).suggestedID, 2
        )
    }

    func testLikelyMatchesNeedTheSameNumbersAndLength() {
        func likely(_ a: DuplicateCopy, _ b: DuplicateCopy) -> Bool {
            DuplicateFinder.groups([a, b]).contains { $0.kind == .likely }
        }
        XCTAssertTrue(likely(copy(1, "Café Tour: The Movie!", yt: "a"), copy(2, "cafe tour the movie", yt: "b", length: 102)))
        XCTAssertFalse(likely(copy(1, "Big Show Season 1 Part 1"), copy(2, "Big Show Season 1 Part 2")))
        XCTAssertFalse(likely(copy(1, "One Song"), copy(2, "One Song", length: 110)))
        XCTAssertFalse(likely(copy(1, "One Song"), copy(2, "One Song", length: nil)))
        XCTAssertFalse(likely(copy(1, "First Song"), copy(2, "Other Song")))

        let groups = DuplicateFinder.groups([copy(1, yt: "a"), copy(2, yt: "a", height: 720), copy(3, yt: "b")])
        XCTAssertEqual(groups.map(\.kind), [.sameVideo, .likely])
        XCTAssertEqual(Set(groups[1].copies.map(\.id)), [1, 3], "The suggested copy stands for its group.")
    }

    func testWarnsWhenNoCopyWouldStay() {
        func losing(_ marked: Set<Int64>) -> [DuplicateGroup.Kind] {
            let copies = [
                copy(1, yt: "a", marked: marked.contains(1)),
                copy(2, yt: "a", height: 720, marked: marked.contains(2)),
                copy(3, yt: "b", marked: marked.contains(3)),
            ]
            return DuplicateFinder.groups(copies).filter(\.noneStays).map(\.kind)
        }
        XCTAssertEqual(losing([2]), [])
        XCTAssertEqual(losing([1, 3]), [], "The other copy with the same id stays.")
        XCTAssertEqual(losing([1, 2]), [.sameVideo], "A likely match does not count as a copy.")
        XCTAssertEqual(losing([1, 2, 3]), [.sameVideo, .likely])
    }

    func testSidecarsStayWithAVideoThatStays() {
        let names = ["a.mkv", "a.mp4", "a.jpg", "a.mkv.info.json", "a.part2.mkv", "a.part2.jpg", "a.en.vtt", "a.m4a", "ab.jpg"]
        func sidecars(_ video: String, _ removing: Set<String>) -> [String] {
            DuplicateFiles.sidecars(of: video, removing: removing, in: names)
        }
        XCTAssertEqual(sidecars("a.mkv", ["a.mkv"]), ["a.mkv.info.json"])
        XCTAssertEqual(sidecars("a.mkv", ["a.mkv", "a.mp4"]), ["a.jpg", "a.mkv.info.json", "a.en.vtt"])
        XCTAssertEqual(sidecars("a.part2.mkv", ["a.part2.mkv"]), ["a.part2.jpg"])
    }

    func testArchiveFolder() throws {
        XCTAssertEqual(try DuplicateFiles.validatedFolder(" /mnt/my videos// "), "/mnt/my videos")
        XCTAssertNil(try DuplicateFiles.validatedFolder(" "))
        for bad in ["videos", "/a/../b", "/a\nb"] {
            XCTAssertThrowsError(try DuplicateFiles.validatedFolder(bad))
        }
    }

    func testAChangedOrLinkedFileIsLeftOut() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = LibraryPath.normalize(root.path)
        try Data("12345".utf8).write(to: root.appendingPathComponent("real.mkv"))
        try FileManager.default.createSymbolicLink(
            atPath: archive + "/link.mkv", withDestinationPath: archive + "/real.mkv"
        )
        let modified = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: archive + "/real.mkv")[.modificationDate] as? Date
        )
        var real = copy(1, yt: "a", size: 5, marked: true, name: archive + "/real.mkv")
        real.fileMTime = modified.timeIntervalSince1970
        try FileManager.default.copyItem(atPath: archive + "/real.mkv", toPath: archive + "/other.mkv")
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: archive + "/other.mkv")
        let stored = try XCTUnwrap(
            FileManager.default.attributesOfItem(atPath: archive + "/other.mkv")[.modificationDate] as? Date
        )
        func list(_ keep: String) -> DuplicateFileList {
            var kept = copy(2, yt: "a", size: 5, name: archive + keep)
            kept.fileMTime = stored.timeIntervalSince1970
            let groups = DuplicateFinder.groups([real, kept])
            return DuplicateFiles.list(groups: groups, archive: archive, archiveFolder: "/")
        }
        XCTAssertEqual(list("/other.mkv").paths, "/real.mkv\n")
        XCTAssertEqual(list("/gone.mkv").files, 0)
        XCTAssertTrue(list("/gone.mkv").skipped.first?.contains("copy you keep is missing") == true)
        XCTAssertTrue(list("/link.mkv").skipped.first?.contains("only a link") == true)
        real.fileSize = 6
        XCTAssertTrue(list("/other.mkv").skipped.first?.contains("changed") == true)
        XCTAssertEqual(list("/other.mkv").files, 0)
    }

    /// Marks a copy through the server, runs the listed commands in bash on a throwaway folder, and rescans.
    func testMarkListDeleteAndRescan() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        let folder = archive.appendingPathComponent("Sub $(touch oops)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = "It's \"50%\" off! `x`\n; & [aaaaaaaaaaa]"
        for (name, text) in [
            (old + ".mp4", "old video"), (old + ".info.json", "{\"id\":\"aaaaaaaaaaa\",\"title\":\"Talk\"}"),
            (old + ".en.vtt", "words"), ("Other.mp4", "other"),
        ] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        try Data("new video".utf8).write(to: archive.appendingPathComponent("Talk [aaaaaaaaaaa].mkv"))

        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: root.appendingPathComponent("data", isDirectory: true), token: "test-token", archives: [archive.path]
        ))
        server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let database = try XCTUnwrap(catalog.libraries.first?.database)
        let client = RemoteIndex(baseURL: base, token: "test-token", database: database)
        func rescan() async throws {
            _ = try await client.startRescan(includeSubfolders: true)
            for _ in 0..<100 {
                if try await !client.rescanStatus().running { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTFail("The rescan did not finish.")
        }
        try await rescan()

        let found = try await client.duplicates()
        XCTAssertEqual(found.groups.count, 1)
        let copies = try XCTUnwrap(found.groups.first?.copies)
        let doomed = try XCTUnwrap(copies.first { $0.path.contains("Sub") })
        let kept = try XCTUnwrap(copies.first { $0.id != doomed.id })
        try await client.setFavorite(videoID: doomed.id, isFavorite: true)
        try await client.setWatch(videoID: doomed.id, progress: WatchProgress(status: .inProgress, position: 50, updatedAt: Date()))
        try await client.setWatch(videoID: kept.id, progress: WatchProgress(status: .inProgress, position: 20, updatedAt: Date()))
        let marked = try await client.markDuplicates([doomed.id], marked: true)
        XCTAssertEqual(marked.groups[0].copies.filter(\.isMarked).map(\.id), [doomed.id])
        let before = try await client.detail(id: kept.id)
        XCTAssertEqual(before?.isFavorite, false, "Marking changes nothing else.")

        let moved = try await client.setArchiveFolder("/mnt/some disk/youtube")
        XCTAssertTrue(moved.paths.hasPrefix("/mnt/some disk/youtube/Sub $(touch oops)/It's"))
        let list = try await client.setArchiveFolder(archive.path)
        XCTAssertEqual(list.videos, 1)
        XCTAssertEqual(list.files, 3)
        XCTAssertEqual(list.losing, [])
        XCTAssertEqual(list.skipped, [])
        let commands = list.commands.split(separator: "\n")
        XCTAssertEqual(commands.count, 3)
        guard commands.allSatisfy({ $0.hasPrefix("rm -v -- $'\(archive.path)/") }) else {
            return XCTFail("A command points outside the throwaway folder.")
        }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/bash")
        shell.arguments = ["-c", list.commands]
        shell.currentDirectoryURL = root
        shell.standardOutput = FileHandle.nullDevice
        try shell.run()
        shell.waitUntilExit()
        XCTAssertEqual(shell.terminationStatus, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Other.mp4"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("oops").path))

        let stale = try await client.duplicateFiles()
        XCTAssertEqual(stale.files, 0)
        XCTAssertTrue(stale.skipped.first?.contains("already gone") == true)
        try await rescan()
        let after = try await client.detail(id: kept.id)
        XCTAssertEqual(after?.isFavorite, true)
        XCTAssertEqual(after?.watchPosition, 50)
        let none = try await client.duplicates()
        XCTAssertTrue(none.groups.isEmpty)
        let count = try await client.count()
        XCTAssertEqual(count, 2)
    }

    func testQuotingSurvivesBash() throws {
        for text in ["/a/It's", "/a/$HOME `id` \\ !x \"q\" [b]*", "/a/tab\tline\nq'\\end", "/a/日本語 é"] {
            let shell = Process()
            let output = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/bash")
            shell.arguments = ["-c", "printf %s \(DuplicateFiles.shellQuoted(text))"]
            shell.standardOutput = output
            try shell.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            shell.waitUntilExit()
            XCTAssertEqual(String(decoding: data, as: UTF8.self), text)
        }
    }

    func testAMarkDoesNotPassToAReplacedFile() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(path: root.appendingPathComponent("index.sqlite").path)
        func file(_ name: String, size: Int64) -> IndexedFile {
            IndexedFile(
                path: "/videos/\(name)", filename: name, relativeDirectory: "", title: name, ext: "mkv",
                fileSize: size, fileMTime: 5, infoMTime: 0, infoSize: 0, duration: 10, uploader: "", channel: "",
                uploadDate: nil, videoDescription: "", videoID: "aaaaaaaaaaa", webpageURL: nil, extractor: nil,
                tags: [], playlist: "", viewCount: nil, thumbnailPath: nil, hasInfoJSON: false,
                metadataVersion: ContainerTags.metadataVersion
            )
        }
        try await store.upsert([file("a", size: 1), file("b", size: 2)])
        let id = try await store.videoID(forPath: "/videos/a")
        let a = try XCTUnwrap(id)
        try await store.setDuplicateMarks([a], marked: true)
        let marked = try await store.duplicateCandidates()
        XCTAssertEqual(marked.filter(\.isMarked).map(\.id), [a])
        try await store.upsert([file("a", size: 9)])
        let replaced = try await store.duplicateCandidates()
        XCTAssertFalse(replaced.contains(where: \.isMarked))
        await store.close()
        let check = try SQLiteConnection(path: root.appendingPathComponent("index.sqlite").path)
        XCTAssertEqual(try check.queryInt64("PRAGMA user_version"), 6)
        check.close()
    }
}
