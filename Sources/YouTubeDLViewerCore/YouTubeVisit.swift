import Foundation

/// Everything the server still wants from YouTube about one video. Copies of a video share one visit.
struct YouTubeJob: Equatable, Sendable {
    /// From `YouTubeTagLine.retryKey`.
    var key: String
    var url: String
    var youtubeID: String
    /// Library rows that need the tags.
    var tagRows: [Int64] = []
    /// Nil when the comments are already stored.
    var comments: CommentFetchTarget?
    /// Library rows that need a thumbnail.
    var thumbnailRows: [Int64] = []

    /// Nil when there is no page to ask about.
    init?(videoID: String, webpageURL: String) {
        youtubeID = videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = webpageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if page.hasPrefix("http://") || page.hasPrefix("https://") {
            url = page
        } else if !youtubeID.isEmpty {
            url = "https://www.youtube.com/watch?v=\(youtubeID)"
        } else {
            return nil
        }
        key = YouTubeTagLine.retryKey(videoID: videoID, webpageURL: webpageURL)
    }

    /// Nothing is missing, so the visit only shows whether YouTube still has the video.
    var isCheck: Bool { tagRows.isEmpty && comments == nil && thumbnailRows.isEmpty }

    var newestRow: Int64 { max(tagRows.max() ?? 0, thumbnailRows.max() ?? 0) }
}

/// What one visit brought back.
struct YouTubeAnswer: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        /// yt-dlp described the video. `image` is nil when it found no thumbnail, or none was asked for.
        case video(tags: [String], comments: [SavedComment], image: Data?)
        /// YouTube refused this video for a reason that will not change soon.
        case unavailable
        /// No answer. It says nothing about the video.
        case none
    }

    var result: Result
    /// Nil when yt-dlp did not say whether YouTube still has the video.
    var gone: Bool?
    /// YouTube is refusing this address, so anything missing from the result may still exist.
    var blocked = false

    /// Reads what one run of yt-dlp wrote.
    init(output: Data, stderr: String, finished: Bool, image: Data?) {
        blocked = YouTubeTagLine.isBlocked(stderr)
        // Warnings count here, because that is where yt-dlp says a video was removed.
        gone = YouTubeTagLine.isGone(stderr: stderr, finished: finished)
        if let comments = YouTubeComments.parse(data: output) {
            let json = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any]
            let tags = (json?["tags"] as? [Any])?.compactMap { $0 as? String } ?? []
            result = .video(tags: tags, comments: comments, image: image)
        } else if YouTubeTagLine.isPermanentFailure(YouTubeTagLine.errors(in: stderr)) {
            result = .unavailable
        } else {
            result = .none
        }
    }

    static let noAnswer = YouTubeAnswer(output: Data(), stderr: "", finished: false, image: nil)
}

/// The yt-dlp program the server runs.
public struct YouTubeTool: Sendable {
    public var executable: URL
    /// The copy that came with the server. Set when `executable` is the server's own copy, which it keeps up to date.
    public var bundled: URL?
    /// Seconds between two videos. yt-dlp recommends 5 to 10, and the same address may be downloading videos too.
    public var spacing: TimeInterval

    public init(executable: URL, bundled: URL? = nil, spacing: TimeInterval = 10) {
        self.executable = executable
        self.bundled = bundled
        self.spacing = spacing
    }

