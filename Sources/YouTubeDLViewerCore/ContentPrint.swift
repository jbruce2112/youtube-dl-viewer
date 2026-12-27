import Foundation

/// A small record of what a video shows and plays at a few points, for telling whether two files hold the same video.
/// It survives another codec, size, brightness, or black bars, and a start that is a few seconds off.
struct ContentPrint: Codable, Equatable, Sendable {
    /// Raise this when the recording changes, so the server records every file again.
    static let version = 1

    struct Window: Codable, Equatable, Sendable {
        /// Seconds into the file.
        var start: Double
        /// Gray frames of `cells` bytes, `framesPerSecond` apart. Empty when the file has no picture.
        var picture: Data
        /// Two bytes for each step of `hop` samples. Empty when the file has no sound.
        var sound: Data
    }

    var windows: [Window]

    enum Agreement: Equatable, Sendable {
        case same
        case different
        /// Too close to call.
        case unclear
        /// One of the files has nothing to compare.
        case unknown
    }

    static let windowLength = 12.0
    /// The starts don't depend on the length, so two copies of a video are read at the same places.
    /// The latest ones are used, because episodes of a show often open alike.
    private static let grid: [Double] = [0, 15, 45, 105, 225, 465, 945, 1905, 3825, 7665]

    static func starts(duration: Double?) -> [Double] {
        let duration = duration ?? 0
        return Array(grid.filter { $0 == 0 || $0 + windowLength <= duration }.suffix(6))
    }

    /// How far one copy may run ahead of the other, in seconds.
    private static let largestShift = 4.0

    // MARK: Picture

    static let sampleWidth = 64
    static let sampleHeight = 36
    static let framesPerSecond = 4
    private static let columns = 16
    private static let rows = 9
    static let cells = columns * rows

    /// Cuts black bars off the raw samples of all windows, then shrinks each frame.
    static func pictures(raw: [Data]) -> [Data] {
        let size = sampleWidth * sampleHeight
        let windows = raw.map { [UInt8]($0.prefix($0.count / size * size)) }
        var rowPeak = [UInt8](repeating: 0, count: sampleHeight)
        var columnPeak = [UInt8](repeating: 0, count: sampleWidth)
        for bytes in windows {
            for index in bytes.indices {
                let place = index % size
                let value = bytes[index]
                if value > rowPeak[place / sampleWidth] { rowPeak[place / sampleWidth] = value }
                if value > columnPeak[place % sampleWidth] { columnPeak[place % sampleWidth] = value }
            }
        }
        let y = lit(rowPeak)
        let x = lit(columnPeak)
        return windows.map { bytes in
            var result = Data()
            result.reserveCapacity(bytes.count / size * cells)
            for frame in 0..<(bytes.count / size) {
                for row in 0..<rows {
                    let top = y.lowerBound + row * y.count / rows
                    let bottom = max(top + 1, y.lowerBound + (row + 1) * y.count / rows)
                    for column in 0..<columns {
                        let left = x.lowerBound + column * x.count / columns
                        let right = max(left + 1, x.lowerBound + (column + 1) * x.count / columns)
                        var sum = 0
                        for line in top..<bottom {
                            for pixel in left..<right { sum += Int(bytes[frame * size + line * sampleWidth + pixel]) }
                        }
                        result.append(UInt8(sum / ((bottom - top) * (right - left))))
                    }
                }
            }
            return result
        }
    }

    /// The part between the bars. A video that is dark nearly everywhere is left whole.
    private static func lit(_ peaks: [UInt8]) -> Range<Int> {
        let bright: UInt8 = 28
        guard let first = peaks.firstIndex(where: { $0 > bright }),
              let last = peaks.lastIndex(where: { $0 > bright }),
              (last - first + 1) * 2 >= peaks.count else { return 0..<peaks.count }
        return first..<(last + 1)
    }

