import Foundation
import YouTubeDLViewerCore

enum TagFetchOutcome: Sendable {
    /// `gone` is nil when yt-dlp did not say whether YouTube still has the video.
    case tags([String], gone: Bool?)
    case unavailable(gone: Bool?)
    case retry
}

/// Reads YouTube tags with yt-dlp. The index stores the result, so a video is only asked once.
enum TagFetcher {
    static func executable() -> URL? {
        let candidates = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["yt-dlp"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !output.isEmpty, FileManager.default.isExecutableFile(atPath: output) else { return nil }
        return URL(fileURLWithPath: output)
    }

    static func watchURL(videoID: String, webpageURL: String) -> String? {
        let page = webpageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if page.hasPrefix("http://") || page.hasPrefix("https://") { return page }
        let id = videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        return "https://www.youtube.com/watch?v=\(id)"
    }

    static func fetch(executable: URL, url: String, processBox: TagFetchBox) async -> TagFetchOutcome {
        await Task.detached {
            processBox.run(executable: executable, url: url)
        }.value
    }
}

/// Holds the running yt-dlp process so a stop can terminate it.
final class TagFetchBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    func cancel() {
        lock.lock()
        process?.terminate()
        lock.unlock()
    }

    func run(executable: URL, url: String) -> TagFetchOutcome {
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "--skip-download",
            "--ignore-no-formats-error",
            "--no-playlist",
            "--ignore-errors",
            "--socket-timeout", "20",
            "--print", "%(id)s\t%(tags)j",
            url,
        ]
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        lock.lock()
        self.process = process
        lock.unlock()
        defer {
            lock.lock()
            self.process = nil
            lock.unlock()
        }
        do {
            try process.run()
        } catch {
            return .retry
        }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        let stdout = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        // Warnings stay on because that is where yt-dlp says a video was removed.
        let gone = YouTubeTagLine.isGone(stderr: stderr, finished: process.terminationStatus == 0)
        if let parsed = stdout.split(whereSeparator: \.isNewline).compactMap({ YouTubeTagLine.parse(String($0)) }).first {
            // During a block yt-dlp still finishes, with nothing in the line. Saving that would lose the tags.
            if parsed.tags.isEmpty, YouTubeTagLine.isBlocked(stderr) { return .retry }
            return .tags(parsed.tags, gone: gone)
        }
        if YouTubeTagLine.isPermanentFailure(YouTubeTagLine.errors(in: stderr)) {
            return .unavailable(gone: gone)
        }
        if process.terminationStatus == 0, !YouTubeTagLine.isBlocked(stderr) {
            return .tags([], gone: gone)
        }
        return .retry
    }

    /// Top-level comments for one video. A stop terminates this process the same way as a tag fetch.
    /// Output goes to temp files. A pipe would fill and stall on a full video JSON.
    func runComments(executable: URL, url: String) -> CommentFetchOutcome {
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.arguments = [
            "--skip-download",
            "--ignore-no-formats-error",
            "--no-playlist",
            "--write-comments",
            // 30 comments, 30 parent threads, 0 replies. A parent limit of 0 saves an empty list.
            "--extractor-args", "youtube:max_comments=\(YouTubeComments.maximumCount),\(YouTubeComments.maximumCount),0,0",
            "--dump-single-json",
            url,
        ]
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-comments-\(UUID().uuidString).json")
        let errorURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-comments-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            try? FileManager.default.removeItem(at: errorURL)
        }
        guard let output = try? FileHandle(forWritingTo: outputURL),
              let errors = try? FileHandle(forWritingTo: errorURL) else {
            return .retry
        }
        process.standardOutput = output
        process.standardError = errors
        lock.lock()
        self.process = process
        lock.unlock()
        defer {
            lock.lock()
            self.process = nil
            lock.unlock()
            try? output.close()
            try? errors.close()
        }
        do {
            try process.run()
        } catch {
            return .retry
        }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        let stdout = (try? Data(contentsOf: outputURL)) ?? Data()
        let stderr = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
        let gone = YouTubeTagLine.isGone(stderr: stderr, finished: process.terminationStatus == 0)
        if let comments = YouTubeComments.parse(data: stdout) {
            if comments.isEmpty, YouTubeTagLine.isBlocked(stderr) { return .retry }
            return .comments(comments, gone: gone)
        }
        if YouTubeTagLine.isPermanentFailure(YouTubeTagLine.errors(in: stderr)) {
            return .unavailable(gone: gone)
        }
        return .retry
    }

    /// One thumbnail, written into a temp folder. A stop terminates this process the same way as a tag fetch.
    func runThumbnail(executable: URL, url: String) -> ThumbnailFetchOutcome {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-thumb-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .retry
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = directory
        let thumbnail = directory.appendingPathComponent("thumb.%(ext)s").path
        process.arguments = [
            "--skip-download",
            "--write-thumbnail",
            "--ignore-no-formats-error",
            "--no-playlist",
            "--ignore-errors",
            "--no-progress",
            "--socket-timeout", "20",
            "--output", "thumbnail:\(thumbnail)",
            "--output", directory.appendingPathComponent("video.%(ext)s").path,
            url,
        ]
        let errorURL = directory.appendingPathComponent("yt-dlp.err")
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        guard let errors = try? FileHandle(forWritingTo: errorURL) else { return .retry }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        lock.lock()
        self.process = process
        lock.unlock()
        defer {
            lock.lock()
            self.process = nil
            lock.unlock()
            try? errors.close()
        }
        do {
            try process.run()
        } catch {
            return .retry
        }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        if let data = ThumbnailFile.preferredImageData(in: directory) {
            return .image(data)
        }
        let stderr = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
        // Warnings stay on because that is where yt-dlp says that YouTube is blocking this Mac.
        if YouTubeTagLine.isBlocked(stderr) { return .retry }
        if YouTubeTagLine.isPermanentFailure(YouTubeTagLine.errors(in: stderr)) {
            return .unavailable
        }
        if process.terminationStatus == 0 {
            return .missing
        }
        return .retry
    }
}
