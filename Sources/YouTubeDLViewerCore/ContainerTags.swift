import Foundation

/// Channel, date, description, source URL, and duration stored in the media container.
/// youtube-dl and yt-dlp write the text tags when embedding metadata. Duration is the
/// container's own length (Matroska Info or MP4 movie header). Only the file header is
/// examined. Cluster and mdat payloads are skipped, not read.
enum ContainerTags {
    /// Bump this when header or .info.json parsing changes so the next rescan rereads files already indexed.
    static let metadataVersion = 3

    struct Value: Equatable, Sendable {
        var title: String?
        var artist: String?
        var channel: String?
        var uploadDate: String?
        var videoDescription: String?
        var webpageURL: String?
        var duration: Double?
    }

    static func read(url: URL) -> Value {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Value() }
        defer { try? handle.close() }
        let fileSize = handle.seekToEndOfFile()
        handle.seek(toFileOffset: 0)
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else { return Value() }
        handle.seek(toFileOffset: 0)
        var cursor = Cursor(handle: handle, fileSize: fileSize)
        if magic == Data([0x1A, 0x45, 0xDF, 0xA3]) {
            return map(readMatroska(&cursor))
        }
        return map(readMP4(&cursor))
    }

    private static let maxOffset: UInt64 = 8 * 1024 * 1024
    private static let maxStringBytes = 256 * 1024

    private static func map(_ collected: Collected) -> Value {
        let fields = collected.fields
        let artist = first(fields, ["ARTIST", "AUTHOR", "PERFORMER"])
        let channel = first(fields, ["CHANNEL", "PUBLISHER"]) ?? artist
        let description = first(fields, ["DESCRIPTION", "SYNOPSIS"])
        let comment = fields["COMMENT"]
        let url = [fields["PURL"], comment].compactMap { $0 }.first { $0.contains("://") }
        let about = description ?? (comment?.contains("://") == true ? nil : comment)
        let duration = collected.durationSeconds ?? collected.durationTicks.map { ticks in
            ticks * collected.timecodeScale / 1_000_000_000
        }
        return Value(
            title: fields["TITLE"],
            artist: artist,
            channel: channel,
            uploadDate: normalizeDate(fields["DATE"]),
            videoDescription: about,
            webpageURL: url,
            duration: usableDuration(duration)
        )
    }

    /// Reject empty, corrupt, or absurd lengths. A week covers any archive video here.
    private static func usableDuration(_ seconds: Double?) -> Double? {
        guard let seconds, seconds.isFinite, seconds > 0, seconds < 7 * 24 * 60 * 60 else { return nil }
        return seconds
    }

    private static func first(_ fields: [String: String], _ keys: [String]) -> String? {
        for key in keys {
            if let value = fields[key], !value.isEmpty { return value }
        }
        return nil
    }

    private static func normalizeDate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let digits = raw.filter(\.isNumber)
        guard digits.count >= 8 else { return nil }
        return String(digits.prefix(8))
    }

    // MARK: Matroska / WebM

    private static let clusterID: UInt64 = 0x1F43B675
    private static let segmentID: UInt64 = 0x18538067
    private static let tagsID: UInt64 = 0x1254C367
    private static let tagID: UInt64 = 0x7373
    private static let simpleTagID: UInt64 = 0x67C8
    private static let tagNameID: UInt64 = 0x45A3
    private static let tagStringID: UInt64 = 0x4487
    private static let infoID: UInt64 = 0x1549A966
    private static let titleID: UInt64 = 0x7BA9
    private static let timecodeScaleID: UInt64 = 0x2AD7B1
    private static let durationID: UInt64 = 0x4489
    private static let ebmlID: UInt64 = 0x1A45DFA3

    private struct Collected {
        var fields: [String: String] = [:]
        /// Nanoseconds per Matroska timecode. The spec default is 1_000_000.
        var timecodeScale: Double = 1_000_000
        /// Matroska Duration element, in TimecodeScale units. Not yet converted to seconds.
        var durationTicks: Double?
        /// MP4 movie-header duration, already in seconds.
        var durationSeconds: Double?
    }

    private static func readMatroska(_ cursor: inout Cursor) -> Collected {
        var collected = Collected()
        var stopped = false
        parseMatroska(&cursor, end: cursor.fileSize, collected: &collected, stopped: &stopped, depth: 0)
        return collected
    }

    private static func parseMatroska(
        _ cursor: inout Cursor,
        end: UInt64,
        collected: inout Collected,
        stopped: inout Bool,
        depth: Int
    ) {
        guard depth < 12 else { return }
        while !stopped, cursor.offset < end, cursor.offset < maxOffset {
            let start = cursor.offset
            guard let id = cursor.readID(), let size = cursor.readSize() else { return }
            if id == clusterID {
                stopped = true
                return
            }
            let contentEnd: UInt64
            if size.unknown {
                contentEnd = min(end, maxOffset)
            } else if cursor.offset > cursor.fileSize || size.value > cursor.fileSize - cursor.offset {
                return
            } else {
                contentEnd = cursor.offset + size.value
            }
            let container = id == ebmlID || id == segmentID || id == tagsID || id == tagID || id == infoID
            if id == simpleTagID {
                readSimpleTag(&cursor, end: contentEnd, fields: &collected.fields)
                cursor.offset = contentEnd
            } else if container {
                parseMatroska(&cursor, end: contentEnd, collected: &collected, stopped: &stopped, depth: depth + 1)
                if !stopped {
                    cursor.offset = contentEnd
                }
            } else if id == titleID, collected.fields["TITLE"] == nil {
                if let text = cursor.readString(byteCount: size.unknown ? 0 : size.value) {
                    collected.fields["TITLE"] = text
                }
                cursor.offset = contentEnd
            } else if id == timecodeScaleID, !size.unknown, size.value >= 1, size.value <= 8 {
                if let scale = cursor.readUInt(byteCount: size.value), scale > 0 {
                    collected.timecodeScale = Double(scale)
                }
                cursor.offset = contentEnd
            } else if id == durationID, !size.unknown, size.value == 4 || size.value == 8 {
                if collected.durationTicks == nil, let ticks = cursor.readFloat(byteCount: size.value) {
                    collected.durationTicks = ticks
                }
                cursor.offset = contentEnd
            } else if size.unknown {
                return
            } else {
                cursor.offset = contentEnd
            }
            if cursor.offset <= start { return }
        }
    }

    private static func readSimpleTag(_ cursor: inout Cursor, end: UInt64, fields: inout [String: String]) {
        var name: String?
        while cursor.offset < end, cursor.offset < maxOffset {
            let start = cursor.offset
            guard let id = cursor.readID(), let size = cursor.readSize() else { return }
            let contentEnd: UInt64
            if size.unknown {
                contentEnd = end
            } else if cursor.offset > cursor.fileSize || size.value > cursor.fileSize - cursor.offset {
                return
            } else {
                contentEnd = cursor.offset + size.value
            }
            if id == tagNameID {
                name = cursor.readString(byteCount: size.unknown ? 0 : size.value)?
                    .uppercased()
                    .replacingOccurrences(of: "\u{0}", with: "")
                cursor.offset = contentEnd
            } else if id == tagStringID {
                if let name, fields[name] == nil, let text = cursor.readString(byteCount: size.unknown ? 0 : size.value) {
                    fields[name] = text
                }
                cursor.offset = contentEnd
            } else if id == simpleTagID {
                readSimpleTag(&cursor, end: contentEnd, fields: &fields)
                cursor.offset = contentEnd
            } else if size.unknown {
                return
            } else {
                cursor.offset = contentEnd
            }
            if cursor.offset <= start { return }
        }
    }

    // MARK: MP4

    private static func readMP4(_ cursor: inout Cursor) -> Collected {
        var collected = Collected()
        walkAtoms(&cursor, end: cursor.fileSize, collected: &collected, insideList: false, depth: 0)
        return collected
    }

    private static func walkAtoms(
        _ cursor: inout Cursor,
        end: UInt64,
        collected: inout Collected,
        insideList: Bool,
        depth: Int
    ) {
        guard depth < 8 else { return }
        while cursor.offset + 8 <= end {
            let start = cursor.offset
            guard let header = cursor.readBytes(8) else { return }
            let rawSize = UInt64(header[0]) << 24 | UInt64(header[1]) << 16 | UInt64(header[2]) << 8 | UInt64(header[3])
            let type = header.subdata(in: 4..<8)
            var headerLength: UInt64 = 8
            let total: UInt64
            if rawSize == 1 {
                guard let extended = cursor.readBytes(8), extended.count == 8 else { return }
                headerLength = 16
                total = extended.reduce(0) { ($0 << 8) | UInt64($1) }
            } else if rawSize == 0 {
                total = cursor.fileSize - start
            } else {
                total = rawSize
            }
            guard total >= headerLength, start <= cursor.fileSize, total <= cursor.fileSize - start else { return }
            let atomEnd = start + total
            let kind = String(data: type, encoding: .isoLatin1) ?? ""
            if kind == "mdat" || kind == "free" || kind == "wide" || kind == "skip" || kind == "trak" || kind == "mdia" {
                cursor.offset = atomEnd
            } else if kind == "mvhd" {
                if collected.durationSeconds == nil {
                    collected.durationSeconds = readMovieHeader(&cursor, end: atomEnd)
                }
                cursor.offset = atomEnd
            } else if kind == "moov" || kind == "udta" || kind == "ilst" {
                walkAtoms(&cursor, end: atomEnd, collected: &collected, insideList: kind == "ilst" || insideList, depth: depth + 1)
                cursor.offset = atomEnd
            } else if kind == "meta" {
                cursor.offset = min(atomEnd, cursor.offset + 4)
                walkAtoms(&cursor, end: atomEnd, collected: &collected, insideList: insideList, depth: depth + 1)
                cursor.offset = atomEnd
            } else if insideList {
                if let text = readDataAtom(&cursor, end: atomEnd), collected.fields[fieldName(for: type)] == nil {
                    collected.fields[fieldName(for: type)] = text
                }
                cursor.offset = atomEnd
            } else {
                cursor.offset = atomEnd
            }
            if cursor.offset <= start { return }
        }
    }

    private static func fieldName(for type: Data) -> String {
        if type == Data([0xA9, 0x41, 0x52, 0x54]) || type == Data("aART".utf8) { return "ARTIST" }
        if type == Data([0xA9, 0x6E, 0x61, 0x6D]) { return "TITLE" }
        if type == Data([0xA9, 0x64, 0x65, 0x73]) || type == Data("desc".utf8) || type == Data("ldes".utf8) {
            return "DESCRIPTION"
        }
        if type == Data([0xA9, 0x63, 0x6D, 0x74]) { return "COMMENT" }
        if type == Data([0xA9, 0x64, 0x61, 0x79]) { return "DATE" }
        if type == Data("purl".utf8) { return "PURL" }
        return "OTHER"
    }

    /// An iTunes `data` child: 8 byte header, 4 byte type, 4 byte locale, then the text.
    private static func readDataAtom(_ cursor: inout Cursor, end: UInt64) -> String? {
        while cursor.offset + 8 <= end {
            guard let header = cursor.readBytes(8) else { return nil }
            let size = UInt64(header[0]) << 24 | UInt64(header[1]) << 16 | UInt64(header[2]) << 8 | UInt64(header[3])
            let type = String(data: header.subdata(in: 4..<8), encoding: .isoLatin1)
            guard size >= 8, cursor.offset >= 8, size <= end - (cursor.offset - 8) else { return nil }
            let payload = Int(size - 8)
            if type == "data", payload > 8 {
                _ = cursor.readBytes(8)
                return cursor.readString(byteCount: UInt64(payload - 8))
            }
            cursor.offset += UInt64(payload)
        }
        return nil
    }

    /// Movie header duration is an integer tick count divided by the timescale.
    private static func readMovieHeader(_ cursor: inout Cursor, end: UInt64) -> Double? {
        guard let head = cursor.readBytes(4), let version = head.first else { return nil }
        let timeBytes: UInt64 = version == 1 ? 16 : 8
        let durationBytes: UInt64 = version == 1 ? 8 : 4
        guard cursor.offset + timeBytes + 4 + durationBytes <= end else { return nil }
        cursor.offset += timeBytes
        guard let scale = cursor.readUInt(byteCount: 4), scale > 0,
              let ticks = cursor.readUInt(byteCount: durationBytes) else { return nil }
        return usableDuration(Double(ticks) / Double(scale))
    }

    private struct Size {
        var value: UInt64
        var unknown: Bool
    }

    private struct Cursor {
        let handle: FileHandle
        let fileSize: UInt64
        var offset: UInt64 = 0
        var windowStart: UInt64 = 0
        var window = Data()

        mutating func readID() -> UInt64? {
            guard let first = peek(0) else { return nil }
            let length = vintLength(first)
            guard length > 0, length <= 4, let bytes = readBytes(length) else { return nil }
            return bytes.reduce(0) { ($0 << 8) | UInt64($1) }
        }

        mutating func readSize() -> Size? {
            guard let first = peek(0) else { return nil }
            let length = vintLength(first)
            guard length > 0, length <= 8, let bytes = readBytes(length) else { return nil }
            let raw = bytes.reduce(0) { ($0 << 8) | UInt64($1) }
            let marker = UInt64(1) << (7 * UInt64(length))
            let value = raw & (marker - 1)
            return Size(value: value, unknown: value == marker - 1)
        }

        mutating func readString(byteCount: UInt64) -> String? {
            guard byteCount > 0 else { return nil }
            let count = Int(min(byteCount, UInt64(maxStringBytes)))
            guard let data = readBytes(count) else { return nil }
            if byteCount > UInt64(count) {
                offset += byteCount - UInt64(count)
            }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let trimmed, !trimmed.isEmpty else { return nil }
            if trimmed.count > Metadata.maxDescriptionCharacters {
                return String(trimmed.prefix(Metadata.maxDescriptionCharacters))
            }
            return trimmed
        }

        mutating func readUInt(byteCount: UInt64) -> UInt64? {
            guard byteCount >= 1, byteCount <= 8, let data = readBytes(Int(byteCount)) else { return nil }
            return data.reduce(0) { ($0 << 8) | UInt64($1) }
        }

        mutating func readFloat(byteCount: UInt64) -> Double? {
            if byteCount == 4, let data = readBytes(4) {
                let bits = data.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                return Double(Float(bitPattern: bits))
            }
            if byteCount == 8, let data = readBytes(8) {
                let bits = data.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                return Double(bitPattern: bits)
            }
            return nil
        }

        mutating func readBytes(_ count: Int) -> Data? {
            guard count > 0, fill(count) else { return nil }
            let start = Int(offset - windowStart)
            let slice = window.subdata(in: start..<(start + count))
            offset += UInt64(count)
            return slice
        }

        private mutating func peek(_ delta: Int) -> UInt8? {
            guard fill(delta + 1) else { return nil }
            return window[Int(offset - windowStart) + delta]
        }

        private mutating func fill(_ count: Int) -> Bool {
            let needed = offset + UInt64(count)
            if needed <= windowStart + UInt64(window.count), offset >= windowStart { return true }
            if offset >= fileSize { return false }
            handle.seek(toFileOffset: offset)
            let amount = Int(min(UInt64(256 * 1024), fileSize - offset))
            guard amount >= count, let data = try? handle.read(upToCount: amount), data.count >= count else {
                return false
            }
            window = data
            windowStart = offset
            return true
        }

        private func vintLength(_ first: UInt8) -> Int {
            var mask: UInt8 = 0x80
            var length = 1
            while length <= 8, first & mask == 0 {
                mask >>= 1
                length += 1
            }
            return first == 0 ? 0 : length
        }
    }
}
