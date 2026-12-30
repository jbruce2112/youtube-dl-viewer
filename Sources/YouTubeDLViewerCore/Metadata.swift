import CoreFoundation
import Foundation

public struct ParsedMetadata: Sendable, Equatable {
    public var videoID: String?
    public var title: String?
    public var videoDescription: String
    public var uploader: String
    public var channel: String
    public var uploadDate: String?
    public var duration: Double?
    public var webpageURL: String?
    public var extractor: String?
    public var tags: [String]
    public var viewCount: Int64?
    public var playlist: String
    /// When yt-dlp fetched the details, which it does just before the download. youtube-dl never saved this.
    public var fetchedAt: TimeInterval?
}

public enum Metadata {
    public static let maxDescriptionCharacters = 200_000

    public static func parse(data: Data) -> ParsedMetadata? {
        var payload = data
        if payload.starts(with: [0xEF, 0xBB, 0xBF]) {
            payload = payload.dropFirst(3)
        }
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            return nil
        }

        var tags = stringArray(object["tags"])
        for category in stringArray(object["categories"]) where !tags.contains(category) {
            tags.append(category)
        }
        if tags.count > 100 {
            tags = Array(tags.prefix(100))
        }

        let description = capped(string(object["description"]) ?? "", limit: maxDescriptionCharacters)
        let playlist = capped(
            string(object["playlist_title"]) ?? string(object["playlist"]) ?? string(object["album"]) ?? "",
            limit: 500
        )

        return ParsedMetadata(
            videoID: cleanID(string(object["id"])),
            title: cappedOptional(string(object["title"]) ?? string(object["fulltitle"]), limit: 1000),
            videoDescription: description,
            uploader: capped(string(object["uploader"]) ?? string(object["creator"]) ?? "", limit: 300),
            channel: capped(string(object["channel"]) ?? "", limit: 300),
            uploadDate: normalizeUploadDate(string(object["upload_date"])),
            duration: length(object["duration"]),
            webpageURL: webpage(string(object["webpage_url"]) ?? string(object["original_url"])),
            extractor: cappedOptional(string(object["extractor_key"]) ?? string(object["extractor"]), limit: 80),
            tags: tags,
            viewCount: nonNegativeInt(object["view_count"]),
            playlist: playlist,
            fetchedAt: fetchTime(object["epoch"])
        )
    }

    public static func videoID(fromFilename filename: String) -> String? {
        let base = (filename as NSString).deletingPathExtension
        return firstCapture(#"\[([0-9A-Za-z_-]{11})\]$"#, in: base)
    }

    public static func titleFromFilename(_ filename: String) -> String {
        var base = (filename as NSString).deletingPathExtension
        if let id = videoID(fromFilename: filename) {
            let suffix = " [\(id)]"
            if base.hasSuffix(suffix) {
                base.removeLast(suffix.count)
            }
        }
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? filename : trimmed
    }

    public static func isYouTubeExtractor(_ extractor: String?) -> Bool {
        guard let extractor, !extractor.isEmpty else { return true }
        return extractor.compare("youtube", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    public static func preferredChannel(channel: String, uploader: String) -> String {
        if !channel.isEmpty { return channel }
        return uploader
    }

    private static func string(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let number as Int:
            return String(number)
        case let number as Int64:
            return String(number)
        case let number as Double:
            // Nil for a fraction, and for a number that is too large.
            return Int64(exactly: number).map { String($0) } ?? String(number)
        case let number as NSNumber:
            // Bool is an NSNumber. Don't treat it as an id or a count.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let double = number.doubleValue
            if double.rounded() == double, double >= Double(Int64.min), double <= Double(Int64.max) {
                return String(number.int64Value)
            }
            return number.stringValue
        default:
            return nil
        }
    }

    private static func stringArray(_ value: Any?) -> [String] {
        guard let values = value as? [Any] else { return [] }
        var result: [String] = []
        for item in values {
            guard let text = string(item) else { continue }
            if !result.contains(text) {
                result.append(text)
            }
        }
        return result
    }

    private static func finiteNonNegative(_ value: Any?) -> Double? {
        let number: Double? = switch value {
        case let duration as Double: duration
        case let duration as Int: Double(duration)
        case let duration as NSNumber: duration.doubleValue
        case let duration as String: Double(duration)
        default: nil
        }
        guard let number, number.isFinite, number >= 0 else { return nil }
        return number
    }

    /// Nil for a length that no video has.
    private static func length(_ value: Any?) -> Double? {
        finiteNonNegative(value).flatMap { $0 < 365 * 24 * 60 * 60 ? $0 : nil }
    }

    /// Nil for a time before YouTube existed or in the future.
    private static func fetchTime(_ value: Any?) -> TimeInterval? {
        guard let time = finiteNonNegative(value), time >= 1_108_339_200,
              time <= Date().timeIntervalSince1970 + 24 * 60 * 60
        else { return nil }
        return time
    }

    private static func nonNegativeInt(_ value: Any?) -> Int64? {
        let number: Int64? = switch value {
        case let count as Int: Int64(count)
        case let count as Int64: count
        case let count as Double: Int64(exactly: count.rounded(.towardZero))
        case let count as NSNumber: count.int64Value
        case let count as String: Int64(count)
        default: nil
        }
        guard let number, number >= 0 else { return nil }
        return number
    }

    private static func normalizeUploadDate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let digits = raw.filter(\.isNumber)
        guard digits.count == 8 else { return nil }
        return digits
    }

    private static func webpage(_ raw: String?) -> String? {
        guard let raw, raw.contains("://") else { return nil }
        return raw
    }

    private static func cleanID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64, !trimmed.contains(where: \.isWhitespace) else {
            return nil
        }
        return trimmed
    }

    private static func capped(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit))
    }

    private static func cappedOptional(_ text: String?, limit: Int) -> String? {
        guard let text else { return nil }
        let capped = capped(text, limit: limit)
        return capped.isEmpty ? nil : capped
    }

    private static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let capture = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[capture])
    }
}
