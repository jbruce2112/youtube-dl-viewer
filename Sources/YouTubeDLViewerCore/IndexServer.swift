import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if canImport(Darwin)
import Darwin
private enum POSIX {
    static func close(_ fd: Int32) { Darwin.close(fd) }
    static func bind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
        Darwin.bind(fd, addr, len)
    }
    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
        Darwin.listen(fd, backlog)
    }
    static func accept(
        _ fd: Int32,
        _ addr: UnsafeMutablePointer<sockaddr>?,
        _ len: UnsafeMutablePointer<socklen_t>?
    ) -> Int32 {
        Darwin.accept(fd, addr, len)
    }
    static func recv(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ count: Int, _ flags: Int32) -> Int {
        Darwin.recv(fd, buf, count, flags)
    }
    static func send(_ fd: Int32, _ buf: UnsafeRawPointer, _ count: Int, _ flags: Int32) -> Int {
        Darwin.send(fd, buf, count, flags)
    }
}
#else
import Glibc
private enum POSIX {
    static func close(_ fd: Int32) { _ = Glibc.close(fd) }
    static func bind(_ fd: Int32, _ addr: UnsafePointer<sockaddr>?, _ len: socklen_t) -> Int32 {
        Glibc.bind(fd, addr, len)
    }
    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 {
        Glibc.listen(fd, backlog)
    }
    static func accept(
        _ fd: Int32,
        _ addr: UnsafeMutablePointer<sockaddr>?,
        _ len: UnsafeMutablePointer<socklen_t>?
    ) -> Int32 {
        Glibc.accept(fd, addr, len)
    }
    static func recv(_ fd: Int32, _ buf: UnsafeMutableRawPointer!, _ count: Int, _ flags: Int32) -> Int {
        Glibc.recv(fd, buf, count, flags)
    }
    static func send(_ fd: Int32, _ buf: UnsafeRawPointer!, _ count: Int, _ flags: Int32) -> Int {
        Glibc.send(fd, buf, count, flags)
    }
}
#endif

/// Settings for the process that owns the library databases and the video files.
/// `archives` are folders on this machine. The catalog stores those paths.
public struct IndexServerOptions: Sendable {
    public var dataRoot: URL
    public var token: String
    public var listenHost: String
    public var listenPort: UInt16
    public var xaiKey: String?
    public var archives: [String]
    /// Nil keeps the server from asking YouTube anything.
    public var youTube: YouTubeTool?

    public init(
        dataRoot: URL,
        token: String,
        listenHost: String = "127.0.0.1",
        listenPort: UInt16 = 0,
        xaiKey: String? = nil,
        archives: [String] = [],
        youTube: YouTubeTool? = nil
    ) {
        self.youTube = youTube
        self.dataRoot = dataRoot
        self.token = token
        self.listenHost = listenHost
        self.listenPort = listenPort
        let trimmed = xaiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.xaiKey = trimmed.isEmpty ? nil : trimmed
        var seen: [String] = []
        for archive in archives {
            let path = LibraryPath.normalize(archive)
            guard path != "/", !path.isEmpty, !seen.contains(path) else { continue }
            seen.append(path)
        }
        self.archives = seen
    }
}

/// The only process that opens `libraries/*.sqlite`. Clients talk to it over HTTP.
public final class IndexServer: @unchecked Sendable {
    public let port: UInt16
    private let listenFD: Int32
    private let service: IndexService
    private let lock = NSLock()
    private var stopped = false
    private var started = false

    public init(options: IndexServerOptions) throws {
        let trimmed = options.token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StoreError(message: "The index server needs a token.")
        }
        var options = options
        options.token = trimmed
        try FileManager.default.createDirectory(at: options.dataRoot, withIntermediateDirectories: true)
        try Self.registerArchives(options.archives, dataRoot: options.dataRoot)
        let (fd, port) = try IndexSocket.listen(host: options.listenHost, port: options.listenPort)
        self.listenFD = fd
        self.port = port
        self.service = IndexService(options: options)
    }

    /// Each configured folder becomes a library. The stored path is the folder on this machine.
    private static func registerArchives(_ archives: [String], dataRoot: URL) throws {
        for archive in archives {
            try AppDataStore.record(archivePath: archive, root: dataRoot, createRoot: true)
        }
    }

    public func start() {
        lock.lock()
        let already = started
        started = true
        lock.unlock()
        guard !already else { return }
        let thread = Thread { [self] in
            self.acceptLoop()
        }
        thread.name = "index-server"
        thread.start()
    }

    /// Group every library when an xAI key is configured. A library with nothing new to group finishes quietly.
    public func groupAll() async {
        await service.groupAll()
    }

    /// Takes a frame from every video that has no thumbnail to download. Returns once the work has started.
    public func snapshotAll() async {
        await service.snapshotAll()
    }

    /// Reads the codecs of every file that has not been read yet, and tries the unreadable ones once more.
    /// Returns once the work has started.
    public func readMediaAll() async {
        await service.readMediaAll()
    }

    /// Asks YouTube for missing tags, comments, and thumbnails, and now and then whether an older video is still there.
    /// Returns once the work has started.
    public func fetchFromYouTube() async {
        await service.beginYouTube()
    }

    /// Rescans a library once its last rescan is this old, whoever started that one. Returns at once.
    public func rescanOnSchedule(every interval: TimeInterval = 6 * 60 * 60) async {
        await service.rescanOnSchedule(every: interval)
    }

    /// Copies each library's database once the newest copy is a day old. Returns at once.
    public func backUpOnSchedule() async {
        await service.backUpOnSchedule()
    }

    public func stop() {
        guard closeListener() else { return }
        let service = service
        Task { await service.shutdown() }
    }

    /// Like `stop()`, and returns once the work has been told to stop and the databases are closed.
    public func shutDown() async {
        guard closeListener() else { return }
        await service.shutdown()
    }

    /// False when the server was already stopped.
    private func closeListener() -> Bool {
        lock.lock()
        let already = stopped
        stopped = true
        lock.unlock()
        guard !already else { return false }
        POSIX.close(listenFD)
        return true
    }

    private func acceptLoop() {
        while !isStopped {
            var storage = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &storage) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                    POSIX.accept(listenFD, rebound, &length)
                }
            }
            if client < 0 { continue }
            Thread.detachNewThread { [service] in
                IndexSocket.configure(client)
                guard let request = IndexSocket.readRequest(client) else {
                    POSIX.close(client)
                    return
                }
                let result = IndexWait.wait {
                    await service.handle(
                        method: request.method,
                        path: request.path,
                        query: request.query,
                        headers: request.headers,
                        body: request.body
                    )
                }
                if let file = result.file {
                    IndexSocket.writeFile(client, status: result.status, file: file, headOnly: result.headOnly)
                } else {
                    IndexSocket.write(
                        client,
                        status: result.status,
                        body: result.body,
                        contentType: result.contentType,
                        extra: result.extraHeaders
                    )
                }
                POSIX.close(client)
            }
        }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
}

private struct IndexRequestBytes: Sendable {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data
}

private struct ServedFile: Sendable {
    var path: String
    var contentType: String
    var offset: UInt64
    var count: UInt64
    var total: UInt64
}

private struct IndexHTTPResult: Sendable {
    var status: Int
    var body: Data
    var contentType: String = "application/json; charset=utf-8"
    var extraHeaders: [(String, String)] = []
    var file: ServedFile?
    var headOnly: Bool = false

    static func json<T: Encodable>(_ value: T, status: Int = 200) -> IndexHTTPResult {
        guard let body = try? IndexJSON.data(value) else {
            return failure("The index server could not write a response.", status: 500)
        }
        return IndexHTTPResult(status: status, body: body)
    }

    static func failure(_ message: String, status: Int) -> IndexHTTPResult {
        let body = (try? IndexJSON.data(IndexErrorBody(error: message))) ?? Data()
        return IndexHTTPResult(status: status, body: body)
    }
}

private final class IndexBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?

    func store(_ value: T) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func take() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value!
    }
}

private enum IndexWait {
    static func wait<T: Sendable>(_ body: @escaping @Sendable () async -> T) -> T {
        let box = IndexBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            let value = await body()
            box.store(value)
            semaphore.signal()
        }
        semaphore.wait()
        return box.take()
    }
}

