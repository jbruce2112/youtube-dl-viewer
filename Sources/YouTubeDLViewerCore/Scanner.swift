import Foundation

public enum ScanError: LocalizedError, Sendable {
    case folderUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .folderUnavailable(let path):
            "Can't read the archive folder at \(path)."
        }
    }
}

enum VideoFiles {
    /// Audio-only downloads stay out of the list. Playback is handed to another app, so the file bytes are never read.
    static let extensions: Set<String> = [
        "mp4", "m4v", "mkv", "webm", "mov", "avi", "flv", "wmv",
        "mpeg", "mpg", "ts", "m2ts", "mts", "ogv", "3gp", "3g2",
    ]

    static func matches(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    /// `Name.f137.mp4` and `Name.temp.mkv` are what yt-dlp writes on the way to `Name.mkv`.
    static func isUnfinishedDownload(_ url: URL) -> Bool {
        url.deletingPathExtension().lastPathComponent
            .range(of: #"\.(temp|f[0-9]{2,}(-[A-Za-z0-9]+)*)$"#, options: .regularExpression) != nil
    }
}

public enum LibraryScanner {
    /// `storedRoot` is the archive path written into the index. Leave it nil to store the
    /// folder's own path. An iPhone passes the Mac path from the shared catalog so a rescan
    /// updates the same rows instead of pruning them.
    /// `confirmedRemovals` is how many missing videos the user agreed to remove.
    public static func scan(
        root: URL,
        includeSubfolders: Bool,
        confirmedRemovals: Int = 0,
        store: LibraryStore,
        session: ScanSession,
        storedRoot: String? = nil,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> ScanSummary {
        try await Task.detached(priority: .userInitiated) {
            try await run(
                root: root,
                includeSubfolders: includeSubfolders,
                confirmedRemovals: confirmedRemovals,
                store: store,
                session: session,
                storedRoot: storedRoot,
                progress: progress
            )
        }.value
    }

    private static func run(
        root: URL,
        includeSubfolders: Bool,
        confirmedRemovals: Int,
        store: LibraryStore,
        session: ScanSession,
        storedRoot: String?,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> ScanSummary {
        let readRoot = LibraryPath.normalize(root.path)
        let indexRoot = LibraryPath.normalize(storedRoot ?? readRoot)
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        // Walk the URL that was opened. A security-scoped bookmark stays valid on that URL
        // while access is held, including when its path is not the path stored in the index.
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fileManager.isReadableFile(atPath: root.path)
        else {
            throw ScanError.folderUnavailable(readRoot)
        }
        if session.isCancelled {
            return ScanSummary(
                videosFound: 0, updated: 0, unchanged: 0, removed: 0,
                ioErrors: 0, pruned: false, cancelled: true
            )
        }

        try await store.updateRoot(indexRoot)
        let existing = try await store.fingerprints()
        let ioErrors = Counter()
        var pending: [IndexedFile] = []
        var seen: Set<String> = []
        var seenEntries = 0
        var videosFound = 0
        var updated = 0
        var unchanged = 0
        var currentFile = ""
        var lastReport = Date.distantPast

        func report(force: Bool = false, wroteRows: Bool = false) {
            let now = Date()
            if !force, !wroteRows, now.timeIntervalSince(lastReport) < 0.25, seenEntries % 80 != 0 {
                return
            }
            lastReport = now
            progress(ScanProgress(
                seenEntries: seenEntries,
                videosFound: videosFound,
                updated: updated + pending.count,
                unchanged: unchanged,
                currentFile: currentFile,
                wroteRows: wroteRows
            ))
        }

        func flush() async throws {
            guard !pending.isEmpty else { return }
            let batch = pending
            pending.removeAll(keepingCapacity: true)
            try await store.upsert(batch)
            updated += batch.count
            report(force: true, wroteRows: true)
        }

        func consume(_ url: URL, values: URLResourceValues) async throws {
            seenEntries += 1
            currentFile = url.lastPathComponent
            if session.isCancelled { return }
            // Network volumes sometimes omit isRegularFile. The extension is enough;
            // directories are filtered by the caller. The media payload is never read.
            guard VideoFiles.matches(url) else {
                report()
                return
            }

            let path: String
            if storedRoot != nil {
                guard let mapped = LibraryPath.indexedPath(localPath: url.path, readRoot: readRoot, storedRoot: indexRoot) else {
                    ioErrors.increment()
                    report()
                    return
                }
                path = mapped
            } else {
                path = LibraryPath.normalize(url.path)
            }
            // One that is already in the library stays while its file does. It may be all that is left of a failed merge.
            if existing[path] == nil, VideoFiles.isUnfinishedDownload(url) {
                report()
                return
            }
            seen.insert(path)
            videosFound += 1
            let fileSize = Int64(values.fileSize ?? 0)
            let fileMTime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let sidecars = sidecarStats(for: url)
            let fingerprint = FileFingerprint(
                fileSize: fileSize,
                fileMTime: fileMTime,
                infoMTime: sidecars.infoMTime,
                infoSize: sidecars.infoSize,
                metadataVersion: ContainerTags.metadataVersion
            )
            if let previous = existing[path], same(previous, fingerprint) {
                unchanged += 1
                report()
                return
            }

            let indexed = makeIndexedFile(
                url: url,
                path: path,
                rootPath: indexRoot,
                fileSize: fileSize,
                fileMTime: fileMTime,
                sidecars: sidecars,
                indexPath: { raw in
                    if storedRoot != nil {
                        return LibraryPath.indexedPath(localPath: raw, readRoot: readRoot, storedRoot: indexRoot)
                    }
                    return LibraryPath.normalize(raw)
                }
            )
            pending.append(indexed)
            if pending.count >= 40 {
                try await flush()
            } else {
                report()
            }
        }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
            .fileSizeKey, .contentModificationDateKey,
        ]
        if includeSubfolders {
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in
                    ioErrors.increment()
                    return true
                }
            ) else {
                throw ScanError.folderUnavailable(readRoot)
            }
            // DirectoryEnumerator's iterator is unavailable in async functions.
            while let url = enumerator.nextObject() as? URL {
                if session.isCancelled { break }
                guard let values = try? url.resourceValues(forKeys: keys) else {
                    ioErrors.increment()
                    continue
                }
                if values.isDirectory == true {
                    seenEntries += 1
                    currentFile = url.lastPathComponent
                    if values.isSymbolicLink == true {
                        enumerator.skipDescendants()
                    }
                    report()
                    continue
                }
                try await consume(url, values: values)
                if seenEntries % 200 == 0 {
                    await Task.yield()
                }
            }
        } else {
            let children: [URL]
            do {
                children = try fileManager.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                )
            } catch {
                throw ScanError.folderUnavailable(readRoot)
            }
            for url in children {
                if session.isCancelled { break }
                guard let values = try? url.resourceValues(forKeys: keys) else {
                    ioErrors.increment()
                    continue
                }
                if values.isDirectory == true {
                    seenEntries += 1
                    continue
                }
                try await consume(url, values: values)
            }
        }

        // Keep rows already parsed if the scan was stopped. Prune only after a full pass,
        // so a cancelled or partial read cannot wipe the index.
        try await flush()
        let cancelled = session.isCancelled
        report(force: true)

        let errors = ioErrors.current
        var removed = 0
        var pruned = false
        var withheld: Int?
        if !cancelled, errors == 0 {
            let result = try await store.removeMissing(
                seen: seen,
                includesSubfolders: includeSubfolders,
                confirmed: confirmedRemovals
            )
            removed = result.removed
            withheld = result.withheld > 0 ? result.withheld : nil
            pruned = withheld == nil
            try await store.markFinished(root: indexRoot, at: Date())
        } else if !cancelled {
            try await store.markFinished(root: indexRoot, at: Date())
        }

        return ScanSummary(
            videosFound: videosFound,
            updated: updated,
            unchanged: unchanged,
            removed: removed,
            ioErrors: errors,
            pruned: pruned,
            cancelled: cancelled,
            withheld: withheld
        )
    }

