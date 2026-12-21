import AppKit
import Foundation
import YouTubeDLViewerCore

struct VLCSample: Sendable {
    var path: String
    var position: TimeInterval
    var duration: TimeInterval?
}

enum VLCScript {
    static let bundleID = "org.videolan.vlc"

    static func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static func sample() -> VLCSample? {
        guard isRunning() else { return nil }
        let source = """
        tell application "VLC"
            set p to path of current item
            set t to current time
            set d to duration of current item
            return (p as text) & linefeed & t & linefeed & d
        end tell
        """
        guard let output = run(source) else { return nil }
        let lines = output.components(separatedBy: "\n")
        guard lines.count >= 3 else { return nil }
        let path = posixPath(lines[0])
        guard !path.isEmpty, let position = Double(lines[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        let duration = Double(lines[2].trimmingCharacters(in: .whitespaces))
        return VLCSample(path: path, position: position, duration: (duration ?? 0) > 0 ? duration : nil)
    }

    static func seek(to seconds: Int) -> Bool {
        guard isRunning(), seconds >= 0 else { return false }
        return run("tell application \"VLC\" to set current time to \(seconds)") != nil
    }

    static func posixPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("file:") else { return trimmed }
        if let url = URL(string: trimmed), url.isFileURL { return url.path }
        return trimmed
    }

    private static func run(_ source: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            return nil
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines)
    }
}

/// Polls VLC after this app opens a file, and seeks once when there is a saved position.
@MainActor
final class PlaybackMonitor {
    private var loop: Task<Void, Never>?
    private var seek: Task<Void, Never>?
    private let onSample: (String, WatchProgress) async -> Bool
    private let onControlDenied: () -> Void

    init(
        onSample: @escaping (String, WatchProgress) async -> Bool,
        onControlDenied: @escaping () -> Void
    ) {
        self.onSample = onSample
        self.onControlDenied = onControlDenied
    }

    func stop() {
        loop?.cancel()
        loop = nil
        seek?.cancel()
        seek = nil
    }

    func track(resumePath: String?, resumeSeconds: TimeInterval?) {
        if let resumePath, let resumeSeconds, resumeSeconds >= WatchRules.minimumProgress {
            seekWhenReady(path: resumePath, seconds: resumeSeconds)
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// One reading when the app comes forward. Starts polling again if the file is in the library.
    func sampleOnce() {
        Task { [weak self] in
            guard let self else { return }
            guard let sample = await Task.detached(priority: .utility, operation: { VLCScript.sample() }).value else { return }
            guard let progress = WatchRules.record(position: sample.position, duration: sample.duration) else { return }
            let known = await self.onSample(sample.path, progress)
            if known {
                self.track(resumePath: nil, resumeSeconds: nil)
            }
        }
    }

    private func runLoop() async {
        let task = loop
        var absent = 0
        var unrelated = 0
        var denied = 0
        var everSampled = false
        let started = Date()
        while !Task.isCancelled {
            let running = await Task.detached(operation: { VLCScript.isRunning() }).value
            if !running {
                absent += 1
                if absent >= 3 { break }
            } else {
                absent = 0
                let sample = await Task.detached(priority: .utility, operation: { VLCScript.sample() }).value
                if let sample {
                    everSampled = true
                    denied = 0
                    if let progress = WatchRules.record(position: sample.position, duration: sample.duration) {
                        let known = await onSample(sample.path, progress)
                        unrelated = known ? 0 : unrelated + 1
                    }
                } else if Date().timeIntervalSince(started) > 8 {
                    denied += 1
                    if denied >= 4, !everSampled {
                        onControlDenied()
                        break
                    }
                    if denied >= 4 { break }
                }
            }
            if unrelated >= 8 { break }
            try? await Task.sleep(for: .seconds(2))
        }
        if loop == task {
            loop = nil
        }
    }

    private func seekWhenReady(path: String, seconds: TimeInterval) {
        seek?.cancel()
        let target = LibraryPath.normalize(path)
        let whole = Int(seconds.rounded())
        seek = Task {
            for _ in 0..<16 {
                if Task.isCancelled { return }
                let sample = await Task.detached(operation: { VLCScript.sample() }).value
                if let sample, LibraryPath.normalize(sample.path) == target {
                    if sample.position < 3 {
                        _ = await Task.detached(operation: { VLCScript.seek(to: whole) }).value
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }
}
