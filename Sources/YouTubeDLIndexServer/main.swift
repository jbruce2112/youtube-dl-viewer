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
    var mounts: [String: String]?
}

func fail(_ message: String) -> Never {
    fputs(message + "\n", stderr)
    exit(1)
}

func trimmedEnvironment(_ name: String) -> String? {
    let value = ProcessInfo.processInfo.environment[name]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let value, !value.isEmpty else { return nil }
    return value
}

/// `archive=/container/path` pairs, one per line or separated by `;`.
func mountMap(_ raw: String) -> [String: String] {
    var mounts: [String: String] = [:]
    for piece in raw.split(whereSeparator: { $0 == "\n" || $0 == ";" }) {
        let text = piece.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let split = text.firstIndex(of: "=") else { continue }
        let archive = text[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
        let local = text[text.index(after: split)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !archive.isEmpty, !local.isEmpty else { continue }
        mounts[String(archive)] = String(local)
    }
    return mounts
}

func applyEnvironment(_ file: inout ServerFile) {
    if let root = trimmedEnvironment("INDEX_DATA_ROOT") { file.dataRoot = root }
    if let host = trimmedEnvironment("INDEX_LISTEN_HOST") { file.listenHost = host }
    if let rawPort = trimmedEnvironment("INDEX_LISTEN_PORT"), let port = Int(rawPort) {
        file.listenPort = port
    }
    if let token = trimmedEnvironment("INDEX_TOKEN") { file.token = token }
    if let rawMounts = ProcessInfo.processInfo.environment["INDEX_MOUNTS"],
       !rawMounts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        var mounts = file.mounts ?? [:]
        for (archive, local) in mountMap(rawMounts) {
            mounts[archive] = local
        }
        file.mounts = mounts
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
        mounts: [:]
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
let server: IndexServer
do {
    server = try IndexServer(options: IndexServerOptions(
        dataRoot: URL(fileURLWithPath: file.dataRoot, isDirectory: true),
        token: file.token,
        listenHost: file.listenHost,
        listenPort: port,
        xaiKey: key,
        mounts: file.mounts ?? [:]
    ))
} catch {
    fail(error.localizedDescription)
}
server.start()
await server.groupAll()
if created {
    print("Wrote \(configURL.path)")
    print("The token is in that file. It is not stored in the database.")
}
print("Index server listening on \(file.listenHost):\(server.port)")
print("Library data: \(file.dataRoot)")
dispatchMain()
