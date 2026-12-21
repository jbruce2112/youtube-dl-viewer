import Foundation
import Observation
import YouTubeDLViewerCore

enum LibraryLayout: String, CaseIterable, Identifiable {
    case list
    case grid
    var id: String { rawValue }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case date
    case title
    case channel
    case duration
    case size
    case progress

    var id: String { rawValue }

    var label: String {
        switch self {
        case .date: "Date"
        case .title: "Title"
        case .channel: "Channel"
        case .duration: "Duration"
        case .size: "Size"
        case .progress: "Progress"
        }
    }
}

enum FolderRequest: String, Identifiable {
    case videos
    case appData
    var id: String { rawValue }
}

enum IndexIdentity: Equatable {
    case local
    case shared(String)
}

enum LibraryPresentation {
    case scanning
    case noMatches
    case filteredEmpty
    case noVideos
    case videos
}

/// The library open on this device. Video bytes are read from `mediaRoot`. Rows keep `indexRoot`,
/// which is the Mac archive path when the shared catalog matches this folder.
@MainActor
@Observable
final class LibraryModel {
    private enum Key {
        static let libraryPath = "libraryPath"
        static let libraryBookmark = "libraryBookmark"
        static let appDataPath = "appDataPath"
        static let appDataBookmark = "appDataBookmark"
        static let identityPrefix = "indexIdentity."
    }

    var rows: [VideoListRow] = []
    var selectedID: Int64?
    var detail: VideoDetail?
    var searchText = ""
    var searchScope: SearchScope
    var watchFilter: WatchFilter
    var favoritesOnly: Bool
    var recentOnly: Bool
    var layout: LibraryLayout
    var sort: LibrarySort
    var sortAscending: Bool
    var mediaRoot: URL?
    var indexRoot: String?
    var sharedArchivePath: String?
    var catalogMatches: [AppDataCatalog.Entry] = []
    var identityChoices: [AppDataCatalog.Entry]?
    var folderMissing = false
    var isScanning = false
    var scanProgress: ScanProgress?
    var libraryCount = 0
    var favoriteCount = 0
    var recentCount = 0
    var lastScan: Date?
    var statusBanner: String?
    var errorMessage: String?
    var appDataURL: URL
    var appDataIsDefault: Bool
    var collections: [VideoCollection] = []
    var collectionTag: String?
    var groupingCompleted = 0
    var groupingTotal = 0
    var groupingRunning = false
    var groupingNote: String?
    var groupingDetail: String?
    var apiKeyIsSet = false
    var apiKeyFromEnvironment = false
    var smbArchiveRoot = ""
    var smbUsername = ""
    var smbPasswordIsSet = false
    var showSettings = false
    var showCollections = false
    var folderRequest: FolderRequest?
    /// Bumps so the folder picker is a new importer. Reusing one importer drops the second tap.
    var folderPickerID = 0
    /// Path shown on the welcome screen while access to the picked folder is saved off the main thread.
    var setupFolderStatus: String?
    /// Video folder chosen on the first screen. The library stays closed until Open Library.
    var setupVideoURL: URL?
    var playerExpanded = false
    var playingVideoID: Int64?
    var didStart = false
    private var playGeneration = 0

    let player = LibraryPlayer()

    private var store: LibraryStore?
    private var scanGeneration = 0
    private var scanSession: ScanSession?
    private var libraryToken = 0
    private var detailGeneration = 0
    private var reloadWanted = false
    private var reloadTask: Task<Void, Never>?
    private var lastNoted: [String: WatchProgress] = [:]
    private var mediaAccess: URL?
    private var appDataAccess: URL?
    private var groupingTask: Task<Void, Never>?
    private var groupingToken = 0
    private var groupingSuppressed = false
    private var activePick: FolderRequest?
    private var presentingFolderPicker = false
    private var videoPickToken = 0
    private var appDataPickToken = 0
    private var setupVideoBookmark: Data?
    private var setupVideoAccessing = false

    init() {
        UserDefaults.standard.register(defaults: [
            "includeSubfolders": true,
            "libraryLayout": LibraryLayout.grid.rawValue,
        ])
        let scopeRaw = UserDefaults.standard.string(forKey: "searchScope") ?? SearchScope.all.rawValue
        searchScope = SearchScope(rawValue: scopeRaw) ?? .all
        let filterRaw = UserDefaults.standard.string(forKey: "watchFilter") ?? WatchFilter.all.rawValue
        watchFilter = WatchFilter(rawValue: filterRaw) ?? .all
        let savedRecent = UserDefaults.standard.bool(forKey: "recentOnly")
        favoritesOnly = savedRecent ? false : UserDefaults.standard.bool(forKey: "favoritesOnly")
        recentOnly = savedRecent
        let layoutRaw = UserDefaults.standard.string(forKey: "libraryLayout") ?? LibraryLayout.grid.rawValue
        layout = LibraryLayout(rawValue: layoutRaw) ?? .grid
        let sortRaw = UserDefaults.standard.string(forKey: "librarySort") ?? LibrarySort.date.rawValue
        sort = LibrarySort(rawValue: sortRaw) ?? .date
        sortAscending = UserDefaults.standard.object(forKey: "librarySortAscending") as? Bool ?? false
        apiKeyFromEnvironment = APIKeyStore.environmentKey() != nil
        apiKeyIsSet = APIKeyStore.load() != nil
        appDataURL = AppDataStore.defaultRoot()
        appDataIsDefault = true
        player.onSample = { path, progress in
            await self.notePlayback(localPath: path, progress: progress)
        }
        player.onPlaybackError = { message in
            self.errorMessage = message
        }
        refreshSMBPlayback()
    }

    var folderTitle: String {
        guard let name = mediaRoot?.lastPathComponent, !name.isEmpty else { return "YouTube DL Viewer" }
        return name
    }

