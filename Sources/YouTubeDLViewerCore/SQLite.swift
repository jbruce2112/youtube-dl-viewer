import Foundation
#if os(Linux)
import CSQLite3
#else
import SQLite3
#endif

public struct StoreError: LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }

    public init(message: String) {
        self.message = message
    }

    /// The index server could not be reached at all, as opposed to refusing one request.
    static let serverUnavailable = StoreError(message: "The index server isn't available.")
    public var isServerUnavailable: Bool { message == Self.serverUnavailable.message }
}

/// One SQLite connection. All use stays on `LibraryStore`'s actor; FULLMUTEX is a backstop.
final class SQLiteConnection: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// Shared index on an iOS file provider. SQLite cannot open that file in place.
    private let mirrorRemote: String?
    private let mirrorLocal: String?
    private var didClose = false

    convenience init(path: String) throws {
        if Self.needsLocalMirror(path) {
            let local = try Self.makeLocalMirror(of: path)
            try self.init(path: local, prepareNetworkJournal: false, mirrorRemote: path, mirrorLocal: local)
            return
        }
        try self.init(path: path, prepareNetworkJournal: true, mirrorRemote: nil, mirrorLocal: nil)
    }

    /// `prepareNetworkJournal` copies a WAL index off a network volume and switches it to a
    /// rollback journal. SQLite cannot open WAL there: the shared-memory file fails with
    /// "unable to open database file".
    private init(path: String, prepareNetworkJournal: Bool, mirrorRemote: String?, mirrorLocal: String?) throws {
        self.mirrorRemote = mirrorRemote
        self.mirrorLocal = mirrorLocal
        if prepareNetworkJournal, !Self.volumeIsLocal(path) {
            do {
                try Self.convertToRollbackJournalIfNeeded(path: path)
            } catch let error as StoreError {
                throw error
            } catch {
                throw StoreError(message: "Couldn't prepare the index on this drive. \(error.localizedDescription)")
            }
            if !Self.headerIsWAL(path) {
                Self.removeJournalSidecars(path)
            }
        }
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = path.withCString { sqlite3_open_v2($0, &opened, flags, nil) }
        guard result == SQLITE_OK, let opened else {
            let message = opened.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open the index"
            if let opened { sqlite3_close(opened) }
            throw StoreError(message: message)
        }
        handle = opened
        // WAL on a network volume cannot be opened, and two devices writing WAL can corrupt it.
        if Self.volumeIsLocal(path) {
            try exec("PRAGMA journal_mode = WAL")
            try exec("PRAGMA synchronous = NORMAL")
            try exec("PRAGMA busy_timeout = 4000")
        } else {
            try exec("PRAGMA journal_mode = DELETE")
            try exec("PRAGMA synchronous = FULL")
            try exec("PRAGMA busy_timeout = 15000")
        }
        try exec("PRAGMA temp_store = MEMORY")
        try exec("PRAGMA cache_size = -20000")
    }

    /// Makes a network copy openable. A non-empty `-wal` is recovered on local disk first.
    static func convertToRollbackJournalIfNeeded(path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else { return }
        guard headerIsWAL(path) else { return }
        let source = URL(fileURLWithPath: path)
        let name = source.lastPathComponent
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ytv-journal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let tempDB = tempRoot.appendingPathComponent(name)
        try FileManager.default.copyItem(at: source, to: tempDB)
        let wal = URL(fileURLWithPath: path + "-wal")
        if let size = try? wal.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
            try FileManager.default.copyItem(at: wal, to: tempRoot.appendingPathComponent(name + "-wal"))
        }
        let local = try SQLiteConnection(path: tempDB.path, prepareNetworkJournal: false, mirrorRemote: nil, mirrorLocal: nil)
        do {
            try local.exec("PRAGMA wal_checkpoint(TRUNCATE)")
            try local.exec("PRAGMA journal_mode = DELETE")
        } catch {
            local.close()
            throw error
        }
        local.close()
        for suffix in ["-wal", "-shm"] {
            let side = tempRoot.appendingPathComponent(name + suffix)
            if FileManager.default.fileExists(atPath: side.path) {
                try? FileManager.default.removeItem(at: side)
            }
        }
        try replaceFile(at: source, with: tempDB)
        removeJournalSidecars(path)
    }

    private static func headerIsWAL(_ path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 20), data.count >= 19 else { return false }
        return data.starts(with: Data("SQLite format 3\u{0}".utf8)) && data[18] == 2
    }

    private static func removeJournalSidecars(_ path: String) {
        for suffix in ["-wal", "-shm"] {
            let side = URL(fileURLWithPath: path + suffix)
            if FileManager.default.fileExists(atPath: side.path) {
                try? FileManager.default.removeItem(at: side)
            }
        }
    }

    private static func replaceFile(at destination: URL, with source: URL) throws {
        do {
            try FileReplacement.replace(destination, with: source)
        } catch {
            let backup = destination.appendingPathExtension("replacing")
            if FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.removeItem(at: backup)
            }
            try FileManager.default.moveItem(at: destination, to: backup)
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                try? FileManager.default.removeItem(at: backup)
            } catch {
                if !FileManager.default.fileExists(atPath: destination.path),
                   FileManager.default.fileExists(atPath: backup.path) {
                    try? FileManager.default.moveItem(at: backup, to: destination)
                }
                throw error
            }
        }
    }

    /// iOS opens a Files-app server folder through a file provider. SQLite's own open fails
    /// there with "unable to open database file", so the index is copied onto this device.
    static func needsLocalMirror(_ path: String) -> Bool {
        if pathLooksLikeFileProvider(path) { return true }
        switch fileSystemType(path) {
        case "userfs":
            return true
        #if os(iOS)
        case "smbfs", "nfs", "webdav", "cifs", "afpfs", "ftpfs":
            return true
        #endif
        default:
            return false
        }
    }

    private static func pathLooksLikeFileProvider(_ path: String) -> Bool {
        let lower = path.lowercased()
        return lower.contains("/livefiles/")
            || lower.contains("/file provider storage/")
            || lower.contains(".filesystems.")
    }

    private static func fileSystemType(_ path: String) -> String {
        #if canImport(Darwin)
        var info = statfs()
        let probed = statfs(path, &info) == 0 ? path : (path as NSString).deletingLastPathComponent
        guard statfs(probed, &info) == 0 else { return "" }
        return withUnsafeBytes(of: info.f_fstypename) { buffer in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: CChar.self) else { return "" }
            return String(cString: base)
        }
        #else
        _ = path
        return ""
        #endif
    }

    private static func makeLocalMirror(of path: String) throws -> String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let directory: URL
        do {
            let base = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            directory = base.appendingPathComponent("YouTubeDLViewer/mirrors", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw StoreError(message: "Couldn't prepare a local copy of the shared index. \(error.localizedDescription)")
        }
        let local = directory.appendingPathComponent(name)
        for suffix in ["", "-wal", "-shm"] {
            let side = URL(fileURLWithPath: local.path + suffix)
            if FileManager.default.fileExists(atPath: side.path) {
                try? FileManager.default.removeItem(at: side)
            }
        }
        guard FileManager.default.fileExists(atPath: path) else { return local.path }
        do {
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: local)
            let wal = URL(fileURLWithPath: path + "-wal")
            if let size = try? wal.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 {
                try FileManager.default.copyItem(at: wal, to: URL(fileURLWithPath: local.path + "-wal"))
            }
        } catch {
            throw StoreError(message: "Couldn't read the shared index. \(error.localizedDescription)")
        }
        return local.path
    }

    /// Writes this connection to `path` as a single database file.
    func writeSnapshot(to path: String) throws {
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
        try backupDatabase(to: path)
    }

    /// Copies the local mirror back to the file-provider index.
    func publishMirror() throws {
        guard let mirrorRemote else { return }
        let snapshot = (mirrorLocal ?? mirrorRemote) + ".snapshot"
        try writeSnapshot(to: snapshot)
        let remote = URL(fileURLWithPath: mirrorRemote)
        let parent = remote.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if FileManager.default.fileExists(atPath: remote.path) {
            try Self.replaceFile(at: remote, with: URL(fileURLWithPath: snapshot))
        } else {
            try FileManager.default.moveItem(atPath: snapshot, toPath: remote.path)
        }
        Self.removeJournalSidecars(mirrorRemote)
    }

    private func backupDatabase(to path: String) throws {
        guard let handle else { throw StoreError(message: "Index is closed") }
        var dest: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = path.withCString { sqlite3_open_v2($0, &dest, flags, nil) }
        guard result == SQLITE_OK, let dest else {
            let message = dest.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open the index"
            if let dest { sqlite3_close(dest) }
            throw StoreError(message: message)
        }
        defer { sqlite3_close(dest) }
        guard let backup = sqlite3_backup_init(dest, "main", handle, "main") else {
            throw StoreError(message: String(cString: sqlite3_errmsg(dest)))
        }
        let step = sqlite3_backup_step(backup, -1)
        let finished = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finished == SQLITE_OK else {
            throw StoreError(message: String(cString: sqlite3_errmsg(dest)))
        }
    }

    static func volumeIsLocal(_ path: String) -> Bool {
        var url = URL(fileURLWithPath: path)
        if !FileManager.default.fileExists(atPath: path) {
            url.deleteLastPathComponent()
        }
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey])
        return values?.volumeIsLocal ?? true
    }

    func close() {
        guard !didClose else { return }
        didClose = true
        if mirrorRemote != nil {
            try? publishMirror()
        }
        if let handle {
            sqlite3_close(handle)
            self.handle = nil
        }
    }

    deinit { close() }

    func exec(_ sql: String) throws {
        guard let handle else { throw StoreError(message: "Index is closed") }
        var error: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &error)
        if result != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(error)
            throw StoreError(message: message)
        }
    }

    func prepare(_ sql: String) throws -> Statement {
        guard let handle else { throw StoreError(message: "Index is closed") }
        return try Statement(handle: handle, sql: sql, transient: transient)
    }

    func queryDouble(_ sql: String) throws -> Double {
        let statement = try prepare(sql)
        guard try statement.step() else { return 0 }
        return statement.columnDouble(0) ?? 0
    }

    func queryInt64(_ sql: String) throws -> Int64 {
        let statement = try prepare(sql)
        guard try statement.step() else { throw StoreError(message: "Expected a row from the index") }
        return statement.columnInt(0) ?? 0
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
}

