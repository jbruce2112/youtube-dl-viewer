import Foundation
import YouTubeDLViewerCore

/// The xAI key for this Mac. It is never written into the shared app-data folder or the video index.
enum APIKeyStore {
    static let fileName = "xai-api-key"

    static func fileURL() -> URL {
        AppDataStore.defaultRoot().appendingPathComponent(fileName)
    }

    static func environmentKey() -> String? {
        trimmed(ProcessInfo.processInfo.environment["XAI_API_KEY"])
    }

    static func load() -> String? {
        environmentKey() ?? fileKey()
    }

    static func save(_ key: String) throws {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }
        let directory = AppDataStore.defaultRoot()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = fileURL()
        try Data(trimmedKey.utf8).write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func removeFile() {
        try? FileManager.default.removeItem(at: fileURL())
    }

    private static func fileKey() -> String? {
        guard let data = try? Data(contentsOf: fileURL()) else { return nil }
        return trimmed(String(data: data, encoding: .utf8))
    }

    private static func trimmed(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}
