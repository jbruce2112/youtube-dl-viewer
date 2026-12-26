import Foundation

public enum WatchStatus: String, Sendable, Hashable, Codable {
    case unwatched
    case inProgress
    case watched

    public var label: String {
        switch self {
        case .unwatched: "Unwatched"
        case .inProgress: "In progress"
        case .watched: "Watched"
        }
    }
}

public enum WatchFilter: String, CaseIterable, Sendable, Hashable, Codable {
    case all
    case unfinished
    case inProgress
    case watched

    public var label: String {
        switch self {
        case .all: "All"
        case .unfinished: "Still to watch"
        case .inProgress: "In progress"
        case .watched: "Watched"
        }
    }
}

public struct WatchProgress: Sendable, Equatable, Codable {
    public var status: WatchStatus
    public var position: TimeInterval
    public var updatedAt: Date?

    public init(status: WatchStatus, position: TimeInterval, updatedAt: Date?) {
        self.status = status
        self.position = position
        self.updatedAt = updatedAt
    }

    public static let unwatched = WatchProgress(status: .unwatched, position: 0, updatedAt: nil)

    /// Where Play should start. A finished video, or one that barely started, starts over.
    public var resumePosition: TimeInterval {
        guard status == .inProgress, position >= WatchRules.minimumProgress else { return 0 }
        return position
    }
}

public enum WatchRules {
    /// Opening a file and quitting at once stays below this, so a finished video stays finished.
    public static let minimumProgress: TimeInterval = 8
    /// Long videos also count as watched in the last few seconds, once that point is past 95%.
    public static let endingWindow: TimeInterval = 15
    public static let endingFraction = 0.95

    /// Turns a player reading into stored progress.
    /// Returns nil when the playhead is still in the opening seconds.
    public static func record(position: TimeInterval, duration: TimeInterval?, now: Date = Date()) -> WatchProgress? {
        guard position.isFinite, position >= minimumProgress else { return nil }
        if finished(position: position, duration: duration) {
            return WatchProgress(status: .watched, position: 0, updatedAt: now)
        }
        return WatchProgress(status: .inProgress, position: position, updatedAt: now)
    }

    public static func markWatched(now: Date = Date()) -> WatchProgress {
        WatchProgress(status: .watched, position: 0, updatedAt: now)
    }

    public static func markUnwatched(now: Date = Date()) -> WatchProgress {
        WatchProgress(status: .unwatched, position: 0, updatedAt: now)
    }

    public static func finished(position: TimeInterval, duration: TimeInterval?) -> Bool {
        guard let duration, duration.isFinite, duration > 1, position.isFinite else { return false }
        let threshold = max(duration * endingFraction, duration - endingWindow)
        return position >= threshold
    }
}
