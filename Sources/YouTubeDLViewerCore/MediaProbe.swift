import Foundation

/// What the streams inside one video file are.
struct MediaInfo: Equatable, Sendable {
    var videoCodec: String?
    var audioCodec: String?
    var width: Int?
    var height: Int?

    /// There is nothing to take a thumbnail from. Cover art inside the file does not count as a picture.
    var isSoundOnly: Bool { videoCodec == nil && audioCodec != nil }
}

/// A file whose streams have not been read since it last changed.
struct MediaProbeTarget: Equatable, Sendable {
    var id: Int64
    var path: String
    var fileSize: Int64
    var fileMTime: TimeInterval
}

/// Reads codecs and picture size with ffprobe, which is installed with ffmpeg. Only the file header is examined.
enum MediaProbe {
    enum Outcome: Equatable, Sendable {
        case info(MediaInfo)
        /// The file is there, and ffprobe found nothing it could play.
        case unreadable
        /// The file or the archive was not reachable, or ffprobe did not finish. Nothing is recorded.
        case retry
    }

    /// Streams in `ffprobe -of json` output. Nil when there is no video or audio stream.
    static func parse(_ data: Data) -> MediaInfo? {
        struct Output: Decodable {
            struct Stream: Decodable {
                var codec_type: String?
                var codec_name: String?
                var width: Int?
                var height: Int?
                var disposition: [String: Int]?
            }
            var streams: [Stream]?
        }
        guard let streams = (try? JSONDecoder().decode(Output.self, from: data))?.streams else { return nil }
        // Cover art stored inside the file is also listed as a video stream.
        let video = streams.first { $0.codec_type == "video" && $0.disposition?["attached_pic"] != 1 }
        let audio = streams.first { $0.codec_type == "audio" }
        guard video != nil || audio != nil else { return nil }
        return MediaInfo(
            videoCodec: video.map { $0.codec_name ?? "unknown" },
            audioCodec: audio.map { $0.codec_name ?? "unknown" },
            width: video?.width,
            height: video?.height
        )
    }

    static func videoLabel(_ codec: String?) -> String {
        guard let codec else { return "No video" }
        return switch codec {
        case "h264": "H.264"
        case "hevc": "H.265"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "vp8": "VP8"
        case "mpeg4": "MPEG-4"
        case "mpeg2video": "MPEG-2"
        case "mpeg1video": "MPEG-1"
        case "unknown": "Unknown"
        default: codec.uppercased()
        }
    }

    static func audioLabel(_ codec: String?) -> String {
        guard let codec else { return "No audio" }
        return switch codec {
        case "opus": "Opus"
        case "vorbis": "Vorbis"
        case "eac3": "E-AC-3"
        case "ac3": "AC-3"
        case "unknown": "Unknown"
        default: codec.uppercased()
        }
    }

    /// The name YouTube would give this picture size. A wide film or a vertical video counts by its longer side,
    /// so 3840×1600 is 2160p and 1080×1920 is 1080p.
    static func resolutionLabel(width: Int?, height: Int?) -> String {
        guard let width, let height, width > 0, height > 0 else { return "Unknown" }
        let lines = max(Double(min(width, height)), Double(max(width, height)) * 9 / 16)
        for step in resolutionSteps where lines >= Double(step) * 0.95 {
            return "\(step)p"
        }
        return "Below 144p"
    }

    /// The name and the exact size, such as "1080p (1920×1080)".
    static func pictureLabel(width: Int?, height: Int?) -> String {
        guard let width, let height else { return "Unknown" }
        return "\(resolutionLabel(width: width, height: height)) (\(width)×\(height))"
    }

    static let resolutionSteps = [4320, 2160, 1440, 1080, 720, 480, 360, 240, 144]

    #if os(macOS) || os(Linux)
    static func executable() -> URL? {
        ["/usr/bin/ffprobe", "/usr/local/bin/ffprobe", "/opt/homebrew/bin/ffprobe"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func read(executable: URL, path: String) async -> Outcome {
        await withCheckedContinuation { continuation in
            // waitUntilExit blocks, so it stays off the threads that answer requests.
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: run(executable: executable, path: path))
            }
        }
    }

    private static func run(executable: URL, path: String) -> Outcome {
        guard FileManager.default.fileExists(atPath: path) else { return .retry }
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "-v", "error",
            "-show_entries", "stream=codec_type,codec_name,width,height:stream_disposition=attached_pic",
            "-of", "json",
            "-i", path,
        ]
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.runStoppable()
        } catch {
            return .retry
        }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationReason == .exit else { return .retry }
        if process.terminationStatus == 0, let info = parse(data) { return .info(info) }
        // The volume can go away while ffprobe is reading.
        return FileManager.default.fileExists(atPath: path) ? .unreadable : .retry
    }
    #else
    static func executable() -> URL? { nil }

    static func read(executable _: URL, path _: String) async -> Outcome { .retry }
    #endif
}
