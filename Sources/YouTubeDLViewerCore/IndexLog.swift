import Foundation
#if canImport(os)
import os
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// Unified logging on Apple. On Linux the same line goes to stderr.
enum IndexLog {
    static func error(category: String, _ message: String) {
        #if canImport(os)
        Logger(subsystem: "local.youtubedl.viewer", category: category)
            .error("\(message, privacy: .public)")
        #else
        fputs("[\(category)] \(message)\n", stderr)
        #endif
    }
}
