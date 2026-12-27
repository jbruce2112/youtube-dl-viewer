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

    private static func value(_ name: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment[name] else {
            throw XCTSkip("Run scripts/test-ios.sh, which starts the index server this test needs.")
        }
        return value
    }
}
