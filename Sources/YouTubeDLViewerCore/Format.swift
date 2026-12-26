import Foundation

public enum Format {
    public static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// Whole hours for a long total, minutes for a short one.
    public static func hours(_ seconds: Double) -> String {
        let minutes = Int64((max(seconds, 0) / 60).rounded())
        if minutes < 60 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        let hours = Int64((Double(minutes) / 60).rounded())
        return hours == 1 ? "1 hour" : "\(decimal(hours)) hours"
    }

    public static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: count)
    }

    public static func decimal(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    public static func elapsed(_ seconds: TimeInterval) -> String {
        if seconds < 10 {
            return String(format: "%.1fs", seconds)
        }
        if seconds < 60 {
            return String(format: "%.0fs", seconds.rounded())
        }
        let whole = Int(seconds.rounded())
        let minutes = whole / 60
        let secs = whole % 60
        if minutes < 60 {
            return "\(minutes)m \(secs)s"
        }
        let hours = minutes / 60
        return "\(hours)h \(minutes % 60)m"
    }

    public static func fileTimestamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    public static func isoDay(from uploadDate: String) -> String? {
        guard uploadDate.count == 8, uploadDate.allSatisfy(\.isNumber) else { return nil }
        let year = uploadDate.prefix(4)
        let month = uploadDate.dropFirst(4).prefix(2)
        let day = uploadDate.suffix(2)
        return "\(year)-\(month)-\(day)"
    }

    public static func isoDay(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// Upload dates sort as noon UTC on that day so they stay on the published day in every time zone.
    /// Files without an upload date sort by modification time.
    public static func sortDate(uploadDate: String?, fileMTime: TimeInterval) -> (time: TimeInterval, label: String, isUploadDate: Bool) {
        if let uploadDate, let label = isoDay(from: uploadDate), let time = utcNoon(uploadDate) {
            return (time, label, true)
        }
        let date = Date(timeIntervalSince1970: fileMTime)
        return (fileMTime, isoDay(from: date), false)
    }

    private static func utcNoon(_ uploadDate: String) -> TimeInterval? {
        guard uploadDate.count == 8,
              let year = Int(uploadDate.prefix(4)),
              let month = Int(uploadDate.dropFirst(4).prefix(2)),
              let day = Int(uploadDate.suffix(2))
        else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        components.timeZone = TimeZone(secondsFromGMT: 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar.date(from: components)?.timeIntervalSince1970
    }
}