    private struct SidecarStats {
        var infoMTime: TimeInterval
        var infoSize: Int64
        var jsonURL: URL?
        var jsonSize: Int64
        var descriptionURL: URL?
        var thumbnailURL: URL?
    }

    private static func sidecarStats(for videoURL: URL) -> SidecarStats {
        let base = videoURL.deletingPathExtension()
        let jsonCandidates = [
            base.appendingPathExtension("info.json"),
            videoURL.appendingPathExtension("info.json"),
        ]
        var jsonURL: URL?
        var jsonStat: Stat?
        for candidate in jsonCandidates {
            if let stat = stat(candidate) {
                jsonURL = candidate
                jsonStat = stat
                break
            }
        }
        let descriptionURL = base.appendingPathExtension("description")
        let descriptionStat = stat(descriptionURL)
        var thumbnailURL: URL?
        for ext in ["jpg", "jpeg", "png", "webp"] {
            let candidate = base.appendingPathExtension(ext)
            if stat(candidate) != nil {
                thumbnailURL = candidate
                break
            }
        }
        let infoMTime = max(jsonStat?.mtime ?? 0, descriptionStat?.mtime ?? 0)
        let infoSize = (jsonStat?.size ?? 0) + (descriptionStat?.size ?? 0)
        return SidecarStats(
            infoMTime: infoMTime,
            infoSize: infoSize,
            jsonURL: jsonURL,
            jsonSize: jsonStat?.size ?? 0,
            descriptionURL: descriptionStat == nil ? nil : descriptionURL,
            thumbnailURL: thumbnailURL
        )
    }

