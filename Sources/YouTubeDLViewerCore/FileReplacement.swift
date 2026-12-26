import Foundation
#if canImport(Glibc)
import Glibc
#endif

enum FileReplacement {
    /// Puts `replacement` where `destination` is. Both files must be on the same volume.
    /// `replaceItemAt` on Linux swaps the two files, deletes the new one, and then throws. `rename` replaces in one step.
    static func replace(_ destination: URL, with replacement: URL) throws {
        #if os(Linux)
        guard rename(replacement.path, destination.path) == 0 else {
            throw StoreError(message: "Couldn't replace \(destination.lastPathComponent). \(String(cString: strerror(errno)))")
        }
        #else
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: replacement)
        #endif
    }
}
