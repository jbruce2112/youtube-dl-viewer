import Foundation

/// A bookmark for a folder the user picked. iOS document-picker bookmarks are security-scoped
/// without the macOS `.withSecurityScope` option, which is unavailable here.
enum BookmarkStore {
    static func data(for url: URL) -> Data? {
        try? url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    static func resolve(dataKey: String, pathKey: String) -> URL? {
        if let data = UserDefaults.standard.data(forKey: dataKey) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) {
                if stale, let refreshed = Self.data(for: url) {
                    UserDefaults.standard.set(refreshed, forKey: dataKey)
                }
                return url
            }
        }
        if let path = UserDefaults.standard.string(forKey: pathKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return nil
    }
}
