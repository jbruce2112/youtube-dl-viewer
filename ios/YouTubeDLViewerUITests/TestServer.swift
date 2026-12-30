import XCTest

/// The throwaway server and sample archive that `scripts/test-ios.sh` starts. A test refuses any other, so it can
/// never open John's library.
enum TestServer {
    struct NotATestServer: Error, CustomStringConvertible {
        var description: String
    }

    static func address() throws -> (url: String, token: String) {
        let url = try value("INDEX_URL"), token = try value("INDEX_TOKEN")
        guard URL(string: url)?.host() == "127.0.0.1" else {
            throw NotATestServer(description: "\(url) is not on this Mac. These tests only use their own server.")
        }
        return (url, token)
    }

    static func folder(_ name: String) throws -> URL {
        let path = try value(name)
        guard path.hasPrefix("/tmp/ytv-ui-test."), !path.contains("..") else {
            throw NotATestServer(description: "\(path) is not a folder that scripts/test-ios.sh made.")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// Stores a place in a video, as another device would.
    static func watchElsewhere(_ title: String, position: Double) async throws {
        let (base, token) = try address()
        func send(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.httpBody = try body.map { try JSONSerialization.data(withJSONObject: $0) }
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, String(decoding: data, as: UTF8.self))
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let catalog = try await send("GET", "/v1/catalog")
        let database = try XCTUnwrap((catalog["libraries"] as? [[String: Any]])?.first?["database"] as? String)
        let videos = try await send("GET", "/v1/libraries/\(database)/videos")["rows"] as? [[String: Any]]
        let id = try XCTUnwrap(videos?.first { $0["title"] as? String == title }?["id"] as? Int)
        _ = try await send("PUT", "/v1/libraries/\(database)/videos/\(id)/watch", [
            "status": "inProgress", "position": position, "updatedAt": Date().timeIntervalSince1970,
        ])
    }

    private static func value(_ name: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment[name] else {
            throw XCTSkip("Run scripts/test-ios.sh, which starts the index server this test needs.")
        }
        return value
    }
}