private enum IndexSocket {
    static func listen(host: String, port: UInt16) throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, streamType, 0)
        guard fd >= 0 else {
            throw StoreError(message: "Couldn't open a socket for the index server.")
        }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        if host == "0.0.0.0" {
            address.sin_addr.s_addr = 0
        } else {
            let parsed = host.withCString { inet_pton(AF_INET, $0, &address.sin_addr) }
            guard parsed == 1 else {
                POSIX.close(fd)
                throw StoreError(message: "The index server listen address \(host) is not an IPv4 address.")
            }
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                POSIX.bind(fd, rebound, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let message = String(cString: strerror(errno))
            POSIX.close(fd)
            throw StoreError(message: "Couldn't listen on \(host):\(port). \(message)")
        }
        guard POSIX.listen(fd, 128) == 0 else {
            let message = String(cString: strerror(errno))
            POSIX.close(fd)
            throw StoreError(message: "Couldn't listen on \(host):\(port). \(message)")
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { rebound in
                getsockname(fd, rebound, &length)
            }
        }
        return (fd, UInt16(bigEndian: address.sin_port))
    }

    /// A player that disconnects early must fail the write. By default it ends the whole process with SIGPIPE.
    #if canImport(Darwin)
    private static let sendFlags: Int32 = 0
    #else
    private static let sendFlags = Int32(MSG_NOSIGNAL)
    #endif

    static func configure(_ fd: Int32) {
        #if canImport(Darwin)
        var quiet: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var timeout = timeval()
        timeout.tv_sec = 120
        timeout.tv_usec = 0
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var yes: Int32 = 1
        _ = setsockopt(fd, tcpLevel, tcpNoDelay, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
    }

    #if canImport(Darwin)
    private static let streamType: Int32 = SOCK_STREAM
    private static let tcpLevel: Int32 = IPPROTO_TCP
    private static let tcpNoDelay: Int32 = TCP_NODELAY
    #else
    private static let streamType = Int32(SOCK_STREAM.rawValue)
    private static let tcpLevel = Int32(IPPROTO_TCP)
    private static let tcpNoDelay = Int32(TCP_NODELAY)
    #endif

    static func readRequest(_ fd: Int32) -> IndexRequestBytes? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        let headerEnd = Data("\r\n\r\n".utf8)
        while buffer.range(of: headerEnd) == nil {
            if buffer.count > 65_536 { return nil }
            let count = POSIX.recv(fd, &chunk, chunk.count, 0)
            if count <= 0 { return nil }
            buffer.append(contentsOf: chunk.prefix(count))
        }
        guard let split = buffer.range(of: headerEnd) else { return nil }
        guard let headerText = String(data: buffer[..<split.lowerBound], encoding: .utf8) else { return nil }
        var rest = Data(buffer[split.upperBound...])
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let pieces = requestLine.split(separator: " ")
        guard pieces.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard length >= 0, length <= 8_000_000 else { return nil }
        while rest.count < length {
            let count = POSIX.recv(fd, &chunk, chunk.count, 0)
            if count <= 0 { return nil }
            rest.append(contentsOf: chunk.prefix(count))
        }
        let target = String(pieces[1])
        let (path, query) = splitTarget(target)
        return IndexRequestBytes(
            method: String(pieces[0]),
            path: path,
            query: query,
            headers: headers,
            body: Data(rest.prefix(length))
        )
    }

    static func write(
        _ fd: Int32,
        status: Int,
        body: Data,
        contentType: String = "application/json; charset=utf-8",
        extra: [(String, String)] = []
    ) {
        var header = "HTTP/1.1 \(status) \(reason(status))\r\n"
        header += "Content-Type: \(contentType)\r\n"
        for (name, value) in extra {
            header += "\(name): \(value)\r\n"
        }
        header += "Content-Length: \(body.count)\r\n"
        header += "Connection: close\r\n\r\n"
        var bytes = Data(header.utf8)
        bytes.append(body)
        _ = sendAll(fd, bytes)
    }

    /// Streams a slice of a file. A paused player can sit on the socket, so the send timeout is long.
    static func writeFile(_ fd: Int32, status: Int, file: ServedFile, headOnly: Bool) {
        var timeout = timeval()
        timeout.tv_sec = 600
        timeout.tv_usec = 0
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var header = "HTTP/1.1 \(status) \(reason(status))\r\n"
        header += "Content-Type: \(file.contentType)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Content-Length: \(file.count)\r\n"
        if status == 206, file.count > 0 {
            let end = file.offset + file.count - 1
            header += "Content-Range: bytes \(file.offset)-\(end)/\(file.total)\r\n"
        }
        header += "Connection: close\r\n\r\n"
        guard sendAll(fd, Data(header.utf8)), !headOnly, file.count > 0 else { return }
        guard let handle = FileHandle(forReadingAtPath: file.path) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: file.offset)
            var remaining = file.count
            while remaining > 0 {
                let length = Int(min(remaining, 256 * 1024))
                guard let chunk = try handle.read(upToCount: length), !chunk.isEmpty else { return }
                guard sendAll(fd, chunk) else { return }
                remaining -= UInt64(chunk.count)
            }
        } catch {
            return
        }
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 206: "Partial Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 416: "Range Not Satisfiable"
        default: "Error"
        }
    }

    private static func sendAll(_ fd: Int32, _ data: Data) -> Bool {
        var offset = 0
        let total = data.count
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return total == 0 }
            while offset < total {
                let sent = POSIX.send(fd, base.advanced(by: offset), total - offset, sendFlags)
                if sent <= 0 { return false }
                offset += sent
            }
            return true
        }
    }

    private static func splitTarget(_ target: String) -> (String, [String: String]) {
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let path = parts[0].removingPercentEncoding ?? parts[0]
        var query: [String: String] = [:]
        guard parts.count == 2 else { return (path, query) }
        for pair in parts[1].split(separator: "&") {
            let bits = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let name = bits.first?.removingPercentEncoding else { continue }
            let raw = bits.count > 1 ? bits[1] : ""
            query[name] = raw.removingPercentEncoding ?? raw
        }
        return (path, query)
    }
}