    /// Frames with their brightness and contrast taken out. Nil for a frame of one color.
    private static func normalized(_ picture: Data) -> [[Float]?] {
        let bytes = [UInt8](picture)
        return (0..<(bytes.count / cells)).map { frame in
            let values = bytes[(frame * cells)..<((frame + 1) * cells)].map(Float.init)
            let mean = values.reduce(0, +) / Float(cells)
            let length = values.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) }.squareRoot()
            guard length > 4 * Float(cells).squareRoot() else { return nil }
            return values.map { ($0 - mean) / length }
        }
    }

    private static func likeness(_ lhs: [Float], _ rhs: [Float]) -> Float {
        var sum: Float = 0
        for index in lhs.indices { sum += lhs[index] * rhs[index] }
        return sum
    }

    /// Median likeness of the frames at the best shift, from 0 to 1. Nil with too few frames to judge.
    static func pictureLikeness(_ lhs: ContentPrint, _ rhs: ContentPrint) -> Float? {
        let pairs = lhs.windows.compactMap { window in
            rhs.windows.first { $0.start == window.start }.map {
                (normalized(window.picture), normalized($0.picture))
            }
        }
        var best: Float?
        var most = 0
        let reach = Int(largestShift) * framesPerSecond
        // The smallest shifts come first, and set how many frames a larger one has to cover.
        for shift in (-reach...reach).sorted(by: { abs($0) < abs($1) }) {
            var scores: [Float] = []
            for (left, right) in pairs {
                for index in left.indices where right.indices.contains(index + shift) {
                    switch (left[index], right[index + shift]) {
                    case (nil, nil): continue
                    case (let a?, let b?): scores.append(likeness(a, b))
                    default: scores.append(0)
                    }
                }
            }
            most = max(most, scores.count)
            guard scores.count >= 8, scores.count * 2 >= most else { continue }
            scores.sort()
            best = max(best ?? 0, scores[scores.count / 2])
        }
        return best
    }

    static func picture(_ lhs: ContentPrint, _ rhs: ContentPrint) -> Agreement {
        guard let likeness = pictureLikeness(lhs, rhs) else { return .unknown }
        return likeness >= 0.88 ? .same : likeness < 0.7 ? .different : .unclear
    }

    /// One image for the whole video, such as an album cover.
    var isStill: Bool {
        let frames = windows.flatMap { Self.normalized($0.picture) }.compactMap { $0 }
        guard let first = frames.first else { return true }
        let alike = frames.count { Self.likeness(first, $0) > 0.98 }
        return alike * 10 >= frames.count * 9
    }

    // MARK: Sound

    static let sampleRate = 4_000
    private static let frameLength = 1_024
    private static let hop = 256
    private static let bands = 16

    /// One value for each step. Bit 15 says that there is sound. The others say in which bands the balance
    /// between a pitch and the next one rose since the step before, which hardly depends on volume or codec.
    static func sound(samples: [Int16]) -> Data {
        guard samples.count >= frameLength else { return Data() }
        // Bands are evenly spaced to the ear.
        let edges = (0...bands).map { band in
            Int(300 * pow(1_900.0 / 300, Double(band) / Double(bands)) * Double(frameLength) / Double(sampleRate))
        }
        let window = (0..<frameLength).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(frameLength))) }
        let transform = FourierTransform(size: frameLength)
        var previous: [Float]?
        var result = Data()
        for start in stride(from: 0, through: samples.count - frameLength, by: hop) {
            var real = [Float](repeating: 0, count: frameLength)
            var loudness: Float = 0
            for index in 0..<frameLength {
                let value = Float(samples[start + index])
                loudness += value * value
                real[index] = value * window[index]
            }
            let power = transform.power(real)
            let energy = (0..<bands).map { band in
                log(power[edges[band]..<max(edges[band] + 1, edges[band + 1])].reduce(1, +))
            }
            let steps = (0..<(bands - 1)).map { energy[$0] - energy[$0 + 1] }
            var bits: UInt16 = 0
            if let previous, (loudness / Float(frameLength)).squareRoot() > 40 {
                bits = 1 << 15
                for band in steps.indices where steps[band] > previous[band] { bits |= 1 << UInt16(band) }
            }
            previous = steps
            result.append(UInt8(bits & 0xFF))
            result.append(UInt8(bits >> 8))
        }
        return result
    }

    private static func values(_ sound: Data) -> [UInt16] {
        let bytes = [UInt8](sound)
        return stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
    }

    /// Share of bits that differ at the best shift. Unrelated sound is near 0.5. Nil with too little sound to judge.
    static func soundDifference(_ lhs: ContentPrint, _ rhs: ContentPrint) -> Double? {
        let pairs = lhs.windows.compactMap { window in
            rhs.windows.first { $0.start == window.start }.map { (values(window.sound), values($0.sound)) }
        }
        var best: Double?
        var most = 0
        let reach = Int(largestShift) * sampleRate / hop
        for shift in (-reach...reach).sorted(by: { abs($0) < abs($1) }) {
            var steps = 0
            var wrong = 0
            for (left, right) in pairs {
                for index in left.indices where right.indices.contains(index + shift) {
                    let a = left[index]
                    let b = right[index + shift]
                    guard a & b & (1 << 15) != 0 else { continue }
                    steps += 1
                    wrong += (a ^ b).nonzeroBitCount
                }
            }
            most = max(most, steps)
            guard steps >= 40, steps * 2 >= most else { continue }
            best = min(best ?? 1, Double(wrong) / Double(steps * (bands - 1)))
        }
        return best
    }

    static func sound(_ lhs: ContentPrint, _ rhs: ContentPrint) -> Agreement {
        guard let difference = soundDifference(lhs, rhs) else { return .unknown }
        return difference <= 0.33 ? .same : difference >= 0.41 ? .different : .unclear
    }

    // MARK: Reading a file

    #if os(macOS) || os(Linux)
    /// Nil when the file was out of reach or ffmpeg did not finish. A file ffmpeg can't decode gives an empty record.
    static func read(ffmpeg: URL, path: String, duration: Double?) async -> ContentPrint? {
        var raw: [Data] = []
        var sounds: [Data] = []
        let starts = starts(duration: duration)
        for start in starts {
            if Task.isCancelled { return nil }
            let gray = await run(ffmpeg, path, start, [
                "-map", "0:V:0", "-an",
                "-vf", "fps=\(framesPerSecond):start_time=0,scale=\(sampleWidth):\(sampleHeight):flags=area,format=gray",
                "-f", "rawvideo",
            ])
            if Task.isCancelled { return nil }
            let audio = await run(ffmpeg, path, start, [
                "-map", "0:a:0", "-vn",
                "-af", "aresample=async=1:first_pts=0", "-ac", "1", "-ar", "\(sampleRate)",
                "-f", "s16le",
            ])
            guard let gray, let audio else { return nil }
            raw.append(gray)
            let bytes = [UInt8](audio)
            sounds.append(sound(samples: stride(from: 0, to: bytes.count - 1, by: 2).map {
                Int16(bitPattern: UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8)
            }))
        }
        let shown = pictures(raw: raw)
        return ContentPrint(windows: starts.indices.map {
            Window(start: starts[$0], picture: shown[$0], sound: sounds[$0])
        })
    }

    /// What ffmpeg wrote, which is nothing for a missing stream. Nil when it was stopped or the file is out of reach.
    private static func run(_ ffmpeg: URL, _ path: String, _ start: Double, _ output: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            // Reading blocks, so it stays off the threads that answer requests.
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runNow(ffmpeg, path, start, output))
            }
        }
    }

    private static func runNow(_ ffmpeg: URL, _ path: String, _ start: Double, _ output: [String]) -> Data? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let process = Process()
        process.executableURL = ffmpeg
        // Two threads keep playback smooth on a small server.
        process.arguments = [
            "-nostdin", "-v", "error", "-threads", "2",
            "-ss", "\(start)", "-t", "\(windowLength)", "-i", path,
        ] + output + ["pipe:1"]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.runStoppable()
        } catch {
            return nil
        }
        let killer = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        // A 4K video can decode slower than it plays.
        DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationReason == .exit, FileManager.default.fileExists(atPath: path) else { return nil }
        return data
    }
    #else
    static func read(ffmpeg _: URL, path _: String, duration _: Double?) async -> ContentPrint? { nil }
    #endif
}

