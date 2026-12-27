import Foundation

/// Counts downloads in a row that got no answer, so a run stops when YouTube refuses this computer or the network
/// is down. Asking on would make a block last longer.
public struct UnansweredRun: Sendable {
    public static let limit = 5
    /// The videos asked since the last answer.
    public private(set) var keys: [String] = []

    public init() {}

    public var shouldStop: Bool { keys.count >= Self.limit }

    public mutating func answered() { keys = [] }
    public mutating func unanswered(_ key: String) { keys.append(key) }
}

/// Local reminder of work that failed for a reason that will not change on the next launch.
/// The list lives on this device. It is not written into the shared index.
public struct BackgroundRetryList: Codable, Equatable, Sendable {
    public static let week: TimeInterval = 7 * 24 * 60 * 60
    public static let day: TimeInterval = 24 * 60 * 60

    public var nextRetryByKey: [String: Double]

    public init(nextRetryByKey: [String: Double] = [:]) {
        self.nextRetryByKey = nextRetryByKey
    }

    public static func load(from url: URL) -> BackgroundRetryList {
        guard let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode(BackgroundRetryList.self, from: data) else {
            return BackgroundRetryList()
        }
        return list
    }

    public func write(to url: URL) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        let temporary = directory.appendingPathComponent(url.lastPathComponent + ".tmp")
        do {
            try data.write(to: temporary, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileReplacement.replace(url, with: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    public func isWaiting(_ key: String, now: Date = Date()) -> Bool {
        guard let until = nextRetryByKey[key] else { return false }
        return until > now.timeIntervalSince1970
    }

    public func dueKeys(now: Date = Date()) -> Set<String> {
        let now = now.timeIntervalSince1970
        return Set(nextRetryByKey.compactMap { key, until in until <= now ? key : nil })
    }

    /// Seconds until the soonest parked key. Nil when the list is empty. Zero when a key is already due.
    public func waitSeconds(now: Date = Date()) -> TimeInterval? {
        guard let soonest = nextRetryByKey.values.min() else { return nil }
        return max(0, soonest - now.timeIntervalSince1970)
    }

    public mutating func park(_ key: String, now: Date = Date(), interval: TimeInterval = BackgroundRetryList.week) {
        nextRetryByKey[key] = now.timeIntervalSince1970 + interval
    }

    public mutating func clear(_ key: String) {
        nextRetryByKey.removeValue(forKey: key)
    }
}
