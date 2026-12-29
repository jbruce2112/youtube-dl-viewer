import Foundation
import YouTubeDLViewerCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct ServerFile: Codable {
    var dataRoot: String
    var listenHost: String
    var listenPort: Int
    var token: String
    var xAIKey: String?
    var archives: [String]?
}

func fail(_ message: String) -> Never {
    say(message, to: .standardError)
    exit(1)
}

func say(_ message: String, to handle: FileHandle = .standardOutput) {
    let line = message + "\n"
    try? handle.write(contentsOf: Data(line.utf8))
}

func trimmedEnvironment(_ name: String) -> String? {
    let value = ProcessInfo.processInfo.environment[name]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value, !value.isEmpty else { return nil }
    return value
}

/// Archive folders on this machine, one per line or separated by `;`.
func archiveList(_ raw: String) -> [String] {
    raw.split(whereSeparator: { $0 == "\n" || $0 == ";" }).map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
}

func applyEnvironment(_ file: inout ServerFile) {
    if let root = trimmedEnvironment("INDEX_DATA_ROOT") { file.dataRoot = root }
    if let host = trimmedEnvironment("INDEX_LISTEN_HOST") { file.listenHost = host }
    if let rawPort = trimmedEnvironment("INDEX_LISTEN_PORT"), let port = Int(rawPort) {
        file.listenPort = port
    }
    if let token = trimmedEnvironment("INDEX_TOKEN") { file.token = token }
    if let rawArchives = trimmedEnvironment("INDEX_ARCHIVES") {
        file.archives = archiveList(rawArchives)
    }
}

let configURL: URL
if let index = CommandLine.arguments.firstIndex(of: "--config"),
   CommandLine.arguments.indices.contains(index + 1) {
    configURL = URL(fileURLWithPath: CommandLine.arguments[index + 1])
} else if let path = trimmedEnvironment("INDEX_CONFIG") {
    configURL = URL(fileURLWithPath: path)
} else {
    configURL = AppDataStore.defaultRoot().appendingPathComponent("index-server.json")
}

var file: ServerFile
let created: Bool
if FileManager.default.fileExists(atPath: configURL.path) {
    do {
        file = try JSONDecoder().decode(ServerFile.self, from: Data(contentsOf: configURL))
    } catch {
        fail("Couldn't read \(configURL.path). \(error.localizedDescription)")
    }
    created = false
} else {
    let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
    file = ServerFile(
        dataRoot: AppDataStore.defaultRoot().appendingPathComponent("server-data", isDirectory: true).path,
        listenHost: "0.0.0.0",
        listenPort: 8765,
        token: token,
        xAIKey: "",
        archives: []
    )
    created = true
}
applyEnvironment(&file)
if created {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    do {
        try FileManager.default.createDirectory(
            at: configURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoder.encode(file).write(to: configURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    } catch {
        fail("Couldn't write \(configURL.path). \(error.localizedDescription)")
    }
}

guard let port = UInt16(exactly: file.listenPort) else {
    fail("The listen port in \(configURL.path) is not valid.")
}
let environmentKey = ProcessInfo.processInfo.environment["XAI_API_KEY"]?
    .trimmingCharacters(in: .whitespacesAndNewlines)
let key = (environmentKey?.isEmpty == false) ? environmentKey : file.xAIKey
/// `INDEX_YTDLP` is the yt-dlp that came with the server, or `off`. Without it, an installed one is used as it is.
func youTubeTool(dataRoot: URL) -> YouTubeTool? {
    guard let setting = trimmedEnvironment("INDEX_YTDLP") else { return YouTubeTool.installed() }
    if setting == "off" { return nil }
    do {
        return try YouTubeTool.managed(bundled: URL(fileURLWithPath: setting), dataRoot: dataRoot)
    } catch {
        say("yt-dlp could not be set up. \(error.localizedDescription)", to: .standardError)
        return nil
    }
}
let dataRoot = URL(fileURLWithPath: file.dataRoot, isDirectory: true)
let server: IndexServer
do {
    server = try IndexServer(options: IndexServerOptions(
        dataRoot: dataRoot,
        token: file.token,
        listenHost: file.listenHost,
        listenPort: port,
        xaiKey: key,
        archives: file.archives ?? [],
        youTube: youTubeTool(dataRoot: dataRoot)
    ))
} catch {
    fail(error.localizedDescription)
}
StopSignal.handle {
    say("Stopping.")
    // Docker kills the server 10 seconds after it asks. SQLite recovers from that, so a slow close is not waited out.
    DispatchQueue.global().asyncAfter(deadline: .now() + 5) { _exit(0) }
    Task {
        await server.shutDown()
        _exit(0)
    }
}
server.start()
// Stay on the main thread. A top-level await resumes on another thread, and
// dispatchMain() then traps in libdispatch on Linux.
Task {
    await server.backUpOnSchedule()
    await server.snapshotAll()
    await server.readMediaAll()
    await server.groupAll()
    await server.fetchFromYouTube()
    await server.rescanOnSchedule()
}
if created {
    say("Wrote \(configURL.path)")
    say("The token is in that file. It is not stored in the database.")
}
say("Index server listening on \(file.listenHost):\(server.port)")
say("Library data: \(file.dataRoot)")
dispatchMain()
