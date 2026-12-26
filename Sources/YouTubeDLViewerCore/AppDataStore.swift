import Foundation

public struct AppDataCopy: Equatable, Sendable {
    public var copied: Int
    public var kept: Int
}

public struct AppDataCatalog: Codable, Equatable, Sendable {
    public var version: Int
    public var libraries: [Entry]

    public struct Entry: Codable, Equatable, Sendable {
        public var archivePath: String
        public var database: String
        /// `smb://` folder for this archive. Credentials are never stored here.
        public var playbackURL: String?

        public init(archivePath: String, database: String, playbackURL: String? = nil) {
            self.archivePath = archivePath
            self.database = database
            self.playbackURL = playbackURL
        }
    }

    public init(version: Int, libraries: [Entry]) {
        self.version = version
        self.libraries = libraries
    }
}

/// Where the video index and watch state are stored.
/// The chosen folder is the root. Index files live in `libraries/` inside it.
public enum AppDataStore {
    public static let folderName = "YouTubeDLViewer"
    public static let librariesName = "libraries"
    public static let catalogName = "catalog.json"

    public static func defaultRoot() -> URL {
        let base = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )) ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    public static func librariesDirectory(root: URL, createRoot: Bool) throws -> URL {
        if createRoot {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } else {
            var isDirectory: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory)
            // A missing network path must not be created. That would leave a local folder
            // at `/Volumes/...` which hides the drive when it mounts.
            guard exists, isDirectory.boolValue else {
                throw StoreError(message: "The app data folder is unavailable. Connect the drive that holds the shared index, or choose another folder in Settings.")
            }
        }
        let directory = root.appendingPathComponent(librariesName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public static func databasePath(archivePath: String, root: URL, createRoot: Bool) throws -> String {
        let directory = try librariesDirectory(root: root, createRoot: createRoot)
        return directory.appendingPathComponent(LibraryPath.databaseFileName(for: archivePath)).path
    }

    /// Copy indexes the destination does not already have. A file already in the destination stays.
    public static func copyMissingLibraries(from sourceRoot: URL, to destinationRoot: URL) throws -> AppDataCopy {
        let source = sourceRoot.appendingPathComponent(librariesName, isDirectory: true)
        let destination = try librariesDirectory(root: destinationRoot, createRoot: true)
        if LibraryPath.normalize(source.path) == LibraryPath.normalize(destination.path) {
            return AppDataCopy(copied: 0, kept: 0)
        }
        guard FileManager.default.fileExists(atPath: source.path) else {
            return AppDataCopy(copied: 0, kept: 0)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: source.path)
        var copied = 0
        var kept = 0
        for name in names where name.hasSuffix(".sqlite") {
            let from = source.appendingPathComponent(name)
            let to = destination.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: to.path) {
                kept += 1
                continue
            }
            try FileManager.default.copyItem(at: from, to: to)
            for suffix in ["-wal", "-shm"] {
                let sideFrom = source.appendingPathComponent(name + suffix)
                let sideTo = destination.appendingPathComponent(name + suffix)
                guard FileManager.default.fileExists(atPath: sideFrom.path) else { continue }
                if FileManager.default.fileExists(atPath: sideTo.path) { continue }
                try FileManager.default.copyItem(at: sideFrom, to: sideTo)
            }
            if !SQLiteConnection.volumeIsLocal(to.path) {
                try SQLiteConnection.convertToRollbackJournalIfNeeded(path: to.path)
            }
            copied += 1
        }
        return AppDataCopy(copied: copied, kept: kept)
    }

    /// Remember which archive an index file belongs to. A newer catalog, or one that cannot be read, is left alone.
    /// Pass `updatePlaybackURL` when this device knows whether the archive is on an SMB share.
    /// Other devices leave an existing playback address in place.
    public static func record(
        archivePath: String,
        root: URL,
        createRoot: Bool,
        playbackURL: String? = nil,
        updatePlaybackURL: Bool = false
    ) throws {
        let directory = try librariesDirectory(root: root, createRoot: createRoot)
        let file = directory.appendingPathComponent(catalogName)
        var catalog: AppDataCatalog
        if FileManager.default.fileExists(atPath: file.path) {
            let data = try contents(of: file)
            catalog = try JSONDecoder().decode(AppDataCatalog.self, from: data)
            if catalog.version > 1 { return }
        } else {
            catalog = AppDataCatalog(version: 1, libraries: [])
        }
        let path = LibraryPath.normalize(archivePath)
        let database = LibraryPath.databaseFileName(for: path)
        let existing = catalog.libraries.first { $0.database == database || $0.archivePath == path }
        let playback = updatePlaybackURL ? playbackURL : existing?.playbackURL
        let entry = AppDataCatalog.Entry(archivePath: path, database: database, playbackURL: playback)
        if let index = catalog.libraries.firstIndex(where: { $0.database == database || $0.archivePath == path }) {
            // Opening the library rewrites this file. An identical entry would touch the share for nothing.
            if catalog.libraries[index] == entry { return }
            catalog.libraries[index] = entry
        } else {
            catalog.libraries.append(entry)
        }
        catalog.libraries.sort { $0.archivePath < $1.archivePath }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(catalog)
        let temporary = directory.appendingPathComponent("catalog.json.tmp")
        try data.write(to: temporary)
        if FileManager.default.fileExists(atPath: file.path) {
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: file)
        }
    }

    /// The catalog written beside the indexes. Nil when this folder has no catalog yet.
    public static func loadCatalog(root: URL) throws -> AppDataCatalog? {
        let file = root
            .appendingPathComponent(librariesName, isDirectory: true)
            .appendingPathComponent(catalogName)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try contents(of: file)
        return try JSONDecoder().decode(AppDataCatalog.self, from: data)
    }

    /// A coordinated read on Apple. The Files provider can hand back a cached `catalog.json` that is missing `playbackURL`, and Play then copies the video instead of opening the share. The server reads its own file directly.
    private static func contents(of file: URL) throws -> Data {
        #if os(Linux)
        return try Data(contentsOf: file)
        #else
        final class Payload: @unchecked Sendable {
            var data: Data?
            var error: Error?
        }
        let payload = Payload()
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in
            do {
                payload.data = try Data(contentsOf: url, options: [.uncached])
            } catch {
                payload.error = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let error = payload.error { throw error }
        if let data = payload.data { return data }
        throw CocoaError(.fileReadUnknown)
        #endif
    }

    /// Catalog entries whose archive folder name matches the folder opened on this device.
    public static func archives(matchingFolderName name: String, in catalog: AppDataCatalog) -> [AppDataCatalog.Entry] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return catalog.libraries.filter { entry in
            let folder = (LibraryPath.normalize(entry.archivePath) as NSString).lastPathComponent
            return folder.compare(trimmed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }
}
