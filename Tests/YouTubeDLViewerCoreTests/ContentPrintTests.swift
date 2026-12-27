import XCTest
@testable import YouTubeDLViewerCore

/// Compares small videos that ffmpeg makes in a throwaway folder.
final class ContentPrintTests: XCTestCase {
    private func ffmpeg() throws -> URL {
        guard let url = FrameSnapshot.executable() else { throw XCTSkip("ffmpeg is not installed.") }
        return url
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-print-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func make(_ arguments: [String], _ destination: URL) throws {
        let process = Process()
        process.executableURL = try ffmpeg()
        process.arguments = ["-nostdin", "-v", "error", "-y"] + arguments + [destination.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    /// Notes that change every quarter second, in an order that depends on `seed`.
    private static func tune(_ seed: Int) -> String {
        "aevalsrc=exprs='0.3*sin(2*PI*t*(300+1500*abs(sin((floor(t*4)+1)*\(seed)*12.9898))))"
            + "+0.2*sin(2*PI*t*(300+1500*abs(sin((floor(t*4)+7)*\(seed)*78.233))))':s=44100:d=40"
    }

    /// Bright shapes that move, on a path that depends on `seed`.
    private static func scene(_ seed: Int) -> String {
        "nullsrc=s=320x180:r=12:d=40,geq=lum='128+100*sin(X/\(20 + seed * 9)+T*\(seed))*cos(Y/\(15 + seed * 7)-T*0.7)':cb=128:cr=128"
    }

    private func clip(_ name: String, scene: Int?, tune: Int?, in root: URL) throws -> URL {
        var arguments: [String] = []
        if let scene { arguments += ["-f", "lavfi", "-i", Self.scene(scene)] }
        if let tune { arguments += ["-f", "lavfi", "-i", Self.tune(tune)] }
        if scene != nil { arguments += ["-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p"] }
        if tune != nil { arguments += ["-c:a", "aac"] }
        let url = root.appendingPathComponent(name)
        try make(arguments, url)
        return url
    }

    private func read(_ url: URL) async throws -> ContentPrint {
        let print = await ContentPrint.read(ffmpeg: try ffmpeg(), path: url.path, duration: 40)
        return try XCTUnwrap(print)
    }

    func testStartsDoNotDependOnTheExactLength() {
        XCTAssertEqual(ContentPrint.starts(duration: nil), [0])
        XCTAssertEqual(ContentPrint.starts(duration: 8), [0])
        XCTAssertEqual(ContentPrint.starts(duration: 250), [0, 15, 45, 105, 225])
        let short = Set(ContentPrint.starts(duration: 956))
        let long = Set(ContentPrint.starts(duration: 958))
        XCTAssertGreaterThanOrEqual(short.intersection(long).count, 5)
    }

    func testTellsCopiesFromOtherVideos() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try clip("source.mp4", scene: 1, tune: 1, in: root)
        let original = try await read(source)

        // Smaller, darker, quieter, with black bars, another codec, and a start that is 2.3 seconds later.
        let copy = root.appendingPathComponent("copy.mkv")
        try make([
            "-ss", "2.3", "-i", source.path,
            "-vf", "scale=160:90,eq=brightness=-0.08:contrast=0.85,pad=214:90:27:0", "-c:v", "mpeg4", "-b:v", "150k",
            "-af", "volume=0.4", "-ar", "22050", "-c:a", "aac", "-b:a", "32k",
        ], copy)
        let reuploaded = try await read(copy)
        XCTAssertEqual(ContentPrint.picture(original, reuploaded), .same)
        XCTAssertEqual(ContentPrint.sound(original, reuploaded), .same)

        let other = try await read(clip("other.mp4", scene: 3, tune: 2, in: root))
        XCTAssertEqual(ContentPrint.picture(original, other), .different)
        XCTAssertEqual(ContentPrint.sound(original, other), .different)

        let redrawn = try await read(clip("redrawn.mp4", scene: 3, tune: 1, in: root))
        XCTAssertEqual(ContentPrint.picture(original, redrawn), .different)
        XCTAssertEqual(ContentPrint.sound(original, redrawn), .same)

        let silent = try await read(clip("silent.mp4", scene: 1, tune: nil, in: root))
        XCTAssertEqual(ContentPrint.picture(original, silent), .same)
        XCTAssertEqual(ContentPrint.sound(original, silent), .unknown)

        let song = try await read(clip("song.m4a", scene: nil, tune: 1, in: root))
        XCTAssertEqual(ContentPrint.picture(original, song), .unknown)
        XCTAssertEqual(ContentPrint.sound(original, song), .same)
        XCTAssertFalse(original.isStill)

        let gone = await ContentPrint.read(ffmpeg: try ffmpeg(), path: root.path + "/gone.mp4", duration: 40)
        XCTAssertNil(gone)
        let junk = root.appendingPathComponent("junk.mp4")
        try Data("not a video".utf8).write(to: junk)
        let unreadable = try await read(junk)
        XCTAssertEqual(ContentPrint.sound(original, unreadable), .unknown)
        XCTAssertEqual(ContentPrint.picture(original, unreadable), .unknown)
    }

    /// Titles that John's library listed wrongly, with made-up files.
    func testTitlesThatNameAnotherSong() {
        func match(_ lhs: String, _ rhs: String) -> DuplicateMatch? {
            func copy(_ id: Int64, _ title: String) -> DuplicateCopy {
                DuplicateCopy(id: id, path: "/videos/\(id).mkv", title: title, youtubeID: "id\(id)", duration: 100)
            }
            return DuplicateFinder.groups([copy(1, lhs), copy(2, rhs)]).first?.match
        }
        for (lhs, rhs) in [
            ("The Smashing Pumpkins - Muzzle (Wells Fargo Center) Philadelphia,Pa 7.28.18 (4K)",
             "The Smashing Pumpkins - Solara (Wells Fargo Center) Philadelphia,Pa 7.28.18 (4K)"),
            ("The Smashing Pumpkins - Cyr (Official Music Video)", "The Smashing Pumpkins - Ramona (Official Music Video)"),
            ("Smashing Pumpkins - This Time - Live at Pine Knob Music Theater in Clarkston, MI on 9-6-23",
             "Smashing Pumpkins - Disarm - Live at Pine Knob Music Theater in Clarkston, MI on 9-6-23"),
        ] {
            XCTAssertNil(match(lhs, rhs), lhs)
        }
        XCTAssertEqual(match("After Dark", "After Dark"), .waiting)
        XCTAssertEqual(
            match("Elon Musk - No One Will Replace Steve Jobs", "Elon Musk Interview - No One Will Replace Steve Jobs"),
            .waiting
        )
        XCTAssertEqual(match("A Band - The Color of Rain Live in Paris", "A Band - The Colour of Rain Live in Paris"), .waiting)
    }

    /// The server compares likely matches by itself, and remembers what the user says about them.
    func testServerComparesAndRemembersDifferentVideos() async throws {
        _ = try ffmpeg()
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        for (name, scene, tune) in [
            ("After Dark [aaaaaaaaaaa].mp4", 1, 1), ("After Dark [bbbbbbbbbbb].mp4", 3, 2),
            ("Long Talk [ccccccccccc].mp4", 1, 3), ("Long Talk [ddddddddddd].mp4", 3, 3),
            ("City Walk [eeeeeeeeeee].mp4", 2, 4), ("City Walk.mp4", 2, 4),
        ] {
            _ = try clip(name, scene: scene, tune: tune, in: archive)
        }
        let server = try IndexServer(options: IndexServerOptions(
            dataRoot: root.appendingPathComponent("data", isDirectory: true), token: "test-token", archives: [archive.path]
        ))
        server.start()
        defer { server.stop() }
        let base = try XCTUnwrap(URL(string: "http://127.0.0.1:\(server.port)"))
        let catalog = try await IndexDirectory.catalog(baseURL: base, token: "test-token")
        let client = RemoteIndex(
            baseURL: base, token: "test-token", database: try XCTUnwrap(catalog.libraries.first?.database)
        )
        func rescan() async throws -> DuplicateReport {
            _ = try await client.startRescan()
            for _ in 0..<1_200 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if try await client.rescanStatus().running { continue }
                let report = try await client.duplicates()
                if report.comparing == nil { return report }
            }
            throw StoreError(message: "The server did not finish.")
        }
        func titles(_ groups: [DuplicateGroup]?) -> Set<String> { Set((groups ?? []).map { $0.copies[0].title }) }

        let first = try await rescan()
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: first.groups.map { ($0.copies[0].title, $0.match) }),
            ["Long Talk": .soundOnly, "City Walk": .pictureAndSound]
        )
        XCTAssertEqual(first.dismissed, [])

