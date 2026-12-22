import Foundation
import YouTubeDLViewerCore

enum TagFetchOutcome: Sendable {
    case tags([String])
    case unavailable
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
            "--no-warnings",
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
        if let parsed = stdout.split(whereSeparator: \.isNewline).compactMap({ YouTubeTagLine.parse(String($0)) }).first {
            return .tags(parsed.tags)
        }
        if YouTubeTagLine.isPermanentFailure(stderr) {
            return .unavailable
        }
        if process.terminationStatus == 0 {
            return .tags([])
        }
        return .retry
    }
}