private actor IndexService {
    private let dataRoot: URL
    private let token: String
    private let xaiKey: String?
    private var stores: [String: LibraryStore] = [:]
    private var scans: [String: ScanJob] = [:]
    /// When each library's last rescan started, including one that failed or was stopped.
    private var scanStarts: [String: Date] = [:]
    private var scheduleTask: Task<Void, Never>?
    private var backupTask: Task<Void, Never>?
    /// When each library was last copied by the schedule, or failed to be.
    private var backupAttempts: [String: Date] = [:]
    /// The last try that went well, and the latest one if it failed. A restart forgets both and then tries at once.
    private var backupSuccesses: [String: Date] = [:]
    private var backupFailures: [String: (at: Date, reason: String)] = [:]
    private var backupsStarted: Date?
    /// Libraries copied before an upgrade since the server started. An upgrade that keeps failing gets one copy.
    private var upgradeCopies: Set<String> = []
    private var groups: [String: GroupJob] = [:]
    private var wakes: [String: Task<Void, Never>] = [:]
    private var pauses: [String: WorkPauses] = [:]
    private var tickets: [String: MediaTicket] = [:]
    private var frameTasks: [String: Task<Void, Never>] = [:]
    private var frameRequests: Set<String> = []
    /// Files ffmpeg could not read. They are tried again after a rescan.
    private var frameFailures: [String: Set<Int64>] = [:]
    /// Videos handled in the current run.
    private var frameCompleted: [String: Int] = [:]
    private var frameNotes: [String: String] = [:]
    private var mediaTasks: [String: Task<Void, Never>] = [:]
    private var mediaRequests: Set<String> = []
    private var compareTasks: [String: Task<Void, Never>] = [:]
    /// Files that were out of reach or took too long. They are tried again after a rescan.
    private var compareFailures: [String: Set<Int64>] = [:]

    private let youTubeTool: YouTubeTool?
    /// What the apps are told about each library.
    private var youTube: [String: YouTubeStatus] = [:]
    /// The video someone has just opened, which goes first.
    private var youTubePriority: [String: String] = [:]
    private var youTubeTask: Task<Void, Never>?
    private var youTubeRequested = false
    private var youTubeWake: Task<Void, Never>?
    private var youTubeVisit: (database: String, visit: YouTubeVisit)?
    private var youTubeLastVisit = Date.distantPast
    private var youTubeLastCheck = Date.distantPast
    private var youTubeToolUpdate = Date.distantPast
    /// One address asks for every library, so they all wait together.
    private var youTubeWaitsUntil: Date?
    private var youTubeUnanswered = UnansweredRun()
    /// Videos in the current run that have to be asked about again tomorrow.
    private var youTubePostponed: [String: Int] = [:]
    /// Checks that got no answer. A restart may ask about those again.
    private var youTubeCheckRetries = BackgroundRetryList()

    init(options: IndexServerOptions) {
        dataRoot = options.dataRoot
        token = options.token
        xaiKey = options.xaiKey
        youTubeTool = options.youTube
    }

    func shutdown() async {
        scheduleTask?.cancel()
        backupTask?.cancel()
        for job in scans.values {
            job.session.cancel()
        }
        for job in groups.values {
            job.task?.cancel()
        }
        for wake in wakes.values {
            wake.cancel()
        }
        for task in frameTasks.values {
            task.cancel()
        }
        for task in mediaTasks.values {
            task.cancel()
        }
        for task in compareTasks.values {
            task.cancel()
        }
        youTubeTask?.cancel()
        youTubeWake?.cancel()
        youTubeVisit?.visit.stop()
        for store in stores.values {
            await store.close()
        }
        stores.removeAll()
    }

    func groupAll() async {
        guard xaiKey != nil, let catalog = try? AppDataStore.loadCatalog(root: dataRoot) else { return }
        for entry in catalog.libraries {
            beginGrouping(entry.database)
        }
    }

    func snapshotAll() {
        guard let catalog = try? AppDataStore.loadCatalog(root: dataRoot) else { return }
        for entry in catalog.libraries {
            beginFrames(entry.database)
        }
    }

    func readMediaAll() async {
        guard MediaProbe.executable() != nil,
              let catalog = try? AppDataStore.loadCatalog(root: dataRoot) else { return }
        for entry in catalog.libraries {
            try? await libraryStore(entry.database).forgetUnreadableMedia()
            beginMedia(entry.database)
        }
    }

    func rescanOnSchedule(every interval: TimeInterval) {
        scheduleTask?.cancel()
        // Looks more often than it scans, so a rescan by hand or a restart moves the next one.
        let pause = min(interval, 60)
        scheduleTask = Task {
            while !Task.isCancelled {
                await self.rescanDueLibraries(every: interval)
                try? await Task.sleep(for: .seconds(pause))
            }
        }
    }

    func backUpOnSchedule() {
        backupTask?.cancel()
        backupsStarted = Date()
        backupTask = Task {
            while !Task.isCancelled {
                await self.backUpDueLibraries()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func backUpDueLibraries() async {
        guard let catalog = try? AppDataStore.loadCatalog(root: dataRoot) else { return }
        for entry in catalog.libraries {
            guard !Task.isCancelled else { return }
            let backup = LibraryBackup(root: dataRoot, database: entry.database)
            guard LibraryBackup.isDue(
                copies: backup.dates(.daily), lastAttempt: backupAttempts[entry.database], now: Date()
            ) else { continue }
            let started = Date()
            backupAttempts[entry.database] = started
            do {
                // Any upgrade happens first, with its own copy.
                _ = try libraryStore(entry.database)
                // A large database takes a while, and the apps are answered meanwhile.
                _ = try await Task.detached(priority: .utility) { try backup.make(.daily) }.value
                backupSuccesses[entry.database] = Date()
                backupFailures[entry.database] = nil
            } catch {
                backupFailures[entry.database] = (started, error.localizedDescription)
                IndexLog.error(
                    category: "backup",
                    "The daily copy of \(entry.archivePath) failed. Older copies were kept. \(error.localizedDescription)"
                )
            }
        }
    }

    private func backupReport(_ database: String, now: Date = Date()) -> LibraryStats.Backup {
        // A date in the future comes from a clock that was wrong.
        let lastCopy = LibraryBackup(root: dataRoot, database: database).dates(.daily).first { $0 <= now }
        let failure = backupFailures[database]
        return LibraryStats.Backup(
            lastCopy: lastCopy,
            failedAt: failure?.at,
            failure: failure?.reason,
            overdue: LibraryBackup.isOverdue(
                lastCopy: lastCopy, lastSuccess: backupSuccesses[database], running: backupsStarted, now: now
            )
        )
    }

    /// The upgrade goes ahead without a copy when there is no room for one, so a full disk can't stop the library.
    private func backUpBeforeUpgrade(_ database: String, path: String) {
        guard !upgradeCopies.contains(database) else { return }
        do {
            guard try SQLiteConnection.libraryNeedsUpgrade(path: path) else { return }
            upgradeCopies.insert(database)
            try LibraryBackup(root: dataRoot, database: database).make(.beforeUpgrade)
        } catch {
            IndexLog.error(
                category: "backup",
                "The copy before upgrading \(database) failed. Older copies were kept. \(error.localizedDescription)"
            )
        }
    }

    private func rescanDueLibraries(every interval: TimeInterval) async {
        guard let catalog = try? AppDataStore.loadCatalog(root: dataRoot) else { return }
        for entry in catalog.libraries {
            do {
                let store = try libraryStore(entry.database)
                let finished = try await store.scanInfo().finishedAt
                guard !Task.isCancelled else { return }
                guard RescanSchedule.isDue(
                    lastStart: scanStarts[entry.database], lastFinish: finished, interval: interval, now: Date()
                ) else { continue }
                // Nobody is there to agree to removals, so many missing videos stay, as they do without an answer.
                beginScan(
                    entry.database, archivePath: entry.archivePath, store: store,
                    confirmedRemovals: 0, scheduled: true
                )
            } catch {
                IndexLog.error(category: "rescan", "The scheduled rescan didn't start. \(error.localizedDescription)")
            }
        }
    }

    func handle(method: String, path: String, query: [String: String], headers: [String: String], body: Data) async -> IndexHTTPResult {
        if method == "GET", path == "/v1/health" {
            return .json(IndexAck(ok: true))
        }
        let parts = path.split(separator: "/").map(String.init)
        if (method == "GET" || method == "HEAD"), parts.count == 3, parts[0] == "v1", parts[1] == "media" {
            return await serveTicket(parts[2], method: method, headers: headers)
        }
        guard authorized(headers) else {
            return .failure("The index server refused the token.", status: 401)
        }
        guard parts.first == "v1" else {
            return .failure("That index request is not available.", status: 404)
        }
        if parts.count == 2, parts[1] == "catalog", method == "GET" {
            let catalog = (try? AppDataStore.loadCatalog(root: dataRoot)) ?? AppDataCatalog(version: 1, libraries: [])
            return .json(catalog)
        }
        if parts.count == 2, parts[1] == "libraries", method == "POST" {
            return await createLibrary(body)
        }
        guard parts.count >= 4, parts[1] == "libraries" else {
            return .failure("That index request is not available.", status: 404)
        }
        let database = parts[2]
        return await route(
            method: method,
            database: database,
            head: parts[3],
            rest: Array(parts.dropFirst(4)),
            query: query,
            headers: headers,
            body: body
        )
    }

    private func route(
        method: String,
        database: String,
        head: String,
        rest: [String],
        query: [String: String],
        headers: [String: String],
        body: Data
    ) async -> IndexHTTPResult {
        switch (method, head, rest) {
        case ("GET", "info", []):
            return await catching { try await self.libraryInfo(database) }
        case ("GET", "videos", []):
            return await catching { try await self.list(database, query: query) }
        case ("GET", "videos", let rest) where rest.count == 1:
            return await catching { try await self.detail(database, id: rest[0]) }
        case ("PUT", "videos", let rest) where rest.count == 2 && rest[1] == "watch":
            return await catching { try await self.setWatch(database, id: rest[0], body: body) }
        case ("PUT", "videos", let rest) where rest.count == 2 && rest[1] == "favorite":
            return await catching { try await self.setFavorite(database, id: rest[0], body: body) }
        case ("POST", "videos", let rest) where rest.count == 2 && rest[1] == "view":
            return await catching { try await self.recordView(database, id: rest[0], body: body) }
        case ("POST", "videos", let rest) where rest.count == 2 && rest[1] == "ticket":
            return await issueTicket(database, id: rest[0])
        case ("GET", "videos", let rest) where rest.count == 2 && rest[1] == "thumbnail":
            return await thumbnail(database, id: rest[0], method: method, headers: headers)
        case ("HEAD", "videos", let rest) where rest.count == 2 && rest[1] == "thumbnail":
            return await thumbnail(database, id: rest[0], method: method, headers: headers)
        case ("PUT", "videos", let rest) where rest.count == 2 && rest[1] == "thumbnail":
            return await catching { try await self.saveThumbnail(database, id: rest[0], body: body) }
        case ("POST", "videos", let rest) where rest.count == 3 && rest[1] == "thumbnail" && rest[2] == "miss":
            return await catching { try await self.missThumbnail(database, id: rest[0]) }
        case ("PUT", "watch", []):
            return await catching { try await self.setWatchPath(database, body: body) }
        case ("GET", "video-id", []):
            return await catching { try await self.videoID(database, path: query["path"] ?? "") }
        case ("GET", "stats", []):
            return await catching { try await self.stats(database) }
        case ("GET", "duplicates", []):
            return await catching { try await self.duplicates(database) }
        case ("PUT", "duplicates", ["marks"]):
            return await catching { try await self.markDuplicates(database, body: body) }
        case ("PUT", "duplicates", ["different"]):
            return await catching { try await self.dismissDuplicates(database, body: body) }
        case ("GET", "duplicates", ["files"]):
            return await catching { try await self.duplicateFiles(database) }
        case ("PUT", "duplicates", ["folder"]):
            return await catching { try await self.setArchiveFolder(database, body: body) }
        case ("GET", "youtube", []):
            return await catching { try self.youTubeStatus(database) }
        case ("POST", "youtube", ["start"]):
            return await catching { try self.startYouTube(database) }
        case ("POST", "youtube", ["stop"]):
            return await catching { try self.pauseYouTube(database) }
        case ("POST", "youtube", ["first"]):
            return await catching { try self.putFirst(database, body: body) }
        // Mac apps from before the server asked YouTube itself still look for work here. An empty list keeps
        // them from asking too. What such an app is still sending is saved below.
        case ("GET", "availability", ["queue"]), ("GET", "tags", ["queue"]), ("POST", "tags", ["targets"]),
             ("GET", "comments", ["queue"]), ("POST", "comments", ["targets"]), ("POST", "thumbnails", ["targets"]):
            return .json([TagFetchTarget]())
        case ("GET", "thumbnails", ["queue"]):
            return .json(ThumbnailFetchQueue(pending: [], ready: []))
        case ("PUT", "availability", []):
            return await catching { try await self.saveAvailability(database, body: body) }
        case ("GET", "count", []):
            return await catching { try await self.count(database) }
        case ("GET", "favorite-count", []):
            return await catching { try await self.favoriteCount(database) }
        case ("GET", "recent-count", []):
            return await catching { try await self.recentCount(database) }
        case ("POST", "tags", ["refresh"]):
            // Older apps ask for this. The rescan has already done it.
            return await catching { IndexAck(ok: true) }
        case ("GET", "collections", []):
            return await catching { try await self.collections(database) }
        case ("GET", "comments", []):
            return await catching { try await self.comments(database, youtubeID: query["youtubeId"] ?? "") }
        case ("PUT", "comments", []):
            return await catching { try await self.saveComments(database, body: body) }
        case ("GET", "comments", ["archived"]):
            return await catching { try await self.archivedComments(database) }
        case ("POST", "comments", ["discard-empty"]):
            return await catching { try await self.discardEmpty(database) }
        case ("GET", "tags", ["exists"]):
            return await catching { try await self.tagExists(database, videoID: query["videoId"] ?? "") }
        case ("PUT", "tags", []):
            return await catching { try await self.saveTags(database, body: body) }
        case ("GET", "thumbnails", ["frames"]):
            return await catching { try await self.frameStatus(database, after: query["after"].flatMap(Double.init) ?? 0) }
        case ("POST", "group", []):
            return await startGrouping(database)
        case ("POST", "group", ["stop"]):
            // Mac apps also send this before a rescan, so it can't be the pause.
            return await stopGrouping(database)
        case ("POST", "group", ["pause"]):
            return await pauseGrouping(database)
        case ("POST", "group", ["resume"]):
            return await resumeGrouping(database)
        case ("GET", "group", []):
            return await groupStatus(database)
        case ("POST", "rescan", []):
            return await startRescan(database, body: body)
        case ("PUT", "rescan", ["settings"]):
            // An older app can still change whether rescans look in subfolders. They always do.
            return .json(IndexAck(ok: true))
        case ("POST", "rescan", ["stop"]):
            return await stopRescan(database)
        case ("GET", "rescan", []):
            return await scanStatus(database)
        default:
            return .failure("That index request is not available.", status: 404)
        }
    }

    private func catching<T: Encodable>(_ body: () async throws -> T) async -> IndexHTTPResult {
        do {
            return .json(try await body())
        } catch let error as StoreError {
            let status = error.message == "That video is not in the index." || error.message == "That library is not on this server." ? 404 : 400
            return .failure(error.message, status: status)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    private func libraryInfo(_ database: String) async throws -> IndexLibraryInfo {
        let store = try libraryStore(database)
        let record = try catalogEntry(database)
        return IndexLibraryInfo(
            archivePath: record.archivePath,
            database: record.database,
            playbackURL: record.playbackURL,
            revision: try await store.indexRevision(),
            scan: try await store.scanInfo(),
            keyConfigured: xaiKey != nil
        )
    }

    private func list(_ database: String, query: [String: String]) async throws -> IndexListPage {
        let store = try libraryStore(database)
        let scope = SearchScope(rawValue: query["scope"] ?? "") ?? .all
        let watch = WatchFilter(rawValue: query["watch"] ?? "") ?? .all
        let favorites = query["favorites"] == "1" || query["favorites"] == "true"
        let recent = query["recent"] == "1" || query["recent"] == "true"
        let collection = query["collection"].flatMap { $0.isEmpty ? nil : $0 }
        let rows = try await store.list(
            matching: query["q"] ?? "",
            scope: scope,
            watch: watch,
            collection: collection,
            favoritesOnly: favorites,
            recentOnly: recent
        )
        return IndexListPage(rows: rows.map(IndexListRow.init))
    }

    private func detail(_ database: String, id raw: String) async throws -> VideoDetail {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        let store = try libraryStore(database)
        guard let detail = try await store.detail(id: id) else {
            throw StoreError(message: "That video is not in the index.")
        }
        return detail
    }

    private func setWatch(_ database: String, id raw: String, body: Data) async throws -> IndexAck {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        let request = try decode(IndexWatchBody.self, from: body)
        guard let status = WatchStatus(rawValue: request.status) else {
            throw StoreError(message: "That watch state is not valid.")
        }
        let store = try libraryStore(database)
        let stored = try await store.setWatch(
            videoID: id,
            progress: WatchProgress(status: status, position: request.position, updatedAt: request.updatedAt),
            age: request.age
        )
        return IndexAck(ok: true, watch: stored)
    }

    private func setFavorite(_ database: String, id raw: String, body: Data) async throws -> IndexAck {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        let request = try decode(IndexFavoriteBody.self, from: body)
        let store = try libraryStore(database)
        try await store.setFavorite(videoID: id, isFavorite: request.isFavorite)
        return IndexAck(ok: true)
    }

    private func recordView(_ database: String, id raw: String, body: Data) async throws -> IndexAck {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        let request = try decode(IndexViewBody.self, from: body)
        let store = try libraryStore(database)
        try await store.recordView(videoID: id, at: request.viewedAt)
        return IndexAck(ok: true)
    }

    private func setWatchPath(_ database: String, body: Data) async throws -> IndexUpdated {
        let request = try decode(IndexPathWatchBody.self, from: body)
        guard let status = WatchStatus(rawValue: request.status) else {
            throw StoreError(message: "That watch state is not valid.")
        }
        let store = try libraryStore(database)
        let stored = try await store.setWatch(
            path: request.path,
            progress: WatchProgress(status: status, position: request.position, updatedAt: request.updatedAt),
            age: request.age
        )
        return IndexUpdated(updated: stored != nil, watch: stored)
    }

    private func videoID(_ database: String, path: String) async throws -> IndexVideoID {
        let store = try libraryStore(database)
        return IndexVideoID(id: try await store.videoID(forPath: path))
    }

    private func count(_ database: String) async throws -> IndexCount {
        IndexCount(count: try await libraryStore(database).count())
    }

    private func favoriteCount(_ database: String) async throws -> IndexCount {
        IndexCount(count: try await libraryStore(database).favoriteCount())
    }

    private func recentCount(_ database: String) async throws -> IndexCount {
        IndexCount(count: try await libraryStore(database).recentCount())
    }

    private func collections(_ database: String) async throws -> [VideoCollection] {
        try await libraryStore(database).subjectCollections()
    }

    private func comments(_ database: String, youtubeID: String) async throws -> IndexCommentPage {
        let comments = try await libraryStore(database).comments(for: youtubeID)
        return IndexCommentPage(fetched: comments != nil, comments: comments ?? [])
    }

    private func saveComments(_ database: String, body: Data) async throws -> IndexAck {
        let request = try decode(IndexCommentSave.self, from: body)
        try await libraryStore(database).saveComments(
            youtubeID: request.youtubeID,
            title: request.title,
            channel: request.channel,
            webpageURL: request.webpageURL,
            comments: request.comments
        )
        return IndexAck(ok: true)
    }

    private func archivedComments(_ database: String) async throws -> [CommentArchiveEntry] {
        try await libraryStore(database).archivedComments()
    }

    private func discardEmpty(_ database: String) async throws -> IndexRemoved {
        IndexRemoved(removed: try await libraryStore(database).discardEmptyCommentFetches())
    }

    private func tagExists(_ database: String, videoID raw: String) async throws -> IndexExists {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        return IndexExists(exists: try await libraryStore(database).tagFetchExists(videoID: id))
    }

    private func saveTags(_ database: String, body: Data) async throws -> IndexAck {
        let request = try decode(IndexTagSave.self, from: body)
        try await libraryStore(database).saveFetchedTags(videoID: request.videoID, tags: request.tags)
        beginGrouping(database)
        return IndexAck(ok: true)
    }

    /// Writes the image under the server data folder. The archive is often read-only, and the client does not choose the path.
    private func saveThumbnail(_ database: String, id raw: String, body: Data) async throws -> IndexThumbnailSave {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        return IndexThumbnailSave(thumbnailPath: try await storeThumbnail(database, id: id, image: body))
    }

    private func storeThumbnail(_ database: String, id: Int64, image body: Data) async throws -> String {
        let record = try catalogEntry(database)
        let store = try libraryStore(database)
        guard let detail = try await store.detail(id: id) else {
            throw StoreError(message: "That video is not in the index.")
        }
        if let sidecar = ThumbnailFile.sidecar(beside: detail.path),
           Self.file(sidecar, isInside: record.archivePath) != nil {
            try await store.assignFetchedThumbnail(videoID: id, path: sidecar)
            return sidecar
        }
        guard let ext = ThumbnailFile.imageExtension(for: body) else {
            throw StoreError(message: "That thumbnail is not a JPEG, PNG, or WebP.")
        }
        let directory = try thumbnailDirectory(database)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(id).\(ext)")
        let temporary = directory.appendingPathComponent("\(id).\(ext).part")
        do {
            try body.write(to: temporary, options: .atomic)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileReplacement.replace(destination, with: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw StoreError(message: "The thumbnail could not be stored.")
        }
        for other in ThumbnailFile.extensions where other != ext {
            let stale = directory.appendingPathComponent("\(id).\(other)")
            if FileManager.default.fileExists(atPath: stale.path) {
                try? FileManager.default.removeItem(at: stale)
            }
        }
        let stored = LibraryPath.normalize(destination.path)
        guard Self.file(stored, isInside: thumbnailRoot()) != nil else {
            try? FileManager.default.removeItem(at: destination)
            throw StoreError(message: "The thumbnail could not be stored.")
        }
        try await store.assignFetchedThumbnail(videoID: id, path: stored)
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(FrameSnapshot.fileName(videoID: id)))
        return stored
    }

    private func missThumbnail(_ database: String, id raw: String) async throws -> IndexUpdated {
        guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
        let updated = try await libraryStore(database).recordThumbnailMiss(videoID: id)
        beginFrames(database)
        return IndexUpdated(updated: updated)
    }

    private func beginFrames(_ database: String) {
        frameRequests.insert(database)
        guard frameTasks[database] == nil, let executable = FrameSnapshot.executable() else { return }
        frameCompleted[database] = 0
        frameNotes[database] = nil
        frameTasks[database] = Task { await self.runFrames(database, executable: executable) }
    }

    /// The total is what is done plus what is left, so a video whose download just failed joins the run in progress.
    private func frameStatus(_ database: String, after: Double) async throws -> FrameSnapshotStatus {
        let store = try libraryStore(database)
        // The queue is read first. A frame saved between the two reads is then in `ready` instead of missing from both.
        let queue = try await store.frameSnapshotQueue()
        let frames = try await store.frameSnapshots(after: after)
        let soundOnly = try await store.soundOnlyVideos()
        let failures = frameFailures[database] ?? []
        let failed = queue.count { failures.contains($0.id) }
        let pending = queue.count - failed
        let completed = frameCompleted[database] ?? 0
        var note = frameNotes[database]
        if pending > 0, FrameSnapshot.executable() == nil {
            note = "Install ffmpeg on the index server to make thumbnails from video files."
        }
        return FrameSnapshotStatus(
            running: frameTasks[database] != nil && pending > 0,
            completed: completed,
            total: completed + pending,
            made: frames.made,
            failed: failed,
            note: note,
            ready: frames.ready,
            newest: frames.newest,
            soundOnly: soundOnly
        )
    }

    /// One video at a time. A request that arrives while this runs is picked up by the next pass.
    private func runFrames(_ database: String, executable: URL) async {
        defer { frameTasks[database] = nil }
        while !Task.isCancelled, frameRequests.remove(database) != nil {
            guard let store = try? libraryStore(database),
                  let queue = try? await store.frameSnapshotQueue() else { return }
            for target in queue where frameFailures[database]?.contains(target.id) != true {
                if Task.isCancelled { return }
                let image = await FrameSnapshot.image(
                    executable: executable,
                    videoPath: target.path,
                    duration: target.duration
                )
                if Task.isCancelled { return }
                guard let image else {
                    if await isSoundOnly(target.id, store: store) {
                        frameCompleted[database, default: 0] += 1
                        continue
                    }
                    if Task.isCancelled { return }
                    frameFailures[database, default: []].insert(target.id)
                    frameCompleted[database, default: 0] += 1
                    IndexLog.error(category: "thumbnails", "No frame could be read from video \(target.id).")
                    continue
                }
                do {
                    try await saveFrame(image, database: database, store: store, videoID: target.id)
                    frameCompleted[database, default: 0] += 1
                } catch {
                    IndexLog.error(category: "thumbnails", "A frame was not saved. \(error.localizedDescription)")
                    frameNotes[database] = "The server could not save a thumbnail. \(error.localizedDescription)"
                    return
                }
            }
        }
    }

    /// Asked when no frame came out of a file, because its codecs may not have been read yet.
    private func isSoundOnly(_ id: Int64, store: LibraryStore) async -> Bool {
        if let executable = MediaProbe.executable(),
           let target = try? await store.mediaProbeQueue().first(where: { $0.id == id }),
           case .info(let info) = await MediaProbe.read(executable: executable, path: target.path) {
            try? await store.saveMediaInfo(info, for: target)
        }
        return (try? await store.soundOnlyVideos().contains(id)) ?? false
    }

    private func saveFrame(_ image: Data, database: String, store: LibraryStore, videoID: Int64) async throws {
        let directory = try thumbnailDirectory(database)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(FrameSnapshot.fileName(videoID: videoID))
        try image.write(to: destination, options: .atomic)
        let assigned = try await store.assignFrameSnapshot(
            videoID: videoID,
            path: LibraryPath.normalize(destination.path)
        )
        if !assigned {
            try? FileManager.default.removeItem(at: destination)
        }
    }

    private func beginMedia(_ database: String) {
        mediaRequests.insert(database)
        guard mediaTasks[database] == nil, let executable = MediaProbe.executable() else { return }
        mediaTasks[database] = Task { await self.runMedia(database, executable: executable) }
    }

    /// One file at a time. A request that arrives while this runs is picked up by the next pass.
    private func runMedia(_ database: String, executable: URL) async {
        defer { mediaTasks[database] = nil }
        while !Task.isCancelled, mediaRequests.remove(database) != nil {
            guard let store = try? libraryStore(database),
                  let queue = try? await store.mediaProbeQueue() else { return }
            for target in queue {
                if Task.isCancelled { return }
                let outcome = await MediaProbe.read(executable: executable, path: target.path)
                if Task.isCancelled { return }
                do {
                    switch outcome {
                    case .info(let info):
                        try await store.saveMediaInfo(info, for: target)
                    case .unreadable:
                        try await store.saveMediaInfo(nil, for: target)
                        IndexLog.error(category: "media", "Video \(target.id) could not be read.")
                    case .retry:
                        continue
                    }
                } catch {
                    IndexLog.error(category: "media", "Codecs were not saved. \(error.localizedDescription)")
                    return
                }
            }
        }
        compareFailures[database] = nil
        beginComparing(database)
    }

    private func beginComparing(_ database: String) {
        guard compareTasks[database] == nil, let ffmpeg = FrameSnapshot.executable() else { return }
        compareTasks[database] = Task { await self.runComparing(database, ffmpeg: ffmpeg) }
    }

    /// Records the picture and sound of videos that may be duplicates, one at a time. The queue is read again
    /// after each one, because a rescan or the user can change it.
    private func runComparing(_ database: String, ffmpeg: URL) async {
        defer { compareTasks[database] = nil }
        while !Task.isCancelled {
            guard let store = try? libraryStore(database),
                  let queue = try? await store.contentPrintQueue(),
                  let copy = queue.first(where: { compareFailures[database]?.contains($0.id) != true }) else { return }
            let print = await ContentPrint.read(ffmpeg: ffmpeg, path: copy.path, duration: copy.duration)
            if Task.isCancelled { return }
            guard let print else {
                compareFailures[database, default: []].insert(copy.id)
                IndexLog.error(category: "duplicates", "Video \(copy.id) could not be compared.")
                continue
            }
            do {
                try await store.saveContentPrint(print, for: copy)
            } catch {
                compareFailures[database, default: []].insert(copy.id)
                IndexLog.error(category: "duplicates", "A comparison was not saved. \(error.localizedDescription)")
            }
        }
    }

    // MARK: Pauses

    private func pauseURL(_ database: String) -> URL {
        dataRoot.appendingPathComponent("paused-\(database).json")
    }

    private func currentPauses(_ database: String) -> WorkPauses {
        if let known = pauses[database] { return known }
        let saved = WorkPauses.load(from: pauseURL(database))
        pauses[database] = saved
        return saved
    }

    /// Nil when the work is not paused.
    private func pauseEnd(_ work: WorkPauses.Work, _ database: String) -> Date? {
        currentPauses(database).end(of: work)
    }

    /// Throws when the change can't be saved, because a restart would then undo it.
    private func changePauses(_ database: String, _ change: (inout WorkPauses) -> Void) throws {
        var changed = currentPauses(database)
        change(&changed)
        guard changed != currentPauses(database) else { return }
        try changed.write(to: pauseURL(database))
        pauses[database] = changed
    }

    // MARK: YouTube

    /// Call this after anything that can leave something to ask YouTube. Does nothing while YouTube is not answering.
    func beginYouTube() {
        guard let tool = youTubeTool else { return }
        if let until = youTubeWaitsUntil, until > Date() { return }
        youTubeWaitsUntil = nil
        youTubeRequested = true
        guard youTubeTask == nil else { return }
        youTubeWake?.cancel()
        youTubeTask = Task { await self.runYouTube(tool) }
    }

    /// One video at a time for the whole server. The list is read again before each one, because a rescan,
    /// a pause, or a video someone opened can change it.
    private func runYouTube(_ tool: YouTubeTool) async {
        for database in youTube.keys { youTube[database]?.completed = 0 }
        youTubePostponed = [:]
        while !Task.isCancelled, youTubeRequested {
            youTubeRequested = false
            while !Task.isCancelled, youTubeWaitsUntil == nil, let next = await nextYouTubeJob() {
                let rest = tool.spacing - Date().timeIntervalSince(youTubeLastVisit)
                if rest > 0, rest <= tool.spacing {
                    try? await Task.sleep(for: .seconds(rest))
                    continue
                }
                if Date().timeIntervalSince(youTubeToolUpdate) >= BackgroundRetryList.day {
                    youTubeToolUpdate = Date()
                    await tool.update()
                    continue
                }
                await visitYouTube(next.job, database: next.database, tool: tool)
            }
        }
        youTubeTask = nil
        guard !Task.isCancelled else { return }
        for database in youTube.keys { finishYouTubeRun(database) }
        await scheduleYouTubeWake()
        // A request can arrive while the time of the next one is worked out.
        if youTubeRequested { beginYouTube() }
    }

    private func nextYouTubeJob() async -> (database: String, job: YouTubeJob)? {
        guard let catalog = try? AppDataStore.loadCatalog(root: dataRoot) else { return nil }
        let databases = catalog.libraries.map(\.database).filter {
            // A rescan can remove or rename the video that is being asked about. It starts this again when it ends.
            pauseEnd(.youTube, $0) == nil && scans[$0]?.running != true
        }
        var next: (database: String, job: YouTubeJob)?
        for database in databases {
            guard let store = try? libraryStore(database) else { continue }
            var retries = youTubeRetries(database)
            guard let work = try? await store.youTubeJobs(retries: retries),
                  pauseEnd(.youTube, database) == nil else { continue }
            if !work.settled.isEmpty {
                for key in work.settled { retries.clear(key) }
                retries.write(to: youTubeRetryURL(database))
            }
            var status = youTube[database] ?? YouTubeStatus()
            status.running = !work.jobs.isEmpty
            status.total = status.completed + work.jobs.count
            if status.running {
                status.note = nil
                status.needsAttention = false
            }
            let hasEnded = youTube[database]?.running == true && !status.running
            youTube[database] = status
            // The checks below can take a while. Without this, the apps would see a run that ended without a note.
            if hasEnded { finishYouTubeRun(database) }
            let first = work.jobs.first { $0.youtubeID == youTubePriority[database] }
            if first == nil { youTubePriority[database] = nil }
            if next == nil || first != nil, let job = first ?? work.jobs.first {
                next = (database, job)
            }
        }
        if let next { return next }
        for database in databases {
            if let check = await nextCheck(database), check.at <= Date() { return (database, check.job) }
        }
        return nil
    }

    private func nextCheck(_ database: String) async -> (job: YouTubeJob, at: Date)? {
        guard let store = try? libraryStore(database),
              let check = try? await store.nextAvailabilityCheck(waiting: youTubeCheckRetries) else { return nil }
        // A check without an answer leaves no trace in the library, and still counts for the pace.
        let early = youTubeLastCheck.addingTimeInterval(5 * 60)
        return (check.job, max(check.at, early))
    }

    private func visitYouTube(_ job: YouTubeJob, database: String, tool: YouTubeTool) async {
        guard pauseEnd(.youTube, database) == nil else { return }
        let visit = YouTubeVisit()
        youTubeVisit = (database, visit)
        if !job.isCheck { youTube[database]?.current = job.youtubeID }
        let answer = await tool.ask(job, visit: visit)
        youTubeVisit = nil
        youTube[database]?.current = nil
        youTubeLastVisit = Date()
        if job.isCheck { youTubeLastCheck = Date() }
        // The server is closing, or someone paused the downloads.
        if Task.isCancelled || visit.wasStopped { return }

        let isAnswered = answer.result != .none && !answer.blocked
        if isAnswered { youTubeUnanswered.answered() } else { youTubeUnanswered.unanswered(job.key) }
        if !isAnswered, !job.isCheck { youTubePostponed[database, default: 0] += 1 }
        do {
            let thumbnails = try await saveAnswer(answer, to: job, database: database)
            if !job.isCheck, var status = youTube[database] {
                status.completed += 1
                status.finished.append(
                    .init(youtubeID: job.youtubeID, at: Date().timeIntervalSince1970, thumbnails: thumbnails)
                )
                status.finished = status.finished.suffix(50)
                youTube[database] = status
            }
        } catch {
            // The next try is a day away, so a full disk does not turn into the same question every few seconds.
            IndexLog.error(category: "youtube", "An answer was not saved. \(error.localizedDescription)")
            parkYouTube(job, database: database, interval: BackgroundRetryList.day)
        }
        if youTubeUnanswered.shouldStop {
            youTubeUnanswered = UnansweredRun()
            youTubeWaitsUntil = Date().addingTimeInterval(60 * 60)
        }
    }

    /// Stores what arrived and decides when to ask again. Returns the new thumbnails.
    private func saveAnswer(_ answer: YouTubeAnswer, to job: YouTubeJob, database: String) async throws -> [ThumbnailReady] {
        let store = try libraryStore(database)
        // A rescan can have removed the video in the meantime.
        let ids = try await store.videoIDs()
        let tagRows = job.tagRows.filter(ids.contains)
        let thumbnailRows = job.thumbnailRows.filter(ids.contains)
        var comments = job.comments
        if !job.youtubeID.isEmpty {
            let isHere = try await !store.commentTargets(youtubeIDs: [job.youtubeID]).isEmpty
            if !isHere { comments = nil }
            if isHere, let gone = answer.gone {
                try await store.saveAvailability(youtubeID: job.youtubeID, gone: gone)
            }
        }

        var saved: [ThumbnailReady] = []
        switch answer.result {
        case .video(let tags, let found, let image)
            where answer.gone != true || !tags.isEmpty || !found.isEmpty || image != nil:
            // During a block yt-dlp still finishes, with parts missing. Saving those as empty would lose them.
            if !tags.isEmpty || !answer.blocked {
                for id in tagRows { try await store.saveFetchedTags(videoID: id, tags: tags) }
            }
            if let comments, !found.isEmpty || !answer.blocked {
                try await store.saveComments(
                    youtubeID: comments.youtubeID,
                    title: comments.title,
                    channel: comments.channel,
                    webpageURL: comments.webpageURL,
                    comments: found
                )
            }
            for id in thumbnailRows {
                if let image {
                    let path = try await storeThumbnail(database, id: id, image: image)
                    saved.append(ThumbnailReady(id: id, thumbnailPath: path))
                } else if !answer.blocked {
                    _ = try await store.recordThumbnailMiss(videoID: id)
                }
            }
            if answer.blocked {
                parkYouTube(job, database: database, interval: BackgroundRetryList.day)
            } else {
                clearYouTubeRetry(job, database: database)
            }
        case .video, .unavailable:
            // Empty rows let grouping use the title and the server take a frame. They never replace something
            // that was saved while the video was still there.
            for id in tagRows where try await !store.tagFetchExists(videoID: id) {
                try await store.saveFetchedTags(videoID: id, tags: [])
            }
            if let comments, try await store.comments(for: comments.youtubeID) == nil {
                try await store.saveComments(
                    youtubeID: comments.youtubeID,
                    title: comments.title,
                    channel: comments.channel,
                    webpageURL: comments.webpageURL,
                    comments: []
                )
            }
            for id in thumbnailRows { _ = try await store.recordThumbnailMiss(videoID: id) }
            if answer.gone == true {
                clearYouTubeRetry(job, database: database)
            } else {
                parkYouTube(job, database: database, interval: BackgroundRetryList.week)
            }
        case .none:
            parkYouTube(job, database: database, interval: BackgroundRetryList.day)
        }
        if job.isCheck, answer.gone == nil { youTubeCheckRetries.park(job.key) }
        if !tagRows.isEmpty { beginGrouping(database) }
        if !thumbnailRows.isEmpty { beginFrames(database) }
        return saved
    }

    private func finishYouTubeRun(_ database: String) {
        guard var status = youTube[database] else { return }
        status.current = nil
        status.running = false
        if pauseEnd(.youTube, database) != nil {
            // `youTubeStatus` says so for as long as the pause lasts.
            status.note = nil
            status.needsAttention = false
        } else if youTubeWaitsUntil != nil {
            status.note = "YouTube stopped answering. The server tries again in an hour."
            status.needsAttention = true
        } else if status.completed > 0 {
            let postponed = youTubePostponed[database] ?? 0
            status.note = postponed == 0 ? "Tags, comments, and thumbnails saved."
                : "YouTube gave no answer for \(postponed) \(postponed == 1 ? "video" : "videos"). The server asks again in a day."
            status.needsAttention = false
        } else if status.needsAttention {
            status.note = nil
            status.needsAttention = false
        }
        youTube[database] = status
    }

    /// Wakes when YouTube may answer again, a video is due again, a check is due, or a pause ends.
    private func scheduleYouTubeWake() async {
        youTubeWake?.cancel()
        var wake = youTubeWaitsUntil
        var resume: Date?
        if wake == nil, let catalog = try? AppDataStore.loadCatalog(root: dataRoot) {
            for entry in catalog.libraries {
                if let end = pauseEnd(.youTube, entry.database) {
                    resume = min(resume ?? end, end)
                    continue
                }
                let retry = youTubeRetries(entry.database).waitSeconds().map { Date().addingTimeInterval($0) }
                let check = await nextCheck(entry.database)?.at
                wake = ([wake, retry, check] as [Date?]).compactMap { $0 }.min()
            }
        }
        guard youTubeTask == nil else { return }
        // At least a minute, so a wake that finds nothing to do can't repeat without a rest. A pause ends only once.
        let waits = [wake.map { max($0.timeIntervalSinceNow, 60) }, resume.map { max($0.timeIntervalSinceNow, 1) }]
        guard let wait = waits.compactMap({ $0 }).min() else { return }
        youTubeWake?.cancel()
        youTubeWake = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self.beginYouTube()
        }
    }

    private func youTubeStatus(_ database: String) throws -> YouTubeStatus {
        _ = try libraryStore(database)
        var status = youTube[database] ?? YouTubeStatus()
        if youTubeTool == nil {
            status.note = "Install yt-dlp on the index server to fetch tags, comments, and thumbnails from YouTube."
            status.needsAttention = true
        } else if let end = pauseEnd(.youTube, database)?.timeIntervalSince1970 {
            status.running = false
            status.pausedUntil = end
            status.note = PauseNote.youTube(until: end)
            status.needsAttention = true
        }
        return status
    }

    /// Ends a pause early, and does not wait until YouTube may answer again.
    private func startYouTube(_ database: String) throws -> YouTubeStatus {
        _ = try libraryStore(database)
        try changePauses(database) { $0.resume(.youTube) }
        youTubeWaitsUntil = nil
        youTube[database]?.note = nil
        beginYouTube()
        return try youTubeStatus(database)
    }

    private func pauseYouTube(_ database: String) throws -> YouTubeStatus {
        _ = try libraryStore(database)
        try changePauses(database) { $0.pause(.youTube) }
        if youTubeVisit?.database == database { youTubeVisit?.visit.stop() }
        youTube[database, default: YouTubeStatus()].running = false
        finishYouTubeRun(database)
        // A run that is still going does this when it ends.
        if youTubeTask == nil { Task { await self.scheduleYouTubeWake() } }
        return try youTubeStatus(database)
    }

    private func putFirst(_ database: String, body: Data) throws -> YouTubeStatus {
        let request = try decode(IndexYouTubeID.self, from: body)
        youTubePriority[database] = request.youtubeID
        beginYouTube()
        return try youTubeStatus(database)
    }

    private func youTubeRetryURL(_ database: String) -> URL {
        dataRoot.appendingPathComponent("youtube-retry-\(database).json")
    }

    private func youTubeRetries(_ database: String) -> BackgroundRetryList {
        BackgroundRetryList.load(from: youTubeRetryURL(database))
    }

    private func parkYouTube(_ job: YouTubeJob, database: String, interval: TimeInterval) {
        // A check waits in its own list. In this one it would turn into a question about everything.
        guard !job.isCheck else { return }
        var retries = youTubeRetries(database)
        retries.park(job.key, interval: interval)
        retries.write(to: youTubeRetryURL(database))
    }

    private func clearYouTubeRetry(_ job: YouTubeJob, database: String) {
        var retries = youTubeRetries(database)
        guard retries.nextRetryByKey[job.key] != nil else { return }
        retries.clear(job.key)
        retries.write(to: youTubeRetryURL(database))
    }

    private func stats(_ database: String) async throws -> LibraryStats {
        let record = try catalogEntry(database)
        var stats = try await libraryStore(database).stats()
        stats.mediaReading = mediaTasks[database] != nil
        stats.mediaReaderInstalled = MediaProbe.executable() != nil
        if let volume = try? FileManager.default.attributesOfFileSystem(forPath: record.archivePath) {
            stats.freeBytes = (volume[.systemFreeSize] as? NSNumber)?.int64Value
            stats.volumeBytes = (volume[.systemSize] as? NSNumber)?.int64Value
        }
        stats.backup = backupReport(database)
        return stats
    }

    private func saveAvailability(_ database: String, body: Data) async throws -> IndexAck {
        let request = try decode(IndexAvailability.self, from: body)
        try await libraryStore(database).saveAvailability(youtubeID: request.youtubeID, gone: request.gone)
        return IndexAck(ok: true)
    }

    private func duplicates(_ database: String) async throws -> DuplicateReport {
        let store = try libraryStore(database)
        // The queue is read first, so an app that sees nothing left also has the final groups.
        let failures = compareFailures[database] ?? []
        let left = try await store.contentPrintQueue().count { !failures.contains($0.id) }
        var report = try await store.duplicateReport()
        if left > 0, FrameSnapshot.executable() != nil {
            report.comparing = left
            beginComparing(database)
        }
        return report
    }

    private func dismissDuplicates(_ database: String, body: Data) async throws -> DuplicateReport {
        let request = try decode(DuplicateDismissal.self, from: body)
        try await libraryStore(database).setDismissed(request.ids, from: request.others, dismissed: request.dismissed)
        return try await duplicates(database)
    }

    private func markDuplicates(_ database: String, body: Data) async throws -> DuplicateReport {
        let request = try decode(DuplicateMarks.self, from: body)
        try await libraryStore(database).setDuplicateMarks(request.ids, marked: request.marked)
        return try await duplicates(database)
    }

    private func duplicateFiles(_ database: String) async throws -> DuplicateFileList {
        let archive = try catalogEntry(database).archivePath
        var folder = try await libraryStore(database).archiveFolder()
        // Outside a container the server and the shell see the same paths.
        if folder == nil, !FileManager.default.fileExists(atPath: "/.dockerenv") { folder = archive }
        return DuplicateFiles.list(
            groups: try await duplicates(database).groups,
            archive: archive,
            archiveFolder: folder
        )
    }

    private func setArchiveFolder(_ database: String, body: Data) async throws -> DuplicateFileList {
        let request = try decode(DuplicateFolder.self, from: body)
        try await libraryStore(database).setArchiveFolder(try DuplicateFiles.validatedFolder(request.folder))
        return try await duplicateFiles(database)
    }

    private func thumbnailRoot() -> String {
        LibraryPath.normalize(dataRoot.appendingPathComponent("thumbnails", isDirectory: true).path)
    }

    private func thumbnailDirectory(_ database: String) throws -> URL {
        let name = try validateDatabase(database)
        let root = dataRoot.appendingPathComponent("thumbnails", isDirectory: true)
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let normalized = LibraryPath.normalize(directory.path)
        guard normalized.hasPrefix(thumbnailRoot() + "/") else {
            throw StoreError(message: "That library is not on this server.")
        }
        return URL(fileURLWithPath: normalized, isDirectory: true)
    }

    private func createLibrary(_: Data) async -> IndexHTTPResult {
        .failure("Add the archive folder on the index server.", status: 400)
    }

    private func startRescan(_ database: String, body: Data) async -> IndexHTTPResult {
        do {
            let request = try decode(IndexRescanBody.self, from: body)
            let store = try libraryStore(database)
            let record = try catalogEntry(database)
            beginScan(
                database, archivePath: record.archivePath, store: store,
                confirmedRemovals: request.confirmedRemovals ?? 0
            )
            return scanResult(database)
        } catch let error as StoreError {
            return .failure(error.message, status: 400)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    /// Does nothing while a rescan of this library is running.
    private func beginScan(
        _ database: String,
        archivePath: String,
        store: LibraryStore,
        confirmedRemovals: Int,
        scheduled: Bool = false
    ) {
        guard scans[database]?.running != true else { return }
        let session = ScanSession()
        scans[database] = ScanJob(session: session, running: true, progress: .empty, summary: nil, error: nil)
        scanStarts[database] = Date()
        let root = URL(fileURLWithPath: archivePath, isDirectory: true)
        Task {
            var summary: ScanSummary?
            var failure: String?
            do {
                summary = try await LibraryScanner.scan(
                    root: root,
                    confirmedRemovals: confirmedRemovals,
                    store: store,
                    session: session,
                    storedRoot: nil,
                    progress: { progress in
                        Task { await self.noteScan(database, session: session, progress: progress) }
                    }
                )
            } catch {
                failure = error.localizedDescription
            }
            await self.finishScan(database, session: session, summary: summary, error: failure)
            // No app is waiting for the answer, so the reason goes to the server's log.
            if scheduled, let message = failure ?? summary?.withheldMessage {
                IndexLog.error(category: "rescan", "Scheduled rescan: \(message)")
            }
        }
    }

    private func stopRescan(_ database: String) async -> IndexHTTPResult {
        scans[database]?.session.cancel()
        return scanResult(database)
    }

    private func scanStatus(_ database: String) async -> IndexHTTPResult {
        do {
            _ = try libraryStore(database)
            return scanResult(database)
        } catch let error as StoreError {
            return .failure(error.message, status: 404)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    private func noteScan(_ database: String, session: ScanSession, progress: ScanProgress) {
        guard scans[database]?.session === session else { return }
        scans[database]?.progress = progress
    }

    private func finishScan(_ database: String, session: ScanSession, summary: ScanSummary?, error: String?) async {
        guard scans[database]?.session === session else { return }
        if let store = stores[database] {
            try? await store.refreshLocalTags()
            if summary?.pruned == true { await removeOrphanedThumbnails(database, store: store) }
        }
        scans[database]?.running = false
        scans[database]?.summary = summary
        // Every app shows `error`, including ones that do not know about `withheld`.
        scans[database]?.error = error ?? summary?.withheldMessage
        if let summary {
            // With the drive away, each missing file would count as one ffmpeg can't read.
            if summary.withheld == nil {
                if !summary.cancelled { frameFailures[database] = nil }
                beginFrames(database)
            }
            beginMedia(database)
            beginGrouping(database)
        }
        beginYouTube()
    }

    /// Deletes the stored images of videos that a rescan removed. Files beside the videos are never touched.
    private func removeOrphanedThumbnails(_ database: String, store: LibraryStore) async {
        // The folder is read before the ids, so an image stored in between can't look like it has no video.
        guard let directory = try? thumbnailDirectory(database),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil),
              let ids = try? await store.videoIDs() else { return }
        for file in files {
            guard let id = ThumbnailFile.videoID(ofStoredFile: file.lastPathComponent), !ids.contains(id) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func scanResult(_ database: String) -> IndexHTTPResult {
        let job = scans[database]
        return .json(IndexScanStatus(
            running: job?.running ?? false,
            progress: job?.progress,
            summary: job?.summary,
            error: job?.error
        ))
    }

    private func startGrouping(_ database: String) async -> IndexHTTPResult {
        do {
            _ = try libraryStore(database)
            _ = try catalogEntry(database)
        } catch let error as StoreError {
            return .failure(error.message, status: 404)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
        beginGrouping(database)
        return await groupStatus(database)
    }

    private func stopGrouping(_ database: String) async -> IndexHTTPResult {
        guard var job = groups[database] else { return await groupStatus(database) }
        job.token += 1
        job.task?.cancel()
        job.running = false
        job.note = "Grouping stopped. Subjects already saved stay on the index server."
        job.detail = nil
        groups[database] = job
        wakes[database]?.cancel()
        // The end of a pause still needs its wake.
        if pauseEnd(.grouping, database) != nil { beginGrouping(database) }
        return await groupStatus(database)
    }

    private func pauseGrouping(_ database: String) async -> IndexHTTPResult {
        do {
            _ = try libraryStore(database)
            try changePauses(database) { $0.pause(.grouping) }
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
        _ = await stopGrouping(database)
        // Takes the place of the note about the stop, which would be old news once the pause is over.
        groups[database]?.note = nil
        beginGrouping(database)
        return await groupStatus(database)
    }

    private func resumeGrouping(_ database: String) async -> IndexHTTPResult {
        do {
            _ = try libraryStore(database)
            try changePauses(database) { $0.resume(.grouping) }
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
        return await startGrouping(database)
    }

    private func groupStatus(_ database: String) async -> IndexHTTPResult {
        do {
            let store = try libraryStore(database)
            let progress = try await store.subjectProgress()
            let job = groups[database]
            let pause = xaiKey == nil ? nil : pauseEnd(.grouping, database)?.timeIntervalSince1970
            return .json(IndexGroupStatus(
                running: job?.running ?? false,
                assigned: progress.assigned,
                total: progress.total,
                note: pause.map(PauseNote.grouping) ?? job?.note,
                detail: job?.detail,
                keyConfigured: xaiKey != nil,
                pausedUntil: pause
            ))
        } catch let error as StoreError {
            return .failure(error.message, status: 404)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    /// Does nothing during a pause, except to make sure that grouping starts when it ends.
    private func beginGrouping(_ database: String) {
        if groups[database]?.running == true { return }
        if xaiKey == nil {
            groups[database] = GroupJob(
                task: nil,
                token: (groups[database]?.token ?? 0) + 1,
                running: false,
                note: "Add an xAI API key on the index server to group videos by subject.",
                detail: nil
            )
            return
        }
        if let end = pauseEnd(.grouping, database) {
            wakeGrouping(database, after: max(end.timeIntervalSinceNow, 1))
            return
        }
        let token = (groups[database]?.token ?? 0) + 1
        let task = Task { await self.runGrouping(database: database, token: token) }
        groups[database] = GroupJob(
            task: task,
            token: token,
            running: true,
            note: groups[database]?.note,
            detail: nil
        )
    }

    private func runGrouping(database: String, token: Int) async {
        defer {
            if groups[database]?.token == token {
                groups[database]?.running = false
                groups[database]?.task = nil
            }
        }
        guard let key = xaiKey else {
            guard groups[database]?.token == token else { return }
            groups[database]?.running = false
            groups[database]?.note = "Add an xAI API key on the index server to group videos by subject."
            groups[database]?.detail = nil
            return
        }
        let store: LibraryStore
        do {
            store = try libraryStore(database)
        } catch {
            guard groups[database]?.token == token else { return }
            groups[database]?.note = error.localizedDescription
            return
        }
        let retryURL = dataRoot.appendingPathComponent("grouping-retry-\(database).json")
        var retries = BackgroundRetryList.load(from: retryURL)
        if let queue = try? await store.subjectQueue(limit: 4_096) {
            let pending = Set(queue.map { String($0.id) })
            for key in retries.dueKeys() where !pending.contains(key) {
                retries.clear(key)
            }
            retries.write(to: retryURL)
        }
        var run = GroupingRun()
        while !Task.isCancelled && groups[database]?.token == token {
            if let progress = try? await store.subjectProgress() {
                groups[database]?.assigned = progress.assigned
                groups[database]?.total = progress.total
            }
            let batch: [SubjectCandidate]
            do {
                batch = try await nextBatch(store: store, run: run, retries: retries)
            } catch {
                guard groups[database]?.token == token else { return }
                groups[database]?.note = error.localizedDescription
                return
            }
            if batch.isEmpty { break }
            let names = (try? await store.knownSubjectNames(limit: 120)) ?? []
            let outcome: IndexGrouper.Outcome
            do {
                let body = try SubjectGrouping.requestBody(videos: batch, existingSubjects: names)
                outcome = await IndexGrouper.complete(apiKey: key, body: body)
            } catch {
                guard groups[database]?.token == token else { return }
                groups[database]?.note = error.localizedDescription
                return
            }
            guard groups[database]?.token == token else { return }
            let matched: [SubjectAssignment]
            let busy: Bool
            switch outcome {
            case .assignments(let text):
                let ids = Set(batch.map(\.id))
                matched = SubjectGrouping.assignments(in: text).filter { ids.contains($0.id) }
                busy = false
                if !matched.isEmpty {
                    do {
                        try await store.saveSubjectAssignments(matched, candidates: batch)
                    } catch {
                        groups[database]?.note = error.localizedDescription
                        return
                    }
                }
            case .busy(let message):
                matched = []
                busy = true
                groups[database]?.detail = message
            case .unauthorized:
                groups[database]?.note = "The xAI API key was rejected. Check it on the index server."
                groups[database]?.detail = nil
                return
            case .failed(let message):
                if message == "Grouping stopped." { return }
                groups[database]?.note = "Grouping paused. \(message) Subjects already saved stay on the index server."
                groups[database]?.detail = nil
                return
            }
            let before = run.deferred
            if run.record(batchIDs: batch.map(\.id), matched: matched.count, busy: busy) == .retry {
                let parked = run.deferred.subtracting(before)
                if !parked.isEmpty {
                    for id in parked {
                        retries.park(String(id))
                    }
                    retries.write(to: retryURL)
                }
                if !busy {
                    groups[database]?.detail = "The xAI API returned no subject list. Trying again."
                }
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(run.waitSeconds, 1)) * 1_000_000_000)
                } catch {
                    return
                }
            } else {
                groups[database]?.detail = nil
            }
        }
        guard groups[database]?.token == token else { return }
        let progress = try? await store.subjectProgress()
        let waiting: TagWait
        let deferred: [SubjectCandidate]
        do {
            waiting = try await store.videosWaitingForTags()
            // Videos set aside by an earlier pass are still without subjects, so they count too.
            deferred = try await store.subjectQueue(limit: 4_096).filter {
                run.deferred.contains($0.id) || retries.isWaiting(String($0.id))
            }
        } catch {
            guard groups[database]?.token == token else { return }
            groups[database]?.note = error.localizedDescription
            return
        }
        guard groups[database]?.token == token else { return }
        groups[database]?.assigned = progress?.assigned ?? 0
        groups[database]?.total = progress?.total ?? 0
        groups[database]?.detail = nil
        groups[database]?.note = SubjectGrouping.finishedNote(
            total: progress?.total ?? 0,
            waiting: waiting,
            deferred: deferred.count
        )
        scheduleGroupingWake(database: database, retries: retries)
    }

    private func nextBatch(store: LibraryStore, run: GroupingRun, retries: BackgroundRetryList) async throws -> [SubjectCandidate] {
        var fetchLimit = SubjectGrouping.batchSize
        while true {
            let queue = try await store.subjectQueue(limit: fetchLimit)
            let pending = queue.filter {
                !run.deferred.contains($0.id) && !retries.isWaiting(String($0.id))
            }
            if !pending.isEmpty || queue.count < fetchLimit {
                return Array(pending.prefix(run.limit))
            }
            fetchLimit += SubjectGrouping.batchSize
            if fetchLimit > 4_096 { return [] }
        }
    }

    private func scheduleGroupingWake(database: String, retries: BackgroundRetryList) {
        wakes[database]?.cancel()
        guard let wait = retries.waitSeconds(), wait > 0 else { return }
        wakeGrouping(database, after: wait)
    }

    private func wakeGrouping(_ database: String, after wait: TimeInterval) {
        wakes[database]?.cancel()
        wakes[database] = Task {
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self.beginGrouping(database)
        }
    }

    private func libraryStore(_ database: String, create: Bool = false) throws -> LibraryStore {
        let name = try validateDatabase(database)
        if let open = stores[name] { return open }
        let known = (try? AppDataStore.loadCatalog(root: dataRoot))?.libraries.contains { $0.database == name } ?? false
        let directory = try AppDataStore.librariesDirectory(root: dataRoot, createRoot: create || known)
        let file = directory.appendingPathComponent(name)
        let folder = LibraryPath.normalize(directory.path)
        let path = LibraryPath.normalize(file.path)
        guard path.hasPrefix(folder + "/") else {
            throw StoreError(message: "That library is not on this server.")
        }
        if !create, !known, !FileManager.default.fileExists(atPath: file.path) {
            throw StoreError(message: "That library is not on this server.")
        }
        backUpBeforeUpgrade(name, path: file.path)
        let store = try LibraryStore(path: file.path)
        stores[name] = store
        return store
    }

    private func catalogEntry(_ database: String) throws -> AppDataCatalog.Entry {
        let name = try validateDatabase(database)
        let catalog = try AppDataStore.loadCatalog(root: dataRoot) ?? AppDataCatalog(version: 1, libraries: [])
        guard let entry = catalog.libraries.first(where: { $0.database == name }) else {
            throw StoreError(message: "That library is not on this server.")
        }
        return entry
    }

    private func validateDatabase(_ name: String) throws -> String {
        guard name.hasSuffix(".sqlite"), name.count == 64 + ".sqlite".count else {
            throw StoreError(message: "That library is not on this server.")
        }
        let hex = name.dropLast(".sqlite".count)
        guard hex.allSatisfy(\.isHexDigit) else {
            throw StoreError(message: "That library is not on this server.")
        }
        return name
    }

    private func authorized(_ headers: [String: String]) -> Bool {
        guard let header = headers["authorization"] else { return false }
        let prefix = "bearer "
        guard header.lowercased().hasPrefix(prefix) else { return false }
        let presented = String(header.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.sameToken(presented, token)
    }

    private func decode<T: Decodable>(_ type: T.Type, from body: Data) throws -> T {
        do {
            return try IndexJSON.value(T.self, from: body)
        } catch {
            throw StoreError(message: "The request could not be read.")
        }
    }

    private static func sameToken(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf8)
        let b = Array(right.utf8)
        var diff = a.count ^ b.count
        for index in 0..<max(a.count, b.count) {
            let lhs: UInt8 = index < a.count ? a[index] : 0
            let rhs: UInt8 = index < b.count ? b[index] : 0
            diff |= Int(lhs ^ rhs)
        }
        return diff == 0
    }

    private func issueTicket(_ database: String, id raw: String) async -> IndexHTTPResult {
        do {
            guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
            let record = try catalogEntry(database)
            let store = try libraryStore(database)
            guard let detail = try await store.detail(id: id) else {
                throw StoreError(message: "That video is not in the index.")
            }
            guard Self.file(detail.path, isInside: record.archivePath) != nil else {
                throw StoreError(message: "That video is not in the index.")
            }
            pruneTickets()
            let ticket = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
            tickets[ticket] = MediaTicket(
                database: database,
                videoID: id,
                expires: Date().addingTimeInterval(Self.ticketLifetime)
            )
            return .json(IndexMediaTicket(ticket: ticket))
        } catch let error as StoreError {
            let status = error.message == "That video is not in the index." || error.message == "That library is not on this server." ? 404 : 400
            return .failure(error.message, status: status)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    private func serveTicket(_ ticket: String, method: String, headers: [String: String]) async -> IndexHTTPResult {
        pruneTickets()
        guard var grant = tickets[ticket], grant.expires > Date() else {
            tickets[ticket] = nil
            return .failure("That playback address is no longer valid.", status: 404)
        }
        grant.expires = Date().addingTimeInterval(Self.ticketLifetime)
        tickets[ticket] = grant
        do {
            let record = try catalogEntry(grant.database)
            let store = try libraryStore(grant.database)
            guard let detail = try await store.detail(id: grant.videoID),
                  let path = Self.file(detail.path, isInside: record.archivePath) else {
                throw StoreError(message: "That video is not in the index.")
            }
            return Self.serveFile(path: path, method: method, headers: headers, missing: "That video is not in the index.")
        } catch let error as StoreError {
            return .failure(error.message, status: 404)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    private func thumbnail(_ database: String, id raw: String, method: String, headers: [String: String]) async -> IndexHTTPResult {
        do {
            guard let id = Int64(raw) else { throw StoreError(message: "That video is not in the index.") }
            let record = try catalogEntry(database)
            let store = try libraryStore(database)
            guard let detail = try await store.detail(id: id) else {
                throw StoreError(message: "That video is not in the index.")
            }
            guard let thumbnail = detail.thumbnailPath,
                  let path = Self.file(thumbnail, isInside: record.archivePath)
                    ?? Self.file(thumbnail, isInside: thumbnailRoot()) else {
                throw StoreError(message: "That video has no thumbnail.")
            }
            return Self.serveFile(path: path, method: method, headers: headers, missing: "That video has no thumbnail.")
        } catch let error as StoreError {
            return .failure(error.message, status: 404)
        } catch {
            return .failure(error.localizedDescription, status: 400)
        }
    }

    /// A regular file whose path stays inside the archive. Nil when it does not.
    private static func file(_ path: String, isInside archive: String) -> String? {
        let normalized = LibraryPath.normalize(path)
        guard let relative = LibraryPath.relativePath(filePath: normalized, rootPath: archive), !relative.isEmpty else {
            return nil
        }
        return normalized
    }

    private static func serveFile(path: String, method: String, headers: [String: String], missing: String) -> IndexHTTPResult {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let kind = attributes[.type] as? FileAttributeType, kind == .typeRegular,
              let size = attributes[.size] as? NSNumber else {
            return .failure(missing, status: 404)
        }
        let total = size.uint64Value
        let contentType = mediaType(for: path)
        switch byteRange(headers["range"], total: total) {
        case .unsatisfiable:
            return IndexHTTPResult(
                status: 416,
                body: Data(),
                extraHeaders: [("Content-Range", "bytes */\(total)")]
            )
        case .full:
            return IndexHTTPResult(
                status: 200,
                body: Data(),
                file: ServedFile(path: path, contentType: contentType, offset: 0, count: total, total: total),
                headOnly: method == "HEAD"
            )
        case .partial(let offset, let count):
            return IndexHTTPResult(
                status: 206,
                body: Data(),
                file: ServedFile(path: path, contentType: contentType, offset: offset, count: count, total: total),
                headOnly: method == "HEAD"
            )
        }
    }

    private enum ByteSpan {
        case full
        case partial(offset: UInt64, count: UInt64)
        case unsatisfiable
    }

    /// `bytes=start-end`, `bytes=start-`, or `bytes=-suffix`. A missing header is the whole file.
    private static func byteRange(_ header: String?, total: UInt64) -> ByteSpan {
        guard let header else { return .full }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return .unsatisfiable }
        let spec = trimmed.dropFirst("bytes=".count)
        guard !spec.contains(","), !spec.isEmpty else { return .unsatisfiable }
        let pieces = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard pieces.count == 2 else { return .unsatisfiable }
        if total == 0 { return .unsatisfiable }
        if pieces[0].isEmpty {
            guard let suffix = UInt64(pieces[1]), suffix > 0 else { return .unsatisfiable }
            let count = min(suffix, total)
            return .partial(offset: total - count, count: count)
        }
        guard let start = UInt64(pieces[0]), start < total else { return .unsatisfiable }
        let end: UInt64
        if pieces[1].isEmpty {
            end = total - 1
        } else {
            guard let parsed = UInt64(pieces[1]) else { return .unsatisfiable }
            end = min(parsed, total - 1)
        }
        guard end >= start else { return .unsatisfiable }
        return .partial(offset: start, count: end - start + 1)
    }

    private static func mediaType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "mp4", "m4v": "video/mp4"
        case "mkv": "video/x-matroska"
        case "webm": "video/webm"
        case "mov": "video/quicktime"
        case "avi": "video/x-msvideo"
        case "mpg", "mpeg": "video/mpeg"
        case "ts", "m2ts", "mts": "video/mp2t"
        case "ogv": "video/ogg"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "webp": "image/webp"
        case "gif": "image/gif"
        default: "application/octet-stream"
        }
    }

    private func pruneTickets() {
        let now = Date()
        tickets = tickets.filter { $0.value.expires > now }
    }

    private static let ticketLifetime: TimeInterval = 6 * 60 * 60
}

private struct MediaTicket {
    var database: String
    var videoID: Int64
    var expires: Date
}

enum RescanSchedule {
    /// A date in the future comes from a clock that was wrong, so it does not hold a rescan back.
    static func isDue(lastStart: Date?, lastFinish: Date?, interval: TimeInterval, now: Date) -> Bool {
        ![lastStart, lastFinish].compactMap { $0 }.contains { last in
            let age = now.timeIntervalSince(last)
            return age >= 0 && age < interval
        }
    }
}

private struct ScanJob {
    var session: ScanSession
    var running: Bool
    var progress: ScanProgress
    var summary: ScanSummary?
    var error: String?
}

private struct GroupJob {
    var task: Task<Void, Never>?
    var token: Int
    var running: Bool
    var assigned: Int = 0
    var total: Int = 0
    var note: String?
    var detail: String?
}

private enum IndexGrouper {
    enum Outcome: Sendable {
        case assignments(String)
        case unauthorized
        case busy(String)
        case failed(String)
    }

    static func complete(apiKey: String, body: Data) async -> Outcome {
        var request = URLRequest(url: SubjectGrouping.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 || status == 403 { return .unauthorized }
            if status == 429 || status >= 500 {
                return .busy("The xAI API is busy (\(status)).")
            }
            guard (200...299).contains(status) else {
                return .failed("The xAI API returned \(status).")
            }
            guard let text = SubjectGrouping.outputText(in: data), !text.isEmpty else {
                return .assignments("")
            }
            return .assignments(text)
        } catch is CancellationError {
            return .failed("Grouping stopped.")
        } catch {
            return .busy("Couldn't reach the xAI API.")
        }
    }
}
