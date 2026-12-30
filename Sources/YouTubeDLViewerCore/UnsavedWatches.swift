import Foundation

/// Places in videos that the server has not stored yet, such as when it is away as a video stops. They are kept on
/// this device, so they are still sent after the app was closed.
public struct UnsavedWatches {
    /// The newest place for each video, by the name the app gives that video.
    public private(set) var waiting: [String: WatchProgress]
    private let defaults: UserDefaults
    private let key: String

    /// `library` names one library on one server, like the startup list.
    public init(library: String, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        key = "unsavedWatches " + library
        waiting = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: WatchProgress].self, from: $0) } ?? [:]
    }

    /// Returns what is kept. A paused video reports the same place again and again, and keeps the date of the first time,
    /// so it does not look newer than what another device did since.
    @discardableResult
    public mutating func keep(_ progress: WatchProgress, for video: String) -> WatchProgress {
        if let kept = waiting[video], kept.status == progress.status, abs(kept.position - progress.position) < 0.5 {
            return kept
        }
        waiting[video] = progress
        save()
        return progress
    }

    /// The server has stored or refused this place. False when a newer one has taken over, or it was forgotten already.
    @discardableResult
    public mutating func forget(_ progress: WatchProgress, for video: String) -> Bool {
        guard waiting[video] == progress else { return false }
        forget(video)
        return true
    }

    public mutating func forget(_ video: String) {
        guard waiting.removeValue(forKey: video) != nil else { return }
        save()
    }

    private func save() {
        if waiting.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(waiting) {
            defaults.set(data, forKey: key)
        }
    }
}
