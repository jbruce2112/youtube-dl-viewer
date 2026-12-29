import Foundation

/// The library folder as this Mac sees it. The server reports paths on its own disk, such as `/videos/a.mp4` in a
/// container, while this Mac can reach the same files through a network share.
public enum VideoFolder {
    public enum Search: Equatable, Sendable {
        /// Files that are here now.
        case found([String])
        /// The folder is here, but the video is not in it.
        case notInFolder(String)
        /// The folder is not here now, such as when its share is not connected.
        case folderMissing(String)
        /// No folder is known for this library.
        case unknown
    }

    /// Finds videos by the paths the server reports. This only looks at whether files exist.
    /// - Parameters:
    ///   - chosen: The folder picked on this Mac for the library.
    ///   - earlier: A folder this Mac used before the library moved to a server. It may hold something else now.
    public static func find(
        _ storedPaths: [String],
        storedRoot: String?,
        chosen: String?,
        earlier: String? = nil,
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Search {
        let direct = storedPaths.filter(exists)
        if !direct.isEmpty { return .found(direct) }
        for folder in [chosen, earlier].compactMap({ $0 }) {
            let files = files(storedPaths, storedRoot: storedRoot, in: folder).filter(exists)
            if !files.isEmpty { return .found(files) }
        }
        if let chosen {
            return exists(chosen) ? .notInFolder(chosen) : .folderMissing(chosen)
        }
        if let earlier, !exists(earlier) { return .folderMissing(earlier) }
        return .unknown
    }

    private static func files(_ storedPaths: [String], storedRoot: String?, in folder: String) -> [String] {
        guard let storedRoot else { return [] }
        return storedPaths.compactMap {
            LibraryPath.localPath(storedPath: $0, storedRoot: storedRoot, localRoot: folder)
        }
    }
}
