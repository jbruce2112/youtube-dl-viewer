import CryptoKit
import Foundation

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
}