/// Written here because the server runs on Linux, where Accelerate is not available.
private struct FourierTransform {
    private let size: Int
    private let order: [Int]
    private let cosines: [Float]
    private let sines: [Float]

    /// `size` is a power of two.
    init(size: Int) {
        self.size = size
        let bits = size.trailingZeroBitCount
        order = (0..<size).map { index in
            (0..<bits).reduce(0) { $0 | ((index >> $1) & 1) << (bits - 1 - $1) }
        }
        cosines = (0..<(size / 2)).map { Float(cos(2 * Double.pi * Double($0) / Double(size))) }
        sines = (0..<(size / 2)).map { Float(-sin(2 * Double.pi * Double($0) / Double(size))) }
    }

    /// Power of each frequency up to half the sample rate.
    func power(_ samples: [Float]) -> [Float] {
        var real = order.map { samples[$0] }
        var imaginary = [Float](repeating: 0, count: size)
        var length = 2
        while length <= size {
            let half = length / 2
            let step = size / length
            for block in stride(from: 0, to: size, by: length) {
                for index in 0..<half {
                    let low = block + index
                    let high = low + half
                    let c = cosines[index * step]
                    let s = sines[index * step]
                    let r = real[high] * c - imaginary[high] * s
                    let i = real[high] * s + imaginary[high] * c
                    real[high] = real[low] - r
                    imaginary[high] = imaginary[low] - i
                    real[low] += r
                    imaginary[low] += i
                }
            }
            length *= 2
        }
        return (0..<(size / 2)).map { real[$0] * real[$0] + imaginary[$0] * imaginary[$0] }
    }
}
