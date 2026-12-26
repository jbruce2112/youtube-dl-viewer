import Foundation
#if os(Linux)
import Crypto
#else
import CryptoKit
#endif

public enum LibraryPath {
    /// Lexical path identity for the index. `/private/var` and `/private/tmp` are folded
    /// to `/var` and `/tmp` so a temp folder and its symlink don't become two libraries.
    public static func normalize(_ path: String) -> String {
        var normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if normalized.hasPrefix("/private/var/") || normalized == "/private/var" {
            normalized.removeFirst("/private".count)
        } else if normalized.hasPrefix("/private/tmp/") || normalized == "/private/tmp" {
            normalized.removeFirst("/private".count)
        }
        if normalized.count > 1, normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    public static func databaseFileName(for rootPath: String) -> String {
        let digest = SHA256.hash(data: Data(normalize(rootPath).utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".sqlite"
    }

    public static func relativeDirectory(filePath: String, rootPath: String) -> String {
        let root = normalize(rootPath)
        let directory = normalize((filePath as NSString).deletingLastPathComponent)
        if directory == root { return "" }
        let prefix = root + "/"
        guard directory.hasPrefix(prefix) else { return "" }
        return String(directory.dropFirst(prefix.count))
    }

    /// Path of a file relative to a root, including the filename. Nil when the file is outside that root.
    public static func relativePath(filePath: String, rootPath: String) -> String? {
        let root = normalize(rootPath)
        let file = normalize(filePath)
        if file == root { return "" }
        let prefix = root + "/"
        guard file.hasPrefix(prefix) else { return nil }
        return String(file.dropFirst(prefix.count))
    }

    /// Archive path stored in the shared index for a file read under `readRoot`.
    /// An iPhone bookmark and the Mac archive can be different folders. The index keeps the Mac path.
    public static func indexedPath(localPath: String, readRoot: String, storedRoot: String) -> String? {
        guard let relative = relativePath(filePath: localPath, rootPath: readRoot) else { return nil }
        let stored = normalize(storedRoot)
        if relative.isEmpty { return stored }
        return stored + "/" + relative
    }

    /// File to open on this device for a path stored in the index.
    public static func localPath(storedPath: String, storedRoot: String, localRoot: String) -> String? {
        guard let relative = relativePath(filePath: storedPath, rootPath: storedRoot) else { return nil }
        let local = normalize(localRoot)
        if relative.isEmpty { return local }
        return local + "/" + relative
    }
}