    var collectionName: String? {
        guard let collectionTag else { return nil }
        return collections.first { $0.tag == collectionTag }?.name ?? collectionTag
    }

    var statusLine: String {
        if isScanning, let scanProgress {
            let videos = Format.decimal(Int64(scanProgress.videosFound))
            let seen = Format.decimal(Int64(scanProgress.seenEntries))
            if scanProgress.currentFile.isEmpty {
                return "Scanning… \(videos) videos · \(seen) items"
            }
            return "Scanning… \(videos) videos · \(scanProgress.currentFile)"
        }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty || watchFilter != .all || collectionTag != nil || favoritesOnly || recentOnly {
            let shown = Format.decimal(Int64(rows.count))
            let total = Format.decimal(Int64(libraryCount))
            if let collectionName, trimmed.isEmpty, watchFilter == .all, !favoritesOnly, !recentOnly {
                return "\(shown) in \(collectionName)"
            }
            if trimmed.isEmpty, recentOnly, watchFilter == .all, collectionTag == nil {
                return "\(shown) recent · \(total) in the library"
            }
            if trimmed.isEmpty, recentOnly, collectionTag == nil {
                return "\(shown) recent · \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            if trimmed.isEmpty, favoritesOnly, watchFilter == .all, collectionTag == nil {
                return "\(shown) favorites · \(total) in the library"
            }
            if trimmed.isEmpty, favoritesOnly, watchFilter == .all, let collectionName {
                return "\(shown) favorites in \(collectionName)"
            }
            if trimmed.isEmpty, favoritesOnly {
                return "\(shown) favorites · \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            if trimmed.isEmpty {
                return "\(shown) \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            let noun = searchScope == .all ? "matches" : "\(searchScope.label.lowercased()) matches"
            if recentOnly, watchFilter == .all, collectionTag == nil {
                return "\(shown) \(noun) · recent · \(total) in the library"
            }
            if recentOnly, collectionTag == nil {
                return "\(shown) \(noun) · recent · \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            if watchFilter == .all, collectionTag == nil, !favoritesOnly {
                return "\(shown) \(noun) · \(total) in the library"
            }
            if favoritesOnly, watchFilter == .all {
                return "\(shown) \(noun) · favorites · \(total) in the library"
            }
            if favoritesOnly {
                return "\(shown) \(noun) · favorites · \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            return "\(shown) \(noun) · \(total) in the library"
        }
        if let statusBanner { return statusBanner }
        if let lastScan {
            let indexed = "Indexed \(lastScan.formatted(.relative(presentation: .named)))"
            if sharedArchivePath != nil { return "\(indexed) · shared index" }
            return indexed
        }
        if mediaRoot != nil { return "Not scanned yet" }
        return "Choose a folder to begin"
    }

    var presentation: LibraryPresentation {
        if !rows.isEmpty { return .videos }
        if isScanning { return .scanning }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noMatches }
        if (collectionTag != nil || watchFilter != .all || favoritesOnly || recentOnly) && libraryCount > 0 { return .filteredEmpty }
        return .noVideos
    }

    var showsMiniPlayer: Bool {
        player.isActive && playingVideoID != nil && playingVideoID != selectedID && !playerExpanded
    }

    func startup() async {
        guard !didStart else { return }
        didStart = true
        if let override = Self.libraryOverride() {
            appDataURL = AppDataStore.defaultRoot()
            appDataIsDefault = true
            await openLibrary(override, bookmark: nil, alreadyAccessing: false, forceLocal: true)
            return
        }
        restoreAppData()
        guard let library = BookmarkStore.resolve(dataKey: Key.libraryBookmark, pathKey: Key.libraryPath) else { return }
        let accessing = library.startAccessingSecurityScopedResource()
        await openLibrary(library, bookmark: nil, alreadyAccessing: accessing, forceLocal: false)
    }

    func beginPick(_ request: FolderRequest) {
        activePick = request
        showCollections = false
        if showSettings {
            showSettings = false
            Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard self.activePick == request else { return }
                self.presentFolderPicker(request)
            }
        } else {
            presentFolderPicker(request)
        }
    }

