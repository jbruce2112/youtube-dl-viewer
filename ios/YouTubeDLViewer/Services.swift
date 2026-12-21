import Foundation
import YouTubeDLViewerCore

/// The xAI key for this device. It is never written into the shared app-data folder or the video index.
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

enum SubjectGrouper {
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
