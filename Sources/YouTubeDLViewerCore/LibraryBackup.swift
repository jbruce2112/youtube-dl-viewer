import Foundation

/// Copies of one library's database, kept by the server in `backups/` beside `libraries/`.
/// A copy is one complete SQLite file. The server's settings file, with the token and the xAI key, is never copied.
struct LibraryBackup: Sendable {
    enum Kind: String, Sendable, CaseIterable {
        case daily
        /// Taken before a newer server changes the tables.
        case beforeUpgrade = "before-upgrade"

        var kept: Int {
            switch self {
            case .daily: 7
            case .beforeUpgrade: 1
            }
        }
    }

    static let folderName = "backups"
    static let interval: TimeInterval = 24 * 60 * 60
    /// After a copy that failed. A full disk may have room again by then.
    static let retryInterval: TimeInterval = 60 * 60

    let database: URL
    /// Named after the database, without `.sqlite`.
    let directory: URL

    init(root: URL, database name: String) {
        database = root
            .appendingPathComponent(AppDataStore.librariesName, isDirectory: true)
            .appendingPathComponent(name)
        directory = root
            .appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent((name as NSString).deletingPathExtension, isDirectory: true)
    }

    /// Copies the database while the server keeps using it. Older copies go only once the new one has passed its check.
    /// Returns nil when no video is listed, because an empty database must not push out a copy that has something in it.
    @discardableResult
    func make(_ kind: Kind, now: Date = Date()) throws -> URL? {
        // Opening a missing file would create an empty one in its place.
        guard FileManager.default.fileExists(atPath: database.path) else {
            throw StoreError(message: "The library's database is missing.")
        }
        let source = try SQLiteConnection(path: database.path)
        defer { source.close() }
        guard try source.queryInt64("SELECT EXISTS (SELECT 1 FROM videos)") != 0 else { return nil }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        removeUnfinished()
        defer { removeUnfinished() }
        let unfinished = directory.appendingPathComponent(Self.unfinishedName)
        try source.writeSnapshot(to: unfinished.path)
        try Self.check(unfinished)
        let copy = directory.appendingPathComponent(Self.fileName(kind, at: now))
        try FileManager.default.moveItem(at: unfinished, to: copy)
        do {
            try removeOld(kind, sparing: copy)
        } catch {
            // The new copy is good, so this is not a failed backup.
            IndexLog.error(category: "backup", "An older copy could not be removed. \(error.localizedDescription)")
        }
        return copy
    }

    /// When the copies of this kind were made, newest first, as their names say.
    func dates(_ kind: Kind) -> [Date] {
        copies(kind).map(\.date)
    }

    /// A date in the future comes from a clock that was wrong, so it does not hold a copy back.
    static func isDue(copies: [Date], lastAttempt: Date?, now: Date) -> Bool {
        func isWithin(_ interval: TimeInterval, _ date: Date) -> Bool {
            let age = now.timeIntervalSince(date)
            return age >= 0 && age < interval
        }
        if let lastAttempt, isWithin(retryInterval, lastAttempt) { return false }
        return !copies.contains { isWithin(interval, $0) }
    }

    /// Whether a daily copy should have been made by now. A failed one is tried again within this time.
    /// `running` is when the schedule started, because no copy could be made before that.
    /// `lastSuccess` is the last try that went well, which leaves no copy when the library is empty.
    static func isOverdue(lastCopy: Date?, lastSuccess: Date?, running: Date?, now: Date) -> Bool {
        guard let latest = [lastCopy, lastSuccess, running].compactMap({ $0 }).max() else { return false }
        return now.timeIntervalSince(latest) > interval + retryInterval
    }

    private static let unfinishedName = "unfinished.sqlite"

    /// Leaves one file that opens by itself, with no `-wal` beside it.
    private static func check(_ copy: URL) throws {
        let connection = try SQLiteConnection(path: copy.path)
        defer { connection.close() }
        try connection.exec("PRAGMA journal_mode = DELETE")
        let statement = try connection.prepare("PRAGMA integrity_check(1)")
        guard try statement.step(), let answer = statement.columnString(0) else {
            throw StoreError(message: "The copy could not be checked.")
        }
        guard answer == "ok" else {
            throw StoreError(message: "The copy is damaged. \(answer)")
        }
    }

    private func removeUnfinished() {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(Self.unfinishedName + suffix))
        }
    }

    private func removeOld(_ kind: Kind, sparing newest: URL) throws {
        let others = copies(kind).filter { $0.url.lastPathComponent != newest.lastPathComponent }
        for old in others.dropFirst(kind.kept - 1) {
            try FileManager.default.removeItem(at: old.url)
        }
    }

    /// Only files this server named. Anything else in the folder is left alone.
    private func copies(_ kind: Kind) -> [(url: URL, date: Date)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let formatter = Self.formatter()
        return names.compactMap { name -> (url: URL, date: Date)? in
            let prefix = kind.rawValue + "-"
            guard name.hasPrefix(prefix), name.hasSuffix(".sqlite"),
                  let date = formatter.date(from: String(name.dropFirst(prefix.count).dropLast(".sqlite".count)))
            else { return nil }
            return (directory.appendingPathComponent(name), date)
        }.sorted { $0.date > $1.date }
    }

    static func fileName(_ kind: Kind, at date: Date) -> String {
        "\(kind.rawValue)-\(formatter().string(from: date)).sqlite"
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }
}

extension SQLiteConnection {
    /// Whether opening this file as a library would change its tables. False for a new file and for one a newer app wrote.
    static func libraryNeedsUpgrade(path: String) throws -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let current = try SQLiteConnection(path: path)
        defer { current.close() }
        let version = try current.queryInt64("PRAGMA user_version")
        guard version > 0 else { return false }
        let latest = try SQLiteConnection(path: ":memory:")
        defer { latest.close() }
        try latest.migrateLibrarySchema()
        let latestVersion = try latest.queryInt64("PRAGMA user_version")
        if version != latestVersion { return version < latestVersion }
        // Extra tables arrive without a new version number.
        return try !latest.schemaNames().isSubset(of: current.schemaNames())
    }

    private func schemaNames() throws -> Set<String> {
        let statement = try prepare("SELECT name FROM sqlite_master")
        var names: Set<String> = []
        while try statement.step() {
            if let name = statement.columnString(0) { names.insert(name) }
        }
        return names
    }
}