    /// The picker only appears on a rising edge, and a second tap on the same importer does nothing.
    private func presentFolderPicker(_ request: FolderRequest) {
        folderRequest = nil
        presentingFolderPicker = false
        folderPickerID += 1
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard self.activePick == request else { return }
            self.presentingFolderPicker = true
            self.folderRequest = request
            try? await Task.sleep(for: .milliseconds(500))
            if self.activePick == request {
                self.presentingFolderPicker = false
            }
        }
    }

    /// SwiftUI writes `false` while it is still presenting. Ignoring that write keeps the picker on screen.
    func setFolderImporterPresented(_ presented: Bool) {
        guard !presented, !presentingFolderPicker else { return }
        folderRequest = nil
    }

    func completePick(_ result: Result<[URL], Error>) {
        let request = activePick
        activePick = nil
        presentingFolderPicker = false
        folderRequest = nil
        switch result {
        case .failure(let error):
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain, ns.code == NSUserCancelledError { return }
            errorMessage = error.localizedDescription
        case .success(let urls):
            guard let url = urls.first, let request else { return }
            let token: Int
            switch request {
            case .videos:
                videoPickToken += 1
                token = videoPickToken
                if mediaRoot == nil {
                    setupFolderStatus = url.path
                }
            case .appData:
                appDataPickToken += 1
                token = appDataPickToken
            }
            Task {
                // Bookmarking a Files-provider folder waits on the file provider, which needs the main thread.
                // Doing that work here froze the welcome screen, so the app-data button never ran.
                let prepared = await Self.preparePickedFolder(url)
                switch request {
                case .videos:
                    guard token == self.videoPickToken else {
                        if prepared.accessing { url.stopAccessingSecurityScopedResource() }
                        if self.setupFolderStatus == url.path, self.setupVideoURL == nil {
                            self.setupFolderStatus = nil
                        }
                        return
                    }
                    if self.mediaRoot == nil {
                        self.setupFolderStatus = nil
                        self.holdSetupVideo(url, bookmark: prepared.bookmark, alreadyAccessing: prepared.accessing)
                    } else {
                        await self.openLibrary(url, bookmark: prepared.bookmark, alreadyAccessing: prepared.accessing, forceLocal: false)
                    }
                case .appData:
                    guard token == self.appDataPickToken else {
                        if prepared.accessing { url.stopAccessingSecurityScopedResource() }
                        return
                    }
                    await self.switchAppData(to: url, bookmark: prepared.bookmark, alreadyAccessing: prepared.accessing)
                }
            }
        }
    }

    private nonisolated static func preparePickedFolder(_ url: URL) async -> (accessing: Bool, bookmark: Data?) {
        await Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            let bookmark = BookmarkStore.data(for: url)
            return (accessing, bookmark)
        }.value
    }

    /// Opens the library with the video folder held on the first screen.
    func openSetupLibrary() async {
        guard let url = setupVideoURL else { return }
        let bookmark = setupVideoBookmark
        let accessing = setupVideoAccessing
        setupVideoURL = nil
        setupVideoBookmark = nil
        setupVideoAccessing = false
        await openLibrary(url, bookmark: bookmark, alreadyAccessing: accessing, forceLocal: false)
    }

    private func holdSetupVideo(_ url: URL, bookmark: Data?, alreadyAccessing: Bool) {
        if let previous = setupVideoURL, previous != url, setupVideoAccessing {
            previous.stopAccessingSecurityScopedResource()
            setupVideoAccessing = false
        }
        if setupVideoURL == url, setupVideoAccessing {
            if alreadyAccessing { url.stopAccessingSecurityScopedResource() }
        } else {
            // Access was started off the main thread. Starting it again here can stall the welcome screen.
            setupVideoAccessing = alreadyAccessing
        }
        setupVideoURL = url
        setupVideoBookmark = bookmark
    }

    func chooseIdentity(_ identity: IndexIdentity) async {
        guard let mediaRoot else { return }
        await finishOpen(mediaRoot, identity: identity, remember: true)
    }

    func useIdentity(_ identity: IndexIdentity) async {
        guard let mediaRoot else { return }
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the index."
            return
        }
        await prepareForNewLibrary()
        await finishOpen(mediaRoot, identity: identity, remember: true)
    }

    func rescan() {
        guard let mediaRoot, store != nil, !isScanning else { return }
        stopSubjectGrouping(suppress: groupingSuppressed)
        scanGeneration += 1
        let generation = scanGeneration
        let session = ScanSession()
        scanSession = session
        isScanning = true
        scanProgress = .empty
        statusBanner = nil
        let started = Date()
        Task {
            await self.performScan(folder: mediaRoot, generation: generation, session: session, started: started)
        }
    }

    func stopScan() {
        scanSession?.cancel()
    }

    func searchChanged() {
        UserDefaults.standard.set(searchScope.rawValue, forKey: "searchScope")
        scheduleReload()
    }

    func watchFilterChanged() {
        UserDefaults.standard.set(watchFilter.rawValue, forKey: "watchFilter")
        scheduleReload()
    }

    func favoritesChanged() {
        UserDefaults.standard.set(favoritesOnly, forKey: "favoritesOnly")
        scheduleReload()
    }

    func recentChanged() {
        UserDefaults.standard.set(recentOnly, forKey: "recentOnly")
        scheduleReload()
    }

    /// Shows every favorited video. A subject selection is cleared so the list is the whole set.
    func showFavorites() {
        favoritesOnly = true
        recentOnly = false
        collectionTag = nil
        showCollections = false
        UserDefaults.standard.set(true, forKey: "favoritesOnly")
        UserDefaults.standard.set(false, forKey: "recentOnly")
        scheduleReload()
    }

    /// Shows the newest played videos. Favorites and the open collection are cleared.
    func showRecent() {
        recentOnly = true
        favoritesOnly = false
        collectionTag = nil
        showCollections = false
        UserDefaults.standard.set(true, forKey: "recentOnly")
        UserDefaults.standard.set(false, forKey: "favoritesOnly")
        scheduleReload()
    }

    func toggleFavorites() {
        if favoritesOnly {
            favoritesOnly = false
            UserDefaults.standard.set(false, forKey: "favoritesOnly")
            scheduleReload()
        } else {
            showFavorites()
        }
    }

    func sortChanged() {
        UserDefaults.standard.set(sort.rawValue, forKey: "librarySort")
        UserDefaults.standard.set(sortAscending, forKey: "librarySortAscending")
        applySort()
    }

    func layoutChanged() {
        UserDefaults.standard.set(layout.rawValue, forKey: "libraryLayout")
    }

    func selectCollection(_ tag: String?) {
        collectionTag = tag
        favoritesOnly = false
        recentOnly = false
        showCollections = false
        UserDefaults.standard.set(false, forKey: "favoritesOnly")
        UserDefaults.standard.set(false, forKey: "recentOnly")
        scheduleReload()
    }

    func clearFilters() {
        searchText = ""
        watchFilter = .all
        favoritesOnly = false
        recentOnly = false
        collectionTag = nil
        UserDefaults.standard.set(watchFilter.rawValue, forKey: "watchFilter")
        UserDefaults.standard.set(false, forKey: "favoritesOnly")
        UserDefaults.standard.set(false, forKey: "recentOnly")
        scheduleReload()
    }

    func loadDetail(id: Int64) async {
        guard let store else { return }
        detailGeneration += 1
        let generation = detailGeneration
        do {
            let loaded = try await store.detail(id: id)
            guard generation == detailGeneration else { return }
            detail = loaded
        } catch {
            guard generation == detailGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    func play(id: Int64, fromStart: Bool) {
        playGeneration += 1
        let generation = playGeneration
        Task { await playNow(id: id, fromStart: fromStart, generation: generation) }
    }

    private func playNow(id: Int64, fromStart: Bool, generation: Int) async {
        let stored = rows.first { $0.id == id }?.path ?? (detail?.id == id ? detail?.path : nil)
        guard let stored else { return }
        let resume = resumeTime(for: id, fromStart: fromStart)
        refreshSuggestedPlayback()
        guard generation == playGeneration else { return }
        if var playback = smbPlayback(storedPath: stored) {
            if let host = playback.url.host, let address = await ShareResolver.ipv4(for: host) {
                playback.url = Self.replacingHost(of: playback.url, with: address) ?? playback.url
            }
            guard generation == playGeneration else { return }
            ThumbnailLoader.setReadingPaused(true)
            do {
                try player.play(
                    url: playback.url,
                    resume: resume,
                    progressPath: stored,
                    smbUser: playback.username,
                    smbPassword: playback.password
                )
                playingVideoID = id
                playerExpanded = false
                noteViewed(id)
            } catch {
                ThumbnailLoader.setReadingPaused(false)
                errorMessage = "Couldn't play that video."
            }
            return
        }
        guard let url = fileURL(storedPath: stored) else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorMessage = "That file isn't available. The archive may be offline."
            folderMissing = true
            return
        }
        ThumbnailLoader.setReadingPaused(true)
        do {
            try player.play(url: url, resume: resume)
            playingVideoID = id
            playerExpanded = false
            noteViewed(id)
        } catch {
            ThumbnailLoader.setReadingPaused(false)
            errorMessage = "Couldn't play that video."
        }
    }

    private static func replacingHost(of url: URL, with host: String) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.host = host
        return components.url
    }

    private func noteViewed(_ id: Int64) {
        Task {
            guard let store else { return }
            do {
                try await store.recordView(videoID: id)
                if recentOnly {
                    await reloadAndWait()
                } else {
                    recentCount = try await store.recentCount()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    var smbPlaybackApplies: Bool {
        guard let indexRoot else { return false }
        return SMBCredentialStore.applies(to: indexRoot)
    }

    /// The network folder the Mac recorded for the open archive. Nil until that Mac build has opened the library.
    var suggestedPlaybackFolder: NetworkFolder? {
        guard let indexRoot else { return nil }
        let normalized = LibraryPath.normalize(indexRoot)
        guard let entry = catalogMatches.first(where: { LibraryPath.normalize($0.archivePath) == normalized }),
              let playback = entry.playbackURL else { return nil }
        return NetworkFolder.parse(playback)
    }

    func refreshSuggestedPlayback() {
        guard let mediaRoot else { return }
        if let matches = try? loadMatches(for: mediaRoot) {
            catalogMatches = matches
        }
    }

    @discardableResult
    func saveSMBPlayback(root: String, username: String, password: String) -> Bool {
        guard let indexRoot else {
            errorMessage = "Open a video folder before saving a playback address."
            return false
        }
        guard let canonical = NetworkPlayback.canonicalRoot(root) else {
            errorMessage = "The playback address needs to look like smb://server/share/folder."
            return false
        }
        do {
            try SMBCredentialStore.save(
                archiveRoot: canonical,
                username: username,
                password: password,
                indexRoot: indexRoot
            )
            errorMessage = nil
            refreshSMBPlayback()
            return true
        } catch {
            errorMessage = "Couldn't save the playback password."
            return false
        }
    }

    func clearSMBPlayback() {
        SMBCredentialStore.clear()
        refreshSMBPlayback()
    }

    func stopPlayback() {
        playGeneration += 1
        ThumbnailLoader.setReadingPaused(false)
        player.stop()
        playingVideoID = nil
        playerExpanded = false
    }

    func checkpointPlayback() {
        player.checkpoint()
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            try? await store?.flush()
        }
    }

    func mark(ids: Set<Int64>, watched: Bool) {
        let progress = watched ? WatchRules.markWatched() : WatchRules.markUnwatched()
        Task {
            guard let store else { return }
            do {
                for id in ids {
                    try await store.setWatch(videoID: id, progress: progress)
                    if let path = rows.first(where: { $0.id == id })?.path {
                        lastNoted[LibraryPath.normalize(path)] = progress
                    }
                    if let index = rows.firstIndex(where: { $0.id == id }) {
                        rows[index].watchStatus = progress.status
                        rows[index].watchPosition = progress.position
                    }
                    if var current = detail, current.id == id {
                        current.watchStatus = progress.status
                        current.watchPosition = progress.position
                        detail = current
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            applySort()
            await reloadAndWait()
            if let selectedID {
                await loadDetail(id: selectedID)
            }
        }
    }

    func setFavorite(ids: Set<Int64>, isFavorite: Bool) {
        Task {
            guard let store else { return }
            do {
                for id in ids {
                    try await store.setFavorite(videoID: id, isFavorite: isFavorite)
                    if let index = rows.firstIndex(where: { $0.id == id }) {
                        if !isFavorite, favoritesOnly {
                            rows.remove(at: index)
                        } else {
                            rows[index].isFavorite = isFavorite
                        }
                    }
                    if var current = detail, current.id == id {
                        current.isFavorite = isFavorite
                        detail = current
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            await reloadAndWait()
            if let selectedID {
                await loadDetail(id: selectedID)
            }
        }
    }

    func thumbnailURL(storedPath: String?) -> URL? {
        guard let storedPath, !storedPath.isEmpty else { return nil }
        return fileURL(storedPath: storedPath)
    }

    private func resumeTime(for id: Int64, fromStart: Bool) -> TimeInterval? {
        if fromStart { return nil }
        if let row = rows.first(where: { $0.id == id }), row.resumePosition > 0 {
            return row.resumePosition
        }
        if detail?.id == id, let position = detail?.resumePosition, position > 0 {
            return position
        }
        return nil
    }

    /// Saved playback settings win. Otherwise Play uses the server the Mac recorded for this archive.
    func playbackArchiveRoot() -> String? {
        let saved = SMBCredentialStore.applies(to: indexRoot ?? "") ? SMBCredentialStore.load()?.archiveRoot : nil
        return NetworkPlayback.playbackRoot(saved: saved, catalog: suggestedPlaybackFolder?.url)
    }

    /// The share address for this file. Nil when this archive has no server address.
    private func smbPlayback(storedPath: String) -> (url: URL, username: String, password: String?)? {
        guard let indexRoot, let root = playbackArchiveRoot() else { return nil }
        guard let relative = LibraryPath.relativePath(filePath: storedPath, rootPath: indexRoot),
              !relative.isEmpty,
              let url = NetworkPlayback.playbackURL(archiveRoot: root, relativePath: relative) else {
            return nil
        }
        let settings = SMBCredentialStore.load()
        let sameArchive = settings.map { LibraryPath.normalize($0.indexRoot) == LibraryPath.normalize(indexRoot) } ?? false
        let sameRoot = settings.flatMap { NetworkPlayback.canonicalRoot($0.archiveRoot) } == root
        if sameArchive, sameRoot, let settings {
            return (url, settings.username, SMBCredentialStore.password())
        }
        return (url, "", nil)
    }

    private func refreshSMBPlayback() {
        let settings = SMBCredentialStore.load()
        smbArchiveRoot = settings?.archiveRoot ?? ""
        smbUsername = settings?.username ?? ""
        smbPasswordIsSet = SMBCredentialStore.password() != nil
    }

    func fileURL(storedPath: String) -> URL? {
        guard let mediaRoot, let indexRoot else { return nil }
        guard let relative = LibraryPath.relativePath(filePath: storedPath, rootPath: indexRoot) else { return nil }
        if relative.isEmpty { return mediaRoot }
        return mediaRoot.appendingPathComponent(relative)
    }

    func webpageURL(for row: VideoListRow) -> URL? {
        guard let raw = row.webpageURL else { return nil }
        return URL(string: raw)
    }

    func saveAPIKey(_ raw: String) {
        do {
            try APIKeyStore.save(raw)
            apiKeyIsSet = APIKeyStore.load() != nil
            apiKeyFromEnvironment = APIKeyStore.environmentKey() != nil
            guard apiKeyIsSet else { return }
            groupingNote = nil
            groupSubjectsNow()
        } catch {
            errorMessage = "Couldn't save the API key. \(error.localizedDescription)"
        }
    }

    func removeAPIKey() {
        APIKeyStore.removeFile()
        apiKeyIsSet = APIKeyStore.load() != nil
        apiKeyFromEnvironment = APIKeyStore.environmentKey() != nil
        guard !apiKeyIsSet else { return }
        stopSubjectGrouping(suppress: true)
        groupingNote = "Add an xAI API key in Settings to group videos by subject."
    }

    func groupSubjectsNow() {
        groupingSuppressed = false
        startSubjectGrouping()
    }

    func stopGroupingSubjects() {
        stopSubjectGrouping(suppress: true)
        groupingNote = "Grouping stopped. Subjects already saved stay in the app data folder."
    }

    func switchAppData(to url: URL, bookmark: Data?, alreadyAccessing: Bool) async {
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the app data folder."
            if alreadyAccessing { url.stopAccessingSecurityScopedResource() }
            return
        }
        let chosen = LibraryPath.normalize(url.path)
        if let videos = mediaRoot ?? setupVideoURL {
            let archive = LibraryPath.normalize(videos.path)
            if chosen == archive || chosen.hasPrefix(archive + "/") {
                errorMessage = "Choose a folder that is not inside the video archive."
                if alreadyAccessing { url.stopAccessingSecurityScopedResource() }
                return
            }
        }
        if chosen == LibraryPath.normalize(AppDataStore.defaultRoot().path) {
            if alreadyAccessing { url.stopAccessingSecurityScopedResource() }
            await useDeviceAppData()
            return
        }
        if chosen == LibraryPath.normalize(appDataURL.path) {
            if alreadyAccessing { url.stopAccessingSecurityScopedResource() }
            return
        }
        let copy: AppDataCopy
        do {
            await prepareForNewLibrary()
            let source = appDataURL
            copy = try await Task.detached {
                try AppDataStore.copyMissingLibraries(from: source, to: url)
            }.value
        } catch {
            errorMessage = "Couldn't copy the index to that folder. \(error.localizedDescription)"
            if let mediaRoot, let indexRoot {
                let identity: IndexIdentity = sharedArchivePath == nil ? .local : .shared(indexRoot)
                await finishOpen(mediaRoot, identity: identity, remember: false)
            }
            return
        }
        appDataAccess?.stopAccessingSecurityScopedResource()
        if alreadyAccessing || url.startAccessingSecurityScopedResource() {
            appDataAccess = url
        }
        if let bookmark {
            UserDefaults.standard.set(bookmark, forKey: Key.appDataBookmark)
        }
        UserDefaults.standard.set(chosen, forKey: Key.appDataPath)
        appDataURL = url
        appDataIsDefault = false
        let notice: String
        if copy.copied > 0 {
            let label = copy.copied == 1 ? "index" : "indexes"
            notice = "App data folder updated. Copied \(copy.copied) \(label) that folder did not already have."
        } else if copy.kept > 0 {
            notice = "App data folder updated. An index already there was left as it is."
        } else {
            notice = "App data folder updated."
        }
        if let mediaRoot {
            await openResolved(mediaRoot, forceLocal: false)
        }
        if store != nil {
            statusBanner = notice
        }
    }

    func useDeviceAppData() async {
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the app data folder."
            return
        }
        await prepareForNewLibrary()
        appDataAccess?.stopAccessingSecurityScopedResource()
        appDataAccess = nil
        UserDefaults.standard.removeObject(forKey: Key.appDataPath)
        UserDefaults.standard.removeObject(forKey: Key.appDataBookmark)
        appDataURL = AppDataStore.defaultRoot()
        appDataIsDefault = true
        if let mediaRoot {
            await openResolved(mediaRoot, forceLocal: false)
        }
        if store != nil {
            statusBanner = "Using the index stored on this iPhone. Progress saved only in the other folder stays there."
        }
    }

    private func openLibrary(_ url: URL, bookmark: Data?, alreadyAccessing: Bool, forceLocal: Bool) async {
        await prepareForNewLibrary()
        // URL is a struct, so a second pick of the same folder is a new value with the same path.
        // Drop the extra security scope when we already hold that folder.
        if mediaAccess == url {
            if alreadyAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        } else {
            mediaAccess?.stopAccessingSecurityScopedResource()
            if !alreadyAccessing {
                _ = url.startAccessingSecurityScopedResource()
            }
            mediaAccess = url
        }
        mediaRoot = url
        if let bookmark {
            UserDefaults.standard.set(bookmark, forKey: Key.libraryBookmark)
            UserDefaults.standard.set(LibraryPath.normalize(url.path), forKey: Key.libraryPath)
        }
        await openResolved(url, forceLocal: forceLocal)
    }

    private func openResolved(_ folder: URL, forceLocal: Bool) async {
        let identity: IndexIdentity
        do {
            guard let decided = try decideIdentity(for: folder, forceLocal: forceLocal) else { return }
            identity = decided
        } catch {
            errorMessage = error.localizedDescription
            statusBanner = error.localizedDescription
            return
        }
        await finishOpen(folder, identity: identity, remember: !forceLocal)
    }

    private func decideIdentity(for folder: URL, forceLocal: Bool) throws -> IndexIdentity? {
        if forceLocal {
            catalogMatches = []
            return .local
        }
        catalogMatches = try loadMatches(for: folder)
        if let saved = savedIdentity(for: folder) {
            if saved == "local" { return .local }
            let normalized = LibraryPath.normalize(saved)
            if catalogMatches.contains(where: { LibraryPath.normalize($0.archivePath) == normalized }) {
                return .shared(normalized)
            }
        }
        if catalogMatches.count == 1 {
            return .shared(LibraryPath.normalize(catalogMatches[0].archivePath))
        }
        if catalogMatches.isEmpty { return .local }
        identityChoices = catalogMatches
        return nil
    }

    private func finishOpen(_ folder: URL, identity: IndexIdentity, remember: Bool) async {
        identityChoices = nil
        if remember {
            storeIdentity(identity, for: folder)
        }
        let root: String
        switch identity {
        case .local:
            root = LibraryPath.normalize(folder.path)
            sharedArchivePath = nil
        case .shared(let path):
            root = LibraryPath.normalize(path)
            sharedArchivePath = root
        }
        indexRoot = root
        folderMissing = !FileManager.default.isReadableFile(atPath: folder.path)
        groupingSuppressed = false
        do {
            let database = try AppDataStore.databasePath(
                archivePath: root,
                root: appDataURL,
                createRoot: appDataIsDefault
            )
            store = try LibraryStore(path: database)
            if case .shared = identity {
                // The entry is already in the shared catalog. Rewriting it from a cached copy can drop playbackURL.
                let listed = catalogMatches.contains { LibraryPath.normalize($0.archivePath) == root }
                if !listed {
                    try? AppDataStore.record(archivePath: root, root: appDataURL, createRoot: appDataIsDefault)
                }
            } else if appDataIsDefault {
                try? AppDataStore.record(archivePath: root, root: appDataURL, createRoot: true)
            }
        } catch {
            errorMessage = error.localizedDescription
            statusBanner = error.localizedDescription
            return
        }
        if folderMissing {
            statusBanner = "The video folder isn't available. Connect the drive, or choose the folder again."
        }
        await reloadAndWait()
        if libraryCount == 0, !folderMissing, !isScanning {
            rescan()
        } else {
            startSubjectGrouping()
            Task { await self.refreshCollections() }
        }
    }

    private func performScan(folder: URL, generation: Int, session: ScanSession, started: Date) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
                self.startSubjectGrouping()
            }
        }
        guard let store, let indexRoot else { return }
        let includeSubfolders = UserDefaults.standard.object(forKey: "includeSubfolders") as? Bool ?? true
        do {
            let summary = try await LibraryScanner.scan(
                root: folder,
                includeSubfolders: includeSubfolders,
                store: store,
                session: session,
                storedRoot: indexRoot,
                progress: { progress in
                    Task { @MainActor in
                        self.consume(progress, generation: generation)
                    }
                }
            )
            guard scanGeneration == generation else { return }
            statusBanner = Self.banner(for: summary, started: started)
            await reloadAndWait()
            guard scanGeneration == generation else { return }
            await refreshCollections()
            if let selectedID {
                await loadDetail(id: selectedID)
            }
        } catch {
            guard scanGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func consume(_ progress: ScanProgress, generation: Int) {
        guard scanGeneration == generation else { return }
        scanProgress = progress
        if progress.wroteRows {
            scheduleReload()
        }
    }

    private func prepareForNewLibrary() async {
        stopSubjectGrouping(suppress: false)
        scanGeneration += 1
        scanSession?.cancel()
        isScanning = false
        scanProgress = nil
        if let sample = player.currentSample() {
            await notePlayback(localPath: sample.0, progress: sample.1)
        }
        player.tearDown()
        playingVideoID = nil
        playerExpanded = false
        lastNoted = [:]
        rows = []
        selectedID = nil
        detail = nil
        detailGeneration += 1
        libraryCount = 0
        lastScan = nil
        collections = []
        collectionTag = nil
        groupingNote = nil
        groupingDetail = nil
        groupingCompleted = 0
        groupingTotal = 0
        statusBanner = nil
        identityChoices = nil
        libraryToken += 1
        await closeStore()
    }

    private func closeStore() async {
        guard let store else { return }
        self.store = nil
        await store.close()
    }

    private func refreshCollections() async {
        guard let store else {
            collections = []
            return
        }
        do {
            try await store.refreshLocalTags()
            let listed = try await store.subjectCollections()
            collections = listed
            if let collectionTag, !listed.contains(where: { $0.tag == collectionTag }) {
                self.collectionTag = nil
                scheduleReload()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func scheduleReload() {
        reloadWanted = true
        guard reloadTask == nil else { return }
        reloadTask = Task {
            while self.reloadWanted {
                self.reloadWanted = false
                try? await Task.sleep(for: .milliseconds(80))
                if self.reloadWanted { continue }
                await self.performReload()
            }
            self.reloadTask = nil
            if self.reloadWanted {
                self.scheduleReload()
            }
        }
    }

    private func reloadAndWait() async {
        scheduleReload()
        while reloadTask != nil {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func performReload() async {
        let token = libraryToken
        let query = searchText
        let scope = searchScope
        let watch = watchFilter
        let collection = collectionTag
        let favorites = favoritesOnly
        let recent = recentOnly
        guard let store else {
            rows = []
            libraryCount = 0
            favoriteCount = 0
            recentCount = 0
            lastScan = nil
            return
        }
        do {
            let listed = try await store.list(
                matching: query,
                scope: scope,
                watch: watch,
                collection: collection,
                favoritesOnly: favorites,
                recentOnly: recent
            )
            let count = try await store.count()
            let favoritesTotal = try await store.favoriteCount()
            let recentTotal = try await store.recentCount()
            let info = try await store.scanInfo()
            guard token == libraryToken else { return }
            guard query == searchText, scope == searchScope, watch == watchFilter,
                  collection == collectionTag, favorites == favoritesOnly, recent == recentOnly else {
                reloadWanted = true
                return
            }
            rows = listed
            applySort()
            libraryCount = count
            favoriteCount = favoritesTotal
            recentCount = recentTotal
            lastScan = info.finishedAt
        } catch {
            guard token == libraryToken else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func applySort() {
        if recentOnly {
            rows.sort { lhs, rhs in
                if lhs.viewedSort == rhs.viewedSort { return lhs.id < rhs.id }
                return lhs.viewedSort > rhs.viewedSort
            }
            return
        }
        let ascending = sortAscending
        rows.sort { lhs, rhs in
            let order: ComparisonResult
            switch self.sort {
            case .date:
                order = Self.compare(lhs.dateSort, rhs.dateSort)
            case .title:
                order = Self.compare(lhs.titleSort, rhs.titleSort)
            case .channel:
                order = Self.compare(lhs.channelSort, rhs.channelSort)
            case .duration:
                order = Self.compare(lhs.durationSort, rhs.durationSort)
            case .size:
                order = Self.compare(lhs.sizeSort, rhs.sizeSort)
            case .progress:
                order = Self.compare(lhs.progressSort, rhs.progressSort)
            }
            if order == .orderedSame { return lhs.id < rhs.id }
            let isAscending = order == .orderedAscending
            return ascending ? isAscending : !isAscending
        }
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }

    private func notePlayback(localPath: String, progress: WatchProgress) async {
        guard let store, let mediaRoot, let indexRoot else { return }
        let stored = LibraryPath.indexedPath(localPath: localPath, readRoot: mediaRoot.path, storedRoot: indexRoot)
            ?? LibraryPath.normalize(localPath)
        let normalized = LibraryPath.normalize(stored)
        do {
            guard try await store.videoID(forPath: normalized) != nil else { return }
            if let previous = lastNoted[normalized],
               previous.status == progress.status,
               abs(previous.position - progress.position) < 5 {
                return
            }
            guard try await store.setWatch(path: normalized, progress: progress) else { return }
        } catch {
            return
        }
        lastNoted[normalized] = progress
        if let index = rows.firstIndex(where: { LibraryPath.normalize($0.path) == normalized }) {
            if matchesFilter(progress.status) {
                rows[index].watchStatus = progress.status
                rows[index].watchPosition = progress.position
                applySort()
            } else {
                rows.remove(at: index)
            }
        } else if matchesFilter(progress.status) {
            scheduleReload()
        }
        if var current = detail, LibraryPath.normalize(current.path) == normalized {
            current.watchStatus = progress.status
            current.watchPosition = progress.position
            detail = current
        }
    }

    private func matchesFilter(_ status: WatchStatus) -> Bool {
        switch watchFilter {
        case .all: true
        case .unfinished: status != .watched
        case .inProgress: status == .inProgress
        case .watched: status == .watched
        }
    }

    private func startSubjectGrouping() {
        guard !groupingSuppressed, groupingTask == nil, !isScanning, mediaRoot != nil, store != nil else { return }
        let token = groupingToken
        groupingTask = Task { await self.runSubjectGrouping(token: token) }
    }

    private func stopSubjectGrouping(suppress: Bool) {
        if suppress { groupingSuppressed = true }
        groupingToken += 1
        groupingTask?.cancel()
        groupingTask = nil
        groupingRunning = false
    }

    private func runSubjectGrouping(token: Int) async {
        defer {
            if token == groupingToken {
                groupingRunning = false
                groupingTask = nil
            }
        }
        guard let store else { return }
        guard APIKeyStore.load() != nil else {
            apiKeyIsSet = false
            groupingNote = "Add an xAI API key in Settings to group videos by subject."
            return
        }
        apiKeyIsSet = true
        groupingRunning = true
        groupingNote = nil
        groupingDetail = nil
        var run = GroupingRun()
        while !Task.isCancelled && token == groupingToken {
            if let progress = try? await store.subjectProgress() {
                groupingCompleted = progress.assigned
                groupingTotal = progress.total
            }
            let batch: [SubjectCandidate]
            do {
                batch = try await nextSubjectBatch(run)
            } catch {
                groupingNote = error.localizedDescription
                groupingDetail = nil
                return
            }
            if batch.isEmpty { break }
            let names = (try? await store.knownSubjectNames(limit: 120)) ?? []
            let body: Data
            do {
                body = try SubjectGrouping.requestBody(videos: batch, existingSubjects: names)
            } catch {
                groupingNote = error.localizedDescription
                groupingDetail = nil
                return
            }
            guard let key = APIKeyStore.load() else {
                apiKeyIsSet = false
                groupingNote = "Add an xAI API key in Settings to group videos by subject."
                groupingDetail = nil
                return
            }
            let outcome = await SubjectGrouper.complete(apiKey: key, body: body)
            if Task.isCancelled || token != groupingToken { return }
            let matched: [SubjectAssignment]
            let busy: Bool
            switch outcome {
            case .assignments(let text):
                let ids = Set(batch.map(\.id))
                matched = SubjectGrouping.assignments(in: text).filter { ids.contains($0.id) }
                busy = false
                if !matched.isEmpty {
                    do {
                        try await store.saveSubjectAssignments(matched, candidates: batch)
                        await refreshCollections()
                        if collectionTag != nil { scheduleReload() }
                    } catch {
                        groupingNote = error.localizedDescription
                        groupingDetail = nil
                        return
                    }
                }
            case .busy(let message):
                matched = []
                busy = true
                groupingDetail = message
            case .unauthorized:
                groupingNote = "The xAI API key was rejected. Check it in Settings."
                groupingDetail = nil
                return
            case .failed(let message):
                if message == "Grouping stopped." { return }
                groupingNote = "Grouping paused. \(message) Subjects already saved stay in the app data folder."
                groupingDetail = nil
                return
            }
            if run.record(batchIDs: batch.map(\.id), matched: matched.count, busy: busy) == .retry {
                if !busy {
                    groupingDetail = "The xAI API returned no subject list. Trying again."
                }
                do {
                    try await Task.sleep(for: .seconds(max(run.waitSeconds, 1)))
                } catch {
                    return
                }
            } else {
                groupingDetail = nil
            }
        }
        guard token == groupingToken else { return }
        if let progress = try? await store.subjectProgress() {
            groupingCompleted = progress.assigned
            groupingTotal = progress.total
        }
        groupingDetail = nil
        groupingNote = SubjectGrouping.finishedNote(
            assigned: groupingCompleted,
            total: groupingTotal,
            deferred: run.deferred.count
        )
    }

    private func nextSubjectBatch(_ run: GroupingRun) async throws -> [SubjectCandidate] {
        guard let store else { return [] }
        var fetchLimit = SubjectGrouping.batchSize
        while true {
            let queue = try await store.subjectQueue(limit: fetchLimit)
            let pending = queue.filter { !run.deferred.contains($0.id) }
            if !pending.isEmpty || queue.count < fetchLimit {
                return Array(pending.prefix(run.limit))
            }
            fetchLimit += SubjectGrouping.batchSize
            if fetchLimit > 4_096 { return [] }
        }
    }

    private func loadMatches(for folder: URL) throws -> [AppDataCatalog.Entry] {
        guard let catalog = try AppDataStore.loadCatalog(root: appDataURL) else { return [] }
        return AppDataStore.archives(matchingFolderName: folder.lastPathComponent, in: catalog)
    }

    private func savedIdentity(for folder: URL) -> String? {
        UserDefaults.standard.string(forKey: Key.identityPrefix + LibraryPath.normalize(folder.path))
    }

    private func storeIdentity(_ identity: IndexIdentity, for folder: URL) {
        let value: String
        switch identity {
        case .local:
            value = "local"
        case .shared(let path):
            value = LibraryPath.normalize(path)
        }
        UserDefaults.standard.set(value, forKey: Key.identityPrefix + LibraryPath.normalize(folder.path))
    }

    private func restoreAppData() {
        guard let saved = BookmarkStore.resolve(dataKey: Key.appDataBookmark, pathKey: Key.appDataPath) else {
            appDataURL = AppDataStore.defaultRoot()
            appDataIsDefault = true
            return
        }
        _ = saved.startAccessingSecurityScopedResource()
        appDataAccess = saved
        appDataURL = saved
        appDataIsDefault = LibraryPath.normalize(saved.path) == LibraryPath.normalize(AppDataStore.defaultRoot().path)
    }

    private static func libraryOverride() -> URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--library"), index + 1 < arguments.count else { return nil }
        let path = arguments[index + 1]
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func banner(for summary: ScanSummary, started: Date) -> String {
        let updated = Format.decimal(Int64(summary.updated))
        if summary.cancelled {
            return "Scan stopped · \(updated) updated"
        }
        let elapsed = Format.elapsed(Date().timeIntervalSince(started))
        if summary.ioErrors > 0 {
            return "Scan finished in \(elapsed) with errors · \(updated) updated. Missing files were left in the index."
        }
        let removed = Format.decimal(Int64(summary.removed))
        return "Scan finished in \(elapsed) · \(updated) updated · \(removed) removed"
    }
}
