import Foundation
import YouTubeDLViewerCore

/// This Mac's choice of app-data folder. The folder itself holds the shared index.
enum AppDataPreference {
    static let pathKey = "appDataPath"
    static let bookmarkKey = "appDataBookmark"

    static func savedRoot() -> URL? {
        if let data = UserDefaults.standard.data(forKey: bookmarkKey) {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
                }
                return URL(fileURLWithPath: LibraryPath.normalize(url.path), isDirectory: true)
            }
        }
        if let path = UserDefaults.standard.string(forKey: pathKey), !path.isEmpty {
            return URL(fileURLWithPath: LibraryPath.normalize(path), isDirectory: true)
        }
        return nil
    }

    static func save(_ url: URL) {
        let path = LibraryPath.normalize(url.path)
        UserDefaults.standard.set(path, forKey: pathKey)
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: bookmarkKey)
        }
    }

    static func reset() {
        UserDefaults.standard.removeObject(forKey: pathKey)
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
    }
}
