import Foundation

/// Work on the server that someone paused for one library. It is on disk, so a restart does not end a pause early.
struct WorkPauses: Codable, Equatable, Sendable {
    enum Work: String, Codable, Sendable {
        case grouping
        case youTube
    }

    static let length: TimeInterval = 7 * 24 * 60 * 60

    private var untilByWork: [String: Double] = [:]

    static func load(from url: URL) -> WorkPauses {
        guard let data = try? Data(contentsOf: url),
              let pauses = try? JSONDecoder().decode(WorkPauses.self, from: data) else { return WorkPauses() }
        return pauses
    }

    func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    /// Nil when the work is not paused, also once a pause has ended.
    func end(of work: Work, now: Date = Date()) -> Date? {
        guard let until = untilByWork[work.rawValue], until > now.timeIntervalSince1970 else { return nil }
        return Date(timeIntervalSince1970: until)
    }

    mutating func pause(_ work: Work, until: Date = Date().addingTimeInterval(length)) {
        untilByWork[work.rawValue] = until.timeIntervalSince1970
    }

    mutating func resume(_ work: Work) {
        untilByWork[work.rawValue] = nil
    }
}

/// The line that takes the place of a job's progress while it is paused. Apps make it themselves, because the day can
/// be another one where the server is. The server's own note is for apps from before the pause.
public enum PauseNote {
    public static func grouping(until: Double) -> String { "Grouping paused until \(day(until))" }
    public static func youTube(until: Double) -> String { "YouTube fetch paused until \(day(until))" }

    private static func day(_ time: Double) -> String {
        Date(timeIntervalSince1970: time).formatted(.dateTime.month(.abbreviated).day())
    }
}
