import Foundation
import YouTubeDLViewerCore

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
