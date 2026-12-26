import Foundation
#if canImport(os)
import os
#endif

/// Unified logging on Apple. On Linux the same line goes to standard error.
enum IndexLog {
    static func error(category: String, _ message: String) {
        #if canImport(os)
        Logger(subsystem: "local.youtubedl.viewer", category: category)
            .error("\(message, privacy: .public)")
        #else
        let line = "[\(category)] \(message)\n"
        try? FileHandle.standardError.write(contentsOf: Data(line.utf8))
        #endif
    }
}
