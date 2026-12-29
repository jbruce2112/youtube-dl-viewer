import Foundation

/// A video with no thumbnail to download. The server takes a frame from the file instead.
public struct FrameSnapshotTarget: Equatable, Sendable {
    public var id: Int64
    public var path: String
    public var duration: Double?

    public init(id: Int64, path: String, duration: Double?) {
        self.id = id
        self.path = path
        self.duration = duration
    }
}

/// What the server has done about videos with no thumbnail to download.
public struct FrameSnapshotStatus: Codable, Equatable, Sendable {
    public var running: Bool
    /// Videos handled in this run, including files that could not be read.
    public var completed: Int
    public var total: Int
    /// Videos in the library whose thumbnail is a frame the server took.
    public var made: Int
    /// Files ffmpeg could not read. They are tried again after a rescan.
    public var failed: Int
    public var note: String?
    /// Frames saved after the moment the client asked about, oldest first.
    public var ready: [ThumbnailReady]
    /// When the newest frame was saved. The client sends it back to ask only for later frames.
    public var newest: Double
    /// Files with sound and no picture. Nil from a server that does not report them.
    public var soundOnly: [Int64]?

    public init(
        running: Bool,
        completed: Int,
        total: Int,
        made: Int,
        failed: Int,
        note: String?,
        ready: [ThumbnailReady],
        newest: Double,
        soundOnly: [Int64]? = nil
    ) {
        self.running = running
        self.completed = completed
        self.total = total
        self.made = made
        self.failed = failed
        self.note = note
        self.ready = ready
        self.newest = newest
        self.soundOnly = soundOnly
    }

    /// True when the idle caption reports something that went wrong.
    public var hasProblem: Bool { note != nil || failed > 0 }

    /// One line for the sidebar once the server is idle, or nil when it has made nothing and nothing went wrong.
    public var idleCaption: String? {
        if let note { return note }
        var parts: [String] = []
        if made > 0 {
            parts.append("The server made \(made) \(made == 1 ? "thumbnail" : "thumbnails") from video files.")
        }
        if failed > 0 {
            parts.append("\(failed) \(failed == 1 ? "video" : "videos") could not be read.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

/// Picks one frame of a video for its thumbnail. ffmpeg runs beside the archive, so nothing is copied to a client.
enum FrameSnapshot {
    /// Size of the small gray copy that each frame is judged by.
    static let sampleWidth = 64
    static let sampleHeight = 36

    /// A separate name, so a snapshot never overwrites a thumbnail that is being saved.
    static func fileName(videoID: Int64) -> String {
        "\(videoID)-frame.jpg"
    }

    /// Points spread through the middle of the video. The opening is often black or a title card,
    /// and the end is often an end screen or gives the video away.
    static func sampleTimes(duration: Double?) -> [Double] {
        guard let duration, duration.isFinite, duration > 0 else { return [30, 10, 3, 0] }
        return [0.3, 0.2, 0.4, 0.55, 0.7].map { $0 * duration }
    }

    /// Contrast plus fine detail. A black, white, or blurred frame scores low, and a very dark or washed-out one is halved.
    static func score(gray: Data) -> Double {
        let pixels = [UInt8](gray)
        guard pixels.count == sampleWidth * sampleHeight else { return 0 }
        let count = Double(pixels.count)
        let mean = pixels.reduce(0.0) { $0 + Double($1) } / count
        let variance = pixels.reduce(0.0) { $0 + (Double($1) - mean) * (Double($1) - mean) } / count
        var steps = 0
        for y in 0..<sampleHeight {
            for x in 1..<sampleWidth {
                let index = y * sampleWidth + x
                steps += abs(Int(pixels[index]) - Int(pixels[index - 1]))
            }
        }
        let detail = Double(steps) / Double(sampleHeight * (sampleWidth - 1))
        let score = variance.squareRoot() + 2 * detail
        return mean < 35 || mean > 220 ? score / 2 : score
    }

    #if os(macOS) || os(Linux)
    static func executable() -> URL? {
        ["/usr/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/homebrew/bin/ffmpeg"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// JPEG bytes of the best frame, or nil when ffmpeg cannot read a picture from the file.
    static func image(executable: URL, videoPath: String, duration: Double?) async -> Data? {
        var best: (score: Double, image: Data)?
        for time in sampleTimes(duration: duration) {
            if Task.isCancelled { return nil }
            let frame = await withCheckedContinuation { continuation in
                // waitUntilExit blocks, so it stays off the threads that answer requests.
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: capture(executable: executable, videoPath: videoPath, time: time))
                }
            }
            guard let frame else { continue }
            let value = score(gray: frame.gray)
            if let best, best.score >= value { continue }
            best = (value, frame.image)
        }
        return best?.image
    }

    private static func capture(executable: URL, videoPath: String, time: Double) -> (image: Data, gray: Data)? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yt-frame-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        let imageURL = directory.appendingPathComponent("frame.jpg")
        let grayURL = directory.appendingPathComponent("frame.gray")

        let process = Process()
        process.executableURL = executable
        // `V` leaves out cover art stored inside the file. Two threads keep playback smooth on a small server.
        process.arguments = [
            "-nostdin", "-v", "error",
            "-threads", "2",
            "-ss", String(format: "%.3f", time),
            "-i", videoPath,
            "-map", "0:V:0", "-frames:v", "1",
            "-vf", "scale=w='trunc(min(1280,iw*sar)/2)*2':h='trunc(min(1280,iw*sar)*ih/(iw*sar)/2)*2',setsar=1,format=yuvj420p",
            "-q:v", "3", "-f", "image2", "-update", "1", imageURL.path,
            "-map", "0:V:0", "-frames:v", "1",
            "-vf", "scale=\(sampleWidth):\(sampleHeight),format=gray",
            "-f", "rawvideo", grayURL.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.runStoppable()
        } catch {
            return nil
        }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0,
              let image = try? Data(contentsOf: imageURL), ThumbnailFile.imageExtension(for: image) != nil,
              let gray = try? Data(contentsOf: grayURL) else { return nil }
        return (image, gray)
    }
    #else
    static func executable() -> URL? { nil }

    static func image(executable _: URL, videoPath _: String, duration _: Double?) async -> Data? { nil }
    #endif
}