final class Statement {
    private var stmt: OpaquePointer?
    private let handle: OpaquePointer
    private let transient: sqlite3_destructor_type

    init(handle: OpaquePointer, sql: String, transient: sqlite3_destructor_type) throws {
        self.handle = handle
        self.transient = transient
        var prepared: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &prepared, nil)
        guard result == SQLITE_OK, let prepared else {
            throw StoreError(message: String(cString: sqlite3_errmsg(handle)))
        }
        stmt = prepared
    }

    deinit { sqlite3_finalize(stmt) }

    func reset() {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
    }

    func bindNull(_ index: Int32) {
        sqlite3_bind_null(stmt, index)
    }

    func bind(_ index: Int32, _ value: String) {
        _ = value.withCString { sqlite3_bind_text(stmt, index, $0, -1, transient) }
    }

    func bind(_ index: Int32, _ value: String?) {
        if let value {
            bind(index, value)
        } else {
            bindNull(index)
        }
    }

    func bind(_ index: Int32, _ value: Int64) {
        sqlite3_bind_int64(stmt, index, value)
    }

    func bind(_ index: Int32, _ value: Int64?) {
        if let value {
            bind(index, value)
        } else {
            bindNull(index)
        }
    }

    func bind(_ index: Int32, _ value: Double) {
        sqlite3_bind_double(stmt, index, value)
    }

    func bind(_ index: Int32, _ value: Double?) {
        if let value {
            bind(index, value)
        } else {
            bindNull(index)
        }
    }

    /// Returns true when a row is available.
    func step() throws -> Bool {
        let result = sqlite3_step(stmt)
        if result == SQLITE_ROW { return true }
        if result == SQLITE_DONE { return false }
        throw StoreError(message: String(cString: sqlite3_errmsg(handle)))
    }

    func stepDone() throws {
        if try step() {
            throw StoreError(message: "Unexpected row from the index")
        }
    }

    func columnString(_ index: Int32) -> String? {
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        guard let text = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: text)
    }

    func columnInt(_ index: Int32) -> Int64? {
        if sqlite3_column_type(stmt, index) == SQLITE_NULL { return nil }
        return sqlite3_column_int64(stmt, index)
    }

    func columnDouble(_ index: Int32) -> Double? {
        let type = sqlite3_column_type(stmt, index)
        if type == SQLITE_NULL { return nil }
        if type == SQLITE_INTEGER || type == SQLITE_FLOAT {
            return sqlite3_column_double(stmt, index)
        }
        return nil
    }
}
