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

/// Picks one frame of a video for its thumbnail. ffmpeg runs beside the archive, so nothing is copied to a client.
enum FrameSnapshot {
    /// Size of the small gray copy that each frame is judged by.
    static let sampleWidth = 64
    static let sampleHeight = 36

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
            try process.run()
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