    #if os(macOS) || os(Linux)
    /// A copy of `bundled` in the data folder. It can update itself there, and the update outlives the container.
    public static func managed(bundled: URL, dataRoot: URL) throws -> YouTubeTool {
        let directory = dataRoot.appendingPathComponent("tools", isDirectory: true)
        let tool = YouTubeTool(executable: directory.appendingPathComponent("yt-dlp"), bundled: bundled)
        if !FileManager.default.isExecutableFile(atPath: tool.executable.path) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try tool.restoreBundledCopy()
        }
        return tool
    }

    /// yt-dlp as Homebrew or a package manager installed it. Whoever installed it keeps it up to date.
    public static func installed() -> YouTubeTool? {
        ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "/usr/bin/yt-dlp"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { YouTubeTool(executable: URL(fileURLWithPath: $0)) }
    }

    private func restoreBundledCopy() throws {
        guard let bundled else { return }
        let temporary = executable.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: temporary)
        try FileManager.default.copyItem(at: bundled, to: temporary)
        try? FileManager.default.removeItem(at: executable)
        try FileManager.default.moveItem(at: temporary, to: executable)
    }

    /// YouTube changes often, and an old yt-dlp stops working. yt-dlp checks the download before it replaces itself.
    func update() async {
        guard bundled != nil else { return }
        let updated = await run(["--ignore-config", "-U"], timeout: 300, visit: YouTubeVisit())
        if !updated.finished {
            IndexLog.error(category: "youtube", "yt-dlp was not updated. \(updated.stderr.suffix(300))")
        }
        guard await !run(["--ignore-config", "--version"], timeout: 60, visit: YouTubeVisit()).finished else { return }
        IndexLog.error(category: "youtube", "yt-dlp doesn't start, so the copy that came with the server is back.")
        try? restoreBundledCopy()
    }

    /// Asks for everything in `job` at once.
    func ask(_ job: YouTubeJob, visit: YouTubeVisit) async -> YouTubeAnswer {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-visit-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .noAnswer
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        let ran = await run(Self.arguments(for: job, directory: directory), timeout: 120, visit: visit)
        return YouTubeAnswer(
            output: ran.output,
            stderr: ran.stderr,
            finished: ran.finished,
            image: ThumbnailFile.preferredImageData(in: directory)
        )
    }

    static func arguments(for job: YouTubeJob, directory: URL) -> [String] {
        // The page is enough for all of this. YouTube's player code, which needs a JavaScript
        // engine, is only for downloading the video itself.
        var extractor = "youtube:player_skip=js"
        var arguments = [
            "--ignore-config",
            "--skip-download",
            "--ignore-no-formats-error",
            "--no-playlist",
            "--no-progress",
            "--socket-timeout", "20",
            "--dump-single-json",
            "--output", directory.appendingPathComponent("video.%(ext)s").path,
        ]
        if job.comments != nil {
            // 30 comments, 30 parent threads, 0 replies. A parent limit of 0 saves an empty list.
            extractor += ";max_comments=\(YouTubeComments.maximumCount),\(YouTubeComments.maximumCount),0,0"
            arguments.append("--write-comments")
        }
        if !job.thumbnailRows.isEmpty {
            // Printing the JSON turns every file off unless the run is said to be real.
            arguments += [
                "--no-simulate", "--write-thumbnail",
                "--output", "thumbnail:" + directory.appendingPathComponent("thumb.%(ext)s").path,
            ]
        }
        return arguments + ["--extractor-args", extractor, "--", job.url]
    }

    private struct Run: Sendable {
        var output = Data()
        var stderr = ""
        var finished = false
    }

    private func run(_ arguments: [String], timeout: TimeInterval, visit: YouTubeVisit) async -> Run {
        await withCheckedContinuation { continuation in
            // waitUntilExit blocks, so it stays off the threads that answer requests.
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runNow(arguments, timeout: timeout, visit: visit))
            }
        }
    }

    /// Output goes to files. A pipe would fill and stall on a full video JSON.
    private func runNow(_ arguments: [String], timeout: TimeInterval, visit: YouTubeVisit) -> Run {
        let name = "yt-run-\(UUID().uuidString)"
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".out")
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".err")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        guard let output = try? FileHandle(forWritingTo: outputURL),
              let errors = try? FileHandle(forWritingTo: errorURL) else { return Run() }
        defer {
            try? output.close()
            try? errors.close()
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        guard visit.start(process) else { return Run() }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        return Run(
            output: (try? Data(contentsOf: outputURL)) ?? Data(),
            stderr: (try? Data(contentsOf: errorURL)).map { String(decoding: $0, as: UTF8.self) } ?? "",
            finished: process.terminationReason == .exit && process.terminationStatus == 0
        )
    }
    #else
    func update() async {}
    func ask(_: YouTubeJob, visit _: YouTubeVisit) async -> YouTubeAnswer { .noAnswer }
    #endif
}

/// One run of yt-dlp that can be stopped, also before it has started.
final class YouTubeVisit: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var wasStopped: Bool { lock.withLock { stopped } }

    #if os(macOS) || os(Linux)
    private var process: Process?

    func start(_ process: Process) -> Bool {
        lock.withLock {
            guard !stopped, (try? process.runStoppable()) != nil else { return false }
            self.process = process
            return true
        }
    }

    func stop() {
        lock.withLock {
            stopped = true
            if process?.isRunning == true { process?.terminate() }
        }
    }
    #else
    func stop() { lock.withLock { stopped = true } }
    #endif
}
