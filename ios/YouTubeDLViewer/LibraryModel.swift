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

enum LibraryPresentation {
    case scanning
    case noMatches
    case filteredEmpty
    case noVideos
    case videos
}

/// The library open on this device. The index server has the catalog, the thumbnails, and the video files.
/// This app only asks for them by video id.
@MainActor
@Observable
final class LibraryModel {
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
    var sharedArchivePath: String?
    var catalogMatches: [AppDataCatalog.Entry] = []
    var identityChoices: [AppDataCatalog.Entry]?
    /// Bumps when a picture may have changed without its path changing.
    private(set) var thumbnailEpoch = 0
    var isScanning = false
    var scanProgress: ScanProgress?
    var libraryCount = 0
    var favoriteCount = 0
    var recentCount = 0
    var lastScan: Date?
    var statusBanner: String?
    var errorMessage: String?
    /// Videos the last rescan kept although their files are gone, waiting for an answer.
    var missingVideos: Int?
    /// The server's setting. Nil until the app connects, and with a server that does not keep it yet.
    private(set) var includeSubfolders: Bool?
    var indexServerURL = ""
    var indexTokenIsSet = false
    var indexReady = false
    var indexConnected = false
    var serverKeyConfigured = false
    var collections: [VideoCollection] = []
    var collectionTag: String?
    var groupingCompleted = 0
    var groupingTotal = 0
    var groupingRunning = false
    var groupingNote: String?
    var groupingDetail: String?
    var showSettings = false
    var showCollections = false
    var playerExpanded = false
    var playingVideoID: Int64?
    var didStart = false
    private var playGeneration = 0

    let player = LibraryPlayer()

    private var store: RemoteIndex?
    private var scanGeneration = 0
    private var scanSession: ScanSession?
    private var libraryToken = 0
    private var detailGeneration = 0
    private var reloadWanted = false
    private var reloadTask: Task<Void, Never>?
    private var lastNoted: [Int64: WatchProgress] = [:]
    private var startupDatabasePath: String?
    private var startupSnapshot: StartupSnapshot?
    private var groupingTask: Task<Void, Never>?
    private var groupingToken = 0
    private var subfolderSave: Task<Void, Never>?

    init() {
        UserDefaults.standard.register(defaults: ["libraryLayout": LibraryLayout.grid.rawValue])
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
        indexServerURL = UserDefaults.standard.string(forKey: IndexSettings.urlKey) ?? ""
        indexTokenIsSet = IndexSettings.token() != nil
        player.onSample = { [weak self] id, progress in
            await self?.notePlayback(videoID: id, progress: progress)
        }
        player.onContinue = { [weak self] id, position in
            self?.continuePlayback(id: id, from: position)
        }
        player.onPlaybackError = { [weak self] message in
            self?.errorMessage = message
        }
    }

    var folderTitle: String {
        guard let name = sharedArchivePath.map({ ($0 as NSString).lastPathComponent }), !name.isEmpty else { return "YouTube DL Viewer" }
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
        return "Not scanned yet"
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
        ShareSettings.forget()
        await connect()
        didStart = true
    }