    private struct Stat {
        var mtime: TimeInterval
        var size: Int64
    }

    private static func stat(_ url: URL) -> Stat? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else {
            return nil
        }
        return Stat(
            mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0,
            size: Int64(values.fileSize ?? 0)
        )
    }

    private static func makeIndexedFile(
        url: URL,
        path: String,
        rootPath: String,
        fileSize: Int64,
        fileMTime: TimeInterval,
        sidecars: SidecarStats,
        indexPath: (String) -> String?
    ) -> IndexedFile {
        let filename = url.lastPathComponent
        var parsed: ParsedMetadata?
        if let jsonURL = sidecars.jsonURL, sidecars.jsonSize > 0, sidecars.jsonSize <= 8_000_000,
           let data = try? Data(contentsOf: jsonURL, options: [.mappedIfSafe]) {
            parsed = Metadata.parse(data: data)
            if parsed == nil {
                IndexLog.error(category: "scan", "Couldn't read metadata for \(filename)")
            }
        } else if sidecars.jsonSize > 8_000_000 {
            IndexLog.error(category: "scan", "Skipping large info json for \(filename)")
        }

        let container = ContainerTags.read(url: url)
        var about = parsed?.videoDescription ?? ""
        if about.isEmpty, let descriptionURL = sidecars.descriptionURL,
           let text = readText(descriptionURL, maxBytes: 1_000_000) {
            about = String(text.prefix(Metadata.maxDescriptionCharacters))
        }
        if about.isEmpty, let embedded = container.videoDescription {
            about = embedded
        }

        let title = nonempty(parsed?.title) ?? nonempty(container.title) ?? Metadata.titleFromFilename(filename)
        let videoID = parsed?.videoID
            ?? Metadata.videoID(fromFilename: filename)
            ?? container.webpageURL.flatMap(SearchQuery.youtubeID(in:))
        var webpage = nonempty(parsed?.webpageURL) ?? container.webpageURL
        if webpage == nil, let videoID, Metadata.isYouTubeExtractor(parsed?.extractor) {
            webpage = "https://www.youtube.com/watch?v=\(videoID)"
        }

        return IndexedFile(
            path: path,
            filename: filename,
            relativeDirectory: LibraryPath.relativeDirectory(filePath: path, rootPath: rootPath),
            title: title,
            ext: url.pathExtension.lowercased(),
            fileSize: fileSize,
            fileMTime: fileMTime,
            infoMTime: sidecars.infoMTime,
            infoSize: sidecars.infoSize,
            duration: parsed?.duration ?? container.duration,
            uploader: nonempty(parsed?.uploader) ?? nonempty(container.artist) ?? "",
            channel: nonempty(parsed?.channel) ?? nonempty(container.channel) ?? nonempty(container.artist) ?? "",
            uploadDate: parsed?.uploadDate ?? container.uploadDate,
            videoDescription: about,
            videoID: videoID,
            webpageURL: webpage,
            extractor: parsed?.extractor,
            tags: parsed?.tags ?? [],
            playlist: parsed?.playlist ?? "",
            viewCount: parsed?.viewCount,
            thumbnailPath: sidecars.thumbnailURL.flatMap { indexPath($0.path) },
            hasInfoJSON: parsed != nil,
            metadataVersion: ContainerTags.metadataVersion
        )
    }

    private static func nonempty(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readText(_ url: URL, maxBytes: Int) -> String? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), data.count <= maxBytes else {
            return nil
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .isoLatin1)
    }

    private static func same(_ lhs: FileFingerprint, _ rhs: FileFingerprint) -> Bool {
        lhs.metadataVersion == rhs.metadataVersion
            && lhs.fileSize == rhs.fileSize
            && lhs.infoSize == rhs.infoSize
            && abs(lhs.fileMTime - rhs.fileMTime) < 0.001
            && abs(lhs.infoMTime - rhs.infoMTime) < 0.001
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