        let walk = try XCTUnwrap(first.groups.first { $0.match == .pictureAndSound }).copies.map(\.id)
        _ = try await client.markDuplicates([walk[0]], marked: true)
        let after = try await client.dismissDuplicates(walk, from: walk, dismissed: true)
        XCTAssertEqual(titles(after.groups), ["Long Talk"])
        XCTAssertEqual(titles(after.dismissed), ["City Walk"])
        XCTAssertEqual(after.dismissed?.first?.copies.contains(where: \.isMarked), false, "A hidden mark is cleared.")

        // The one without a YouTube id gets another name, and so another row.
        try FileManager.default.moveItem(atPath: archive.path + "/City Walk.mp4", toPath: archive.path + "/City walk.mkv")
        let renamed = try await rescan()
        XCTAssertEqual(titles(renamed.groups), ["Long Talk"], "The choice holds after a rescan and a rename.")
        let kept = try XCTUnwrap(renamed.dismissed?.first).copies.map(\.id)
        XCTAssertNotEqual(Set(kept), Set(walk))

        let undone = try await client.dismissDuplicates(kept, from: kept, dismissed: false)
        XCTAssertEqual(undone.groups.count, 2)
        XCTAssertEqual(undone.dismissed, [])
    }

    func testOneOfThreeCanBeDismissed() {
        func copy(_ id: Int64) -> DuplicateCopy {
            DuplicateCopy(id: id, path: "/videos/\(id).mkv", title: "After Dark", youtubeID: "id\(id)", duration: 100)
        }
        let copies = [copy(1), copy(2), copy(3)]
        let pairs: Set = [DuplicatePair(copies[2], copies[0]), DuplicatePair(copies[1], copies[2])]
        let groups = DuplicateFinder.groups(copies, evidence: DuplicateEvidence(dismissed: pairs))
        XCTAssertEqual(groups.map { Set($0.copies.map(\.id)) }, [[1, 2]])
        XCTAssertEqual(DuplicateFinder.dismissedGroups(copies, pairs: pairs).map { Set($0.copies.map(\.id)) }, [[1, 2, 3]])
    }
}