    func saveIndexServer(url: String, token: String) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = typed.isEmpty ? (IndexSettings.token() ?? "") : typed
        IndexSettings.save(url: trimmedURL, token: kept)
        indexServerURL = trimmedURL
        indexTokenIsSet = !kept.isEmpty
        Task { await connect() }
    }

    func setIncludeSubfolders(_ included: Bool) {
        guard let store, let previous = includeSubfolders else { return }
        includeSubfolders = included
        let library = libraryToken
        let earlier = subfolderSave
        subfolderSave = Task {
            await earlier?.value
            do {
                try await store.setIncludeSubfolders(included)
            } catch {
                guard library == libraryToken else { return }
                includeSubfolders = previous
                errorMessage = error.localizedDescription
            }
        }
    }

    func chooseLibrary(_ entry: AppDataCatalog.Entry) async {
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the library."
            return
        }
        await prepareForNewLibrary()
        await openRemote(entry)
    }

    /// `confirmedRemovals` is how many missing videos the user agreed to remove. The server removes them from the
    /// library. No file is touched.
    func rescan(confirmedRemovals: Int? = nil) {
        guard store != nil, !isScanning else { return }
        stopWatchingGrouping()
        scanGeneration += 1
        let generation = scanGeneration
        let session = ScanSession()
        scanSession = session
        isScanning = true
        scanProgress = .empty
        statusBanner = nil
        let started = Date()
        Task {
            await self.performScan(generation: generation, started: started, confirmedRemovals: confirmedRemovals)
        }
    }

    func stopScan() {
        scanSession?.cancel()
        scanGeneration += 1
        isScanning = false
        scanProgress = nil
        let store = store
        Task { try? await store?.stopRescan() }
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
        guard let path = rows.first(where: { $0.id == id })?.path ?? (detail?.id == id ? detail?.path : nil) else { return }
        let resume = resumeTime(for: id, fromStart: fromStart)
        do {
            guard try await stream(id: id, path: path, resume: resume, generation: generation) else { return }
            playingVideoID = id
            playerExpanded = false
            noteViewed(id)
        } catch {
            guard generation == playGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// The stream broke off, such as when the server restarted. The server needs a new ticket for the same video.
    private func continuePlayback(id: Int64, from position: TimeInterval) {
        guard let path = player.path else { return }
        playGeneration += 1
        let generation = playGeneration
        Task {
            do {
                _ = try await stream(id: id, path: path, resume: position, generation: generation)
            } catch {
                guard generation == playGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    /// False when something else was played or stopped while the server was answering.
    private func stream(id: Int64, path: String, resume: TimeInterval?, generation: Int) async throws -> Bool {
        guard let store, let base = IndexSettings.url() else {
            throw StoreError(message: "The index server isn't available, so this video can't be played.")
        }
        let ticket = try await store.playbackTicket(videoID: id)
        guard generation == playGeneration else { return false }
        guard let url = NetworkPlayback.mediaURL(baseURL: base, ticket: ticket) else {
            throw StoreError(message: "Couldn't play that video.")
        }
        player.play(videoID: id, url: url, path: path, resume: resume)
        return true
    }

    func thumbnailPath(videoID: Int64) -> String? {
        rows.first { $0.id == videoID }?.thumbnailPath ?? (detail?.id == videoID ? detail?.thumbnailPath : nil)
    }

    func thumbnailData(videoID: Int64) async -> Data? {
        guard let store else { return nil }
        return try? await store.thumbnailData(videoID: videoID)
    }

    /// Loads the pictures again. A scan can find a different image at the same path.
    private func forgetThumbnails() {
        ThumbnailCache.shared.removeAll()
        thumbnailEpoch += 1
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

    func stopPlayback() {
        playGeneration += 1
        player.stop()
        playingVideoID = nil
        playerExpanded = false
    }

    func checkpointPlayback() {
        player.checkpoint()
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await store?.flush()
        }
    }

    func mark(ids: Set<Int64>, watched: Bool) {
        let progress = watched ? WatchRules.markWatched() : WatchRules.markUnwatched()
        Task {
            guard let store else { return }
            do {
                for id in ids {
                    try await store.setWatch(videoID: id, progress: progress)
                    lastNoted[id] = progress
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

    func webpageURL(for row: VideoListRow) -> URL? {
        guard let raw = row.webpageURL else { return nil }
        return URL(string: raw)
    }

    func groupSubjectsNow() {
        stopWatchingGrouping()
        watchSubjectGrouping(start: true)
    }

    func stopGroupingSubjects() {
        stopWatchingGrouping()
        groupingNote = "Grouping stopped. Subjects already saved stay on the index server."
        let store = store
        Task { try? await store?.stopGrouping() }
    }

    private func connect() async {
        await prepareForNewLibrary()
        guard let base = IndexSettings.url(), let token = IndexSettings.token() else {
            indexReady = false
            indexConnected = false
            statusBanner = "Add the index server in Settings."
            return
        }
        indexServerURL = base.absoluteString
        let savedDatabase = UserDefaults.standard.string(forKey: IndexSettings.databaseKey)
        do {
            let catalog = try await IndexDirectory.catalog(baseURL: base, token: token)
            catalogMatches = catalog.libraries
            if let savedDatabase, let match = catalog.libraries.first(where: { $0.database == savedDatabase }) {
                await openRemote(match)
            } else if catalog.libraries.count == 1, let only = catalog.libraries.first {
                await openRemote(only)
            } else if catalog.libraries.isEmpty {
                indexReady = false
                indexConnected = false
                statusBanner = "The index server has no library yet. Add one from the Mac."
            } else {
                identityChoices = catalog.libraries
                indexReady = false
                indexConnected = false
            }
        } catch {
            await showOfflineSnapshot(base: base, database: savedDatabase, error: error)
        }
    }

    private func openRemote(_ entry: AppDataCatalog.Entry) async {
        identityChoices = nil
        guard let base = IndexSettings.url(), let token = IndexSettings.token() else {
            indexReady = false
            indexConnected = false
            statusBanner = "Add the index server in Settings."
            return
        }
        UserDefaults.standard.set(entry.database, forKey: IndexSettings.databaseKey)
        let snapshotKey = IndexSettings.snapshotKey(base: base, database: entry.database)
        startupDatabasePath = snapshotKey
        if let snapshot = StartupCache.load(databasePath: snapshotKey) {
            applyStartupSnapshot(snapshot)
        }
        let remote = RemoteIndex(baseURL: base, token: token, database: entry.database)
        store = remote
        do {
            let info = try await remote.info()
            sharedArchivePath = info.archivePath
            serverKeyConfigured = info.keyConfigured
            includeSubfolders = info.includeSubfolders
            if !catalogMatches.contains(where: { $0.database == info.database }) {
                catalogMatches.append(
                    AppDataCatalog.Entry(
                        archivePath: info.archivePath,
                        database: info.database,
                        playbackURL: info.playbackURL
                    )
                )
            }
            indexConnected = true
            indexReady = true
        } catch {
            store = nil
            indexConnected = false
            await showOfflineSnapshot(base: base, database: entry.database, error: error)
            return
        }
        if await startupSnapshotIsCurrent() {
            watchSubjectGrouping()
            if libraryCount == 0, !isScanning { rescan() }
            return
        }
        await reloadAndWait()
        await refreshCollections()
        await captureStartupSnapshot()
        watchSubjectGrouping()
        if libraryCount == 0, !isScanning { rescan() }
    }

    private func showOfflineSnapshot(base: URL, database: String?, error: Error) async {
        store = nil
        indexConnected = false
        if let database {
            let key = IndexSettings.snapshotKey(base: base, database: database)
            if let snapshot = StartupCache.load(databasePath: key) {
                startupDatabasePath = key
                applyStartupSnapshot(snapshot)
                if let root = snapshot.scan.rootPath, !root.isEmpty {
                    sharedArchivePath = root
                }
                indexReady = true
                statusBanner = "The index server isn't available. Showing the library from the last time it opened. Changes from this session are not saved."
                return
            }
        }
        indexReady = false
        rows = []
        libraryCount = 0
        errorMessage = error.localizedDescription
        statusBanner = error.localizedDescription
    }

    /// A server that does not keep the setting needs it with each rescan.
    private var subfoldersForOlderServer: Bool? {
        guard includeSubfolders == nil else { return nil }
        return UserDefaults.standard.object(forKey: "includeSubfolders") as? Bool ?? true
    }

    private func performScan(generation: Int, started: Date, confirmedRemovals: Int?) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
                self.watchSubjectGrouping()
            }
        }
        guard let store else { return }
        await subfolderSave?.value
        do {
            _ = try await store.startRescan(
                includeSubfolders: subfoldersForOlderServer,
                confirmedRemovals: confirmedRemovals
            )
            while scanGeneration == generation {
                let status = try await store.rescanStatus()
                guard scanGeneration == generation else { return }
                if let progress = status.progress {
                    consume(progress, generation: generation)
                }
                if !status.running {
                    if let summary = status.summary, summary.canConfirmRemoval {
                        statusBanner = Self.banner(for: summary, started: started)
                    } else if let message = status.error, !message.isEmpty {
                        errorMessage = message
                    } else if let summary = status.summary {
                        statusBanner = Self.banner(for: summary, started: started)
                    }
                    forgetThumbnails()
                    await reloadAndWait()
                    guard scanGeneration == generation else { return }
                    await refreshCollections()
                    await captureStartupSnapshot()
                    if let selectedID {
                        await loadDetail(id: selectedID)
                    }
                    // Asked last, because the answer can start another rescan.
                    if scanGeneration == generation, let summary = status.summary, summary.canConfirmRemoval {
                        missingVideos = summary.withheld
                    }
                    return
                }
                try await Task.sleep(nanoseconds: 400_000_000)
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
        stopWatchingGrouping()
        scanGeneration += 1
        scanSession?.cancel()
        isScanning = false
        scanProgress = nil
        if let sample = player.currentSample() {
            await notePlayback(videoID: sample.0, progress: sample.1)
        }
        playGeneration += 1
        player.tearDown()
        playingVideoID = nil
        playerExpanded = false
        lastNoted = [:]
        includeSubfolders = nil
        missingVideos = nil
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
        forgetThumbnails()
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
            try await reloadSubjectCollections()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reloadSubjectCollections() async throws {
        guard let store else { return }
        let library = libraryToken
        let listed = try await store.subjectCollections()
        guard library == libraryToken else { return }
        collections = listed
        if let collectionTag, !listed.contains(where: { $0.tag == collectionTag }) {
            self.collectionTag = nil
            scheduleReload()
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

    private func notePlayback(videoID: Int64, progress: WatchProgress) async {
        guard let store else { return }
        if let previous = lastNoted[videoID],
           previous.status == progress.status,
           abs(previous.position - progress.position) < 5 {
            return
        }
        do {
            try await store.setWatch(videoID: videoID, progress: progress)
        } catch {
            return
        }
        lastNoted[videoID] = progress
        if let index = rows.firstIndex(where: { $0.id == videoID }) {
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
        if var current = detail, current.id == videoID {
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

    /// Shows how far the server is. Only Group Subjects asks it to start.
    private func watchSubjectGrouping(start: Bool = false) {
        guard groupingTask == nil, !isScanning, store != nil else { return }
        let token = groupingToken
        groupingTask = Task { await self.watchGrouping(token: token, start: start) }
    }

    private func stopWatchingGrouping() {
        groupingToken += 1
        groupingTask?.cancel()
        groupingTask = nil
        groupingRunning = false
    }

    private func watchGrouping(token: Int, start: Bool) async {
        defer {
            if token == groupingToken {
                groupingRunning = false
                groupingTask = nil
            }
        }
        guard let store else { return }
        var lastAssigned: Int?
        var wasRunning = false
        do {
            if start { _ = try await store.startGrouping() }
            while !Task.isCancelled && token == groupingToken {
                let status = try await store.groupingStatus()
                guard token == groupingToken else { return }
                groupingRunning = status.running
                groupingCompleted = status.assigned
                groupingTotal = status.total
                groupingNote = status.note
                groupingDetail = status.detail
                serverKeyConfigured = status.keyConfigured
                if let lastAssigned, status.assigned != lastAssigned {
                    try? await reloadSubjectCollections()
                    if collectionTag != nil { scheduleReload() }
                }
                lastAssigned = status.assigned
                if !status.running { break }
                wasRunning = true
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard wasRunning || start, token == groupingToken else { return }
            // The offline list is saved once, now that the subjects are complete.
            try? await reloadSubjectCollections()
            await captureStartupSnapshot()
        } catch {
            guard token == groupingToken else { return }
            groupingNote = error.localizedDescription
            groupingDetail = nil
        }
    }

    private func applyStartupSnapshot(_ snapshot: StartupSnapshot) {
        startupSnapshot = snapshot
        libraryCount = snapshot.revision.videoCount
        favoriteCount = snapshot.revision.favoriteCount
        recentCount = snapshot.revision.recentCount
        lastScan = snapshot.scan.finishedAt
        collections = snapshot.collections
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard let listed = snapshot.displayedRows(
            watch: watchFilter,
            favoritesOnly: favoritesOnly,
            recentOnly: recentOnly,
            searching: searching,
            collection: collectionTag
        ) else { return }
        rows = listed
        applySort()
    }

    private func startupSnapshotIsCurrent() async -> Bool {
        guard let store, startupDatabasePath != nil, let startupSnapshot else { return false }
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard startupSnapshot.displayedRows(
            watch: watchFilter,
            favoritesOnly: favoritesOnly,
            recentOnly: recentOnly,
            searching: searching,
            collection: collectionTag
        ) != nil else { return false }
        do {
            let revision = try await store.indexRevision()
            return startupSnapshot.matches(revision: revision, databaseSize: revision.stamp)
        } catch {
            return false
        }
    }

    private func captureStartupSnapshot() async {
        guard let store, let startupDatabasePath else { return }
        do {
            let listed = try await store.list(matching: "", scope: .all)
            let revision = try await store.indexRevision()
            let info = try await store.scanInfo()
            let snapshot = StartupSnapshot(
                revision: revision,
                databaseSize: revision.stamp,
                rows: listed,
                collections: collections,
                scan: info
            )
            startupSnapshot = snapshot
            await StartupCache.save(snapshot, databasePath: startupDatabasePath)
        } catch {
            return
        }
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
        if let withheld = summary.withheld {
            return "Scan finished in \(elapsed) · \(updated) updated · \(Format.decimal(Int64(withheld))) missing videos were kept"
        }
        let removed = Format.decimal(Int64(summary.removed))
        return "Scan finished in \(elapsed) · \(updated) updated · \(removed) removed"
    }
}
