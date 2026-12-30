import Foundation
import Observation
import SwiftUI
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
    /// The saved list can't answer this one, and the server is away.
    case serverAway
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
    /// True while tapping a video picks it for the buttons at the bottom instead of opening it.
    private(set) var isChoosing = false
    private var chosenIDs: Set<Int64> = []
    var detail: VideoDetail?
    /// Why the open video's details could not be read.
    private(set) var detailProblem: String?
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
    var indexServerURL = ""
    var indexTokenIsSet = false
    var indexReady = false
    var indexConnected = false
    /// True once the server did not answer, until it does.
    private(set) var isOffline = false
    var serverKeyConfigured = false
    var collections: [VideoCollection] = []
    var collectionTag: String?
    /// Files with sound and no picture. They have a music note where the others have a film frame.
    var soundOnlyVideos: Set<Int64> = []
    var groupingCompleted = 0
    var groupingTotal = 0
    var groupingRunning = false
    var groupingNote: String?
    var groupingDetail: String?
    /// When the server's pause ends. Nil when grouping is not paused.
    var groupingPausedUntil: Double?
    var showSettings = false
    var showCollections = false
    var showLibraryStatus = false
    var playerExpanded = false
    var playingVideoID: Int64?
    private(set) var playingTitle: String?
    var didStart = false
    private var playGeneration = 0

    let player = LibraryPlayer()

    private(set) var store: RemoteIndex?
    private var scanGeneration = 0
    private var scanSession: ScanSession?
    private var libraryToken = 0
    private var detailGeneration = 0
    private var reloadWanted = false
    private var reloadTask: Task<Void, Never>?
    private var lastNoted: [Int64: WatchProgress] = [:]
    /// Progress that is on its way to the server.
    private var savingWatch: [Int64: WatchProgress] = [:]
    /// Nil until a library is open.
    private var unsaved: UnsavedWatches?
    /// Videos that were marked by hand while they were in the player. The player leaves the mark alone until the video
    /// is played again. The value is whether the video was already in its last seconds.
    private var heldMarks: [Int64: Bool] = [:]
    /// The whole list as the server last sent it, so the startup snapshot does not have to download it again.
    private var lastFullList: (revision: IndexRevision, rows: [VideoListRow])?
    private var startupDatabasePath: String?
    private var startupSnapshot: StartupSnapshot?
    private var groupingTask: Task<Void, Never>?
    private var groupingToken = 0
    /// The server's revision when `rows` was read. The startup snapshot can be newer than what is listed.
    private var listedRevision: IndexRevision?
    /// The revision that the pictures and collections were last loaded for. Nil until the library has opened.
    private var shownRevision: IndexRevision?
    private var changeCheck: Task<Void, Never>?
    private var changeTimer: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var startupSaveTask: Task<Void, Never>?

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
        player.floating.onRestore = { [weak self] in
            await self?.showPlayingVideo() ?? false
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
        if collectionTag != nil && isOffline { return .serverAway }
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
        guard changeTimer == nil else { return }
        changeTimer = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                checkForChanges()
            }
        }
    }

    func cameToFront() {
        guard didStart else { return }
        reconnectNow()
        checkForChanges()
    }

    /// The server rescans by itself, and other devices change the library too. This asks for its revision, which
    /// is one small request, and reads the list again only when that shows a change.
    private func checkForChanges() {
        guard changeCheck == nil, shownRevision != nil, !isScanning else { return }
        changeCheck = Task {
            await performChangeCheck()
            changeCheck = nil
        }
    }

    private func performChangeCheck() async {
        guard let store else { return }
        let library = libraryToken
        // Otherwise the list would come back with an older place than the one that was reached here.
        await saveWaitingWatches()
        // An unreachable server is asked again next time.
        guard let info = try? await store.info() else { return }
        guard library == libraryToken, !isScanning, let shownRevision else { return }
        lastScan = info.scan.finishedAt
        let revision = info.revision
        let newVideos = revision.hasOtherVideos(than: shownRevision)
        let newSubjects = newVideos || revision.newestAssignment != shownRevision.newestAssignment
            || revision.newestTagFetch != shownRevision.newestTagFetch
        let newList = listedRevision.map {
            revision.hasOtherList(than: $0) || revision.newestThumbnailFetch != $0.newestThumbnailFetch
        } ?? true
        if newVideos { forgetThumbnails() }
        if newList {
            await reloadAndWait()
            if let selectedID { await loadDetail(id: selectedID) }
        }
        if newSubjects { try? await reloadSubjectCollections() }
        guard library == libraryToken, !isScanning else { return }
        if newList || newSubjects {
            self.shownRevision = revision
            await captureStartupSnapshot()
        }
        watchSubjectGrouping()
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

    func chooseLibrary(_ entry: AppDataCatalog.Entry) async {
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the library."
            return
        }
        let attempt = await prepareForNewLibrary()
        await openRemote(entry, attempt: attempt)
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
        let generation = scanGeneration
        Task {
            _ = try? await store?.stopRescan()
            guard generation == scanGeneration, store != nil else { return }
            await reloadAndWait()
            guard generation == scanGeneration else { return }
            await captureStartupSnapshot()
            watchSubjectGrouping()
        }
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
        detailProblem = nil
        do {
            let loaded = try await store.detail(id: id)
            guard generation == detailGeneration else { return }
            detail = loaded
            // Its file is gone and a rescan dropped it.
            if loaded == nil, selectedID == id { selectedID = nil }
        } catch {
            guard generation == detailGeneration else { return }
            if detail?.id == id {
                errorMessage = error.localizedDescription
            } else {
                // The video's own screen has nothing else to show.
                detailProblem = error.localizedDescription
            }
        }
    }

    func play(id: Int64, fromStart: Bool) {
        playGeneration += 1
        let generation = playGeneration
        Task { await playNow(id: id, fromStart: fromStart, generation: generation) }
    }

    private func playNow(id: Int64, fromStart: Bool, generation: Int) async {
        let row = listedRow(id)
        let opened = detail?.id == id ? detail : nil
        guard let path = row?.path ?? opened?.path else { return }
        do {
            let resume = fromStart ? nil : try await resumeTime(for: id)
            guard try await stream(id: id, path: path, resume: resume, generation: generation) else { return }
            heldMarks[id] = nil
            playingVideoID = id
            playingTitle = row?.title ?? opened?.title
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

    /// Every video in the library, whatever the search and the filters leave in `rows`.
    var allVideos: [VideoListRow] { startupSnapshot?.rows ?? [] }

    /// Changes whenever `allVideos` does.
    var allVideosRevision: IndexRevision? { startupSnapshot?.revision }

    /// A video that a filter hides can still be played, such as from another screen.
    private func listedRow(_ id: Int64) -> VideoListRow? {
        rows.first { $0.id == id } ?? startupSnapshot?.rows.first { $0.id == id }
    }

    func thumbnailPath(videoID: Int64) -> String? {
        listedRow(videoID)?.thumbnailPath ?? (detail?.id == videoID ? detail?.thumbnailPath : nil)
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
        let date = Date()
        Task {
            await apply(.viewed(date), to: [id]) { store in
                try await store.recordView(videoID: id, at: date)
            }
        }
    }

    /// Opens the playing video's screen, for the small window to grow back into.
    private func showPlayingVideo() async -> Bool {
        guard let playingVideoID else { return false }
        guard !playerExpanded else { return true }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showSettings = false
            showCollections = false
            showLibraryStatus = false
            selectedID = playingVideoID
        }
        // The screen needs a moment to lay itself out before iOS moves the picture into it.
        try? await Task.sleep(for: .milliseconds(100))
        return true
    }

    func stopPlayback() {
        playGeneration += 1
        player.stop()
        playingVideoID = nil
        playingTitle = nil
        playerExpanded = false
    }

    func checkpointPlayback() {
        player.checkpoint()
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            await store?.flush()
            await flushStartupSave()
        }
    }

    /// The picked videos that are in the list now. A search or filter can hide a picked video, and a hidden one is left alone.
    var chosenRows: [VideoListRow] {
        chosenIDs.isEmpty ? [] : rows.filter { chosenIDs.contains($0.id) }
    }

    func isChosen(_ id: Int64) -> Bool {
        isChoosing && chosenIDs.contains(id)
    }

    func startChoosing() {
        chosenIDs = []
        isChoosing = true
    }

    func stopChoosing() {
        isChoosing = false
        chosenIDs = []
    }

    /// A tap on a video in the list or grid.
    func tap(_ id: Int64) {
        guard isChoosing else {
            selectedID = id
            return
        }
        if chosenIDs.remove(id) == nil { chosenIDs.insert(id) }
    }

    func chooseAll() {
        chosenIDs = Set(rows.map(\.id))
    }

    func chooseNone() {
        chosenIDs = []
    }

    func markChosen(watched: Bool) {
        let ids = Set(chosenRows.map(\.id))
        stopChoosing()
        guard !ids.isEmpty else { return }
        mark(ids: ids, watched: watched)
    }

    func setChosenFavorite(_ isFavorite: Bool) {
        let ids = Set(chosenRows.map(\.id))
        stopChoosing()
        guard !ids.isEmpty else { return }
        setFavorite(ids: ids, isFavorite: isFavorite)
    }

    func mark(ids: Set<Int64>, watched: Bool) {
        let progress = watched ? WatchRules.markWatched() : WatchRules.markUnwatched()
        if let playing = playingVideoID, ids.contains(playing), !player.hasEnded {
            heldMarks[playing] = player.currentSample()?.1.status == .watched
        }
        Task {
            await apply(.watch(progress), to: ids) { store in
                do {
                    for id in ids {
                        try await store.setWatch(videoID: id, progress: progress)
                        // A place that is still waiting to be saved is older than this.
                        self.unsaved?.forget(String(id))
                        self.lastNoted[id] = progress
                    }
                } catch {
                    for id in ids { self.heldMarks[id] = nil }
                    throw error
                }
            }
        }
    }

    func setFavorite(ids: Set<Int64>, isFavorite: Bool) {
        Task {
            await apply(.favorite(isFavorite), to: ids) { store in
                for id in ids {
                    try await store.setFavorite(videoID: id, isFavorite: isFavorite)
                }
            }
        }
    }

    /// Stores a change on the server and shows it here. The whole list is read again only when the server's revision
    /// says that something else changed too, such as from another device.
    private func apply(
        _ change: LibraryChange,
        to ids: Set<Int64>,
        write: (RemoteIndex) async throws -> Void
    ) async {
        guard let store, !ids.isEmpty else { return }
        let library = libraryToken
        let before = try? await store.indexRevision()
        var stored = true
        do {
            try await write(store)
        } catch {
            errorMessage = error.localizedDescription
            stored = false
        }
        guard library == libraryToken else { return }
        if stored { showInDetail(change, for: ids) }
        let after = try? await store.indexRevision()
        guard library == libraryToken else { return }
        if stored, let before, let after,
           let snapshot = startupSnapshot?.caughtUp(with: before)
               .applying(change, to: ids, before: before, after: after) {
            startupSnapshot = snapshot
            scheduleStartupSave()
            if let listedRevision, !before.hasOtherList(than: listedRevision) { self.listedRevision = after }
            favoriteCount = after.favoriteCount
            recentCount = after.recentCount
            await show(change, for: ids)
            return
        }
        await reloadAndWait()
        if !stored, let selectedID { await loadDetail(id: selectedID) }
        await captureStartupSnapshot()
    }

    private func show(_ change: LibraryChange, for ids: Set<Int64>) async {
        // A row that is not listed may belong there now, and Recent has its own order and length.
        var isView = false
        if case .viewed = change { isView = true }
        guard isView ? !recentOnly : ids.isSubset(of: Set(rows.map(\.id))) else {
            await reloadAndWait()
            return
        }
        guard !isView else { return }
        var listed = rows
        for index in listed.indices where ids.contains(listed[index].id) {
            switch change {
            case .watch(let progress):
                listed[index].watchStatus = progress.status
                listed[index].watchPosition = progress.position
            case .favorite(let isFavorite):
                listed[index].isFavorite = isFavorite
            case .viewed:
                break
            }
        }
        listed.removeAll {
            ids.contains($0.id) && (!matchesFilter($0.watchStatus) || (favoritesOnly && !$0.isFavorite))
        }
        rows = listed
        applySort()
        // A list that is being read right now may be from before the change.
        if reloadTask != nil { scheduleReload() }
    }

    private func showInDetail(_ change: LibraryChange, for ids: Set<Int64>) {
        guard var current = detail, ids.contains(current.id) else { return }
        switch change {
        case .watch(let progress):
            current.watchStatus = progress.status
            current.watchPosition = progress.position
        case .favorite(let isFavorite):
            current.isFavorite = isFavorite
        case .viewed:
            return
        }
        detail = current
    }

    /// Another device may have played this video since the list was read, so the server says where to go on.
    private func resumeTime(for id: Int64) async throws -> TimeInterval? {
        guard let store else { return nil }
        await saveWaitingWatches()
        let saving = savingWatch[id]
        let stored = try await store.detail(id: id)
        // What this device is still saving is newer than what the server just said.
        let position = (savingWatch[id] ?? unsaved?.waiting[String(id)] ?? saving)?.resumePosition ?? stored?.resumePosition ?? 0
        return position > 0 ? position : nil
    }

    func webpageURL(for row: VideoListRow) -> URL? {
        guard let raw = row.webpageURL else { return nil }
        return URL(string: raw)
    }

    func groupSubjectsNow() {
        stopWatchingGrouping()
        watchSubjectGrouping(start: true)
    }

    func pauseGroupingSubjects() {
        changeGroupingPause { try await $0.pauseGrouping() }
    }

    func resumeGroupingSubjects() {
        changeGroupingPause { try await $0.resumeGrouping() }
    }

    private func changeGroupingPause(_ change: @escaping @Sendable (RemoteIndex) async throws -> IndexGroupStatus) {
        guard let store else { return }
        stopWatchingGrouping()
        let token = groupingToken
        Task {
            do {
                let status = try await change(store)
                guard token == groupingToken else { return }
                showGrouping(status)
            } catch {
                guard token == groupingToken else { return }
                errorMessage = error.localizedDescription
            }
            watchSubjectGrouping()
        }
    }

    private func showGrouping(_ status: IndexGroupStatus) {
        groupingRunning = status.running
        groupingCompleted = status.assigned
        groupingTotal = status.total
        groupingPausedUntil = status.pausedUntil
        groupingNote = status.pausedUntil.map(PauseNote.grouping) ?? status.note
        groupingDetail = status.detail
        serverKeyConfigured = status.keyConfigured
    }

    /// The server was away when the app connected, so this asks until it is back.
    private func waitForServer(firstWait: TimeInterval = 5) {
        reconnectTask?.cancel()
        reconnectTask = Task {
            var wait = firstWait
            while true {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let base = IndexSettings.url(), let token = IndexSettings.token() else { return }
                if (try? await IndexDirectory.catalog(baseURL: base, token: token)) != nil {
                    guard !Task.isCancelled else { return }
                    // Connecting cancels this task, so it runs in its own.
                    Task { await self.connect(keepingPlace: true) }
                    return
                }
                wait = min(max(wait, 5) * 2, 60)
            }
        }
    }

    /// Someone who comes back to the app does not wait for the next try.
    private func reconnectNow() {
        guard reconnectTask != nil else { return }
        waitForServer(firstWait: 0)
    }

    /// `keepingPlace` leaves the open video, the collection, and the list as they are while the app connects again.
    private func connect(keepingPlace: Bool = false) async {
        let attempt = await prepareForNewLibrary(keepingPlace: keepingPlace)
        guard let base = IndexSettings.url(), let token = IndexSettings.token() else {
            indexReady = false
            statusBanner = "Add the index server in Settings."
            return
        }
        indexServerURL = base.absoluteString
        let savedDatabase = UserDefaults.standard.string(forKey: IndexSettings.databaseKey)
        // The last list shows at once. Away from home, the server can take a minute to fail.
        if !keepingPlace, let savedDatabase, showSnapshot(base: base, database: savedDatabase) {
            indexReady = true
            didStart = true
            statusBanner = "Connecting…"
        }
        do {
            let catalog = try await IndexDirectory.catalog(baseURL: base, token: token)
            guard attempt == libraryToken else { return }
            catalogMatches = catalog.libraries
            if let savedDatabase, let match = catalog.libraries.first(where: { $0.database == savedDatabase }) {
                await openRemote(match, attempt: attempt)
            } else if catalog.libraries.count == 1, let only = catalog.libraries.first {
                await openRemote(only, attempt: attempt)
            } else if catalog.libraries.isEmpty {
                indexReady = false
                statusBanner = "The index server has no library yet. Add one from the Mac."
            } else {
                identityChoices = catalog.libraries
                indexReady = false
            }
        } catch {
            guard attempt == libraryToken else { return }
            showOffline(base: base, database: savedDatabase, error: error)
        }
    }

    private func openRemote(_ entry: AppDataCatalog.Entry, attempt: Int) async {
        identityChoices = nil
        guard let base = IndexSettings.url(), let token = IndexSettings.token() else {
            indexReady = false
            statusBanner = "Add the index server in Settings."
            return
        }
        UserDefaults.standard.set(entry.database, forKey: IndexSettings.databaseKey)
        _ = showSnapshot(base: base, database: entry.database)
        let remote = RemoteIndex(baseURL: base, token: token, database: entry.database)
        do {
            let info = try await remote.info()
            guard attempt == libraryToken else { return }
            store = remote
            unsaved = UnsavedWatches(library: IndexSettings.snapshotKey(base: base, database: entry.database))
            // Cards that showed before the app connected had no server to ask for their pictures.
            forgetThumbnails()
            sharedArchivePath = info.archivePath
            serverKeyConfigured = info.keyConfigured
            statusBanner = nil
            indexConnected = true
            isOffline = false
            indexReady = true
        } catch {
            guard attempt == libraryToken else { return }
            showOffline(base: base, database: entry.database, error: error)
            return
        }
        await saveWaitingWatches()
        guard attempt == libraryToken else { return }
        // A video opened while the server was away has no details yet.
        if let selectedID { await loadDetail(id: selectedID) }
        if await !startupSnapshotIsCurrent() {
            await reloadAndWait()
            await refreshCollections()
            await captureStartupSnapshot()
        }
        guard attempt == libraryToken else { return }
        shownRevision = startupSnapshot?.revision ?? .empty
        watchSubjectGrouping()
        if libraryCount == 0, !isScanning { rescan() }
    }

    /// False when this library has not been opened on this device before.
    private func showSnapshot(base: URL, database: String) -> Bool {
        let key = IndexSettings.snapshotKey(base: base, database: database)
        if startupDatabasePath != key {
            startupDatabasePath = key
            startupSnapshot = nil
        }
        guard let snapshot = startupSnapshot ?? StartupCache.load(databasePath: key) else { return false }
        applyStartupSnapshot(snapshot)
        if let root = snapshot.scan.rootPath, !root.isEmpty {
            sharedArchivePath = root
        }
        return true
    }

    private func showOffline(base: URL, database: String?, error: Error) {
        store = nil
        indexConnected = false
        isOffline = true
        waitForServer()
        if let database, showSnapshot(base: base, database: database) {
            indexReady = true
            // This shows under the library name, where only a word or two fits on an iPhone.
            statusBanner = "Offline"
            return
        }
        indexReady = false
        rows = []
        libraryCount = 0
        errorMessage = error.localizedDescription
        statusBanner = error.localizedDescription
    }

    private func performScan(generation: Int, started: Date, confirmedRemovals: Int?) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
                self.shownRevision = self.startupSnapshot?.revision ?? .empty
                self.watchSubjectGrouping()
            }
        }
        guard let store else { return }
        do {
            _ = try await store.startRescan(confirmedRemovals: confirmedRemovals)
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

    /// Returns the token that this connection owns. A later one makes it out of date.
    private func prepareForNewLibrary(keepingPlace: Bool = false) async -> Int {
        reconnectTask?.cancel()
        reconnectTask = nil
        await flushStartupSave()
        stopWatchingGrouping()
        scanGeneration += 1
        scanSession?.cancel()
        isScanning = false
        scanProgress = nil
        if let sample = player.currentSample() {
            await notePlayback(videoID: sample.0, progress: sample.1)
        }
        unsaved = nil
        playGeneration += 1
        player.tearDown()
        playingVideoID = nil
        playerExpanded = false
        playingTitle = nil
        lastNoted = [:]
        heldMarks = [:]
        lastFullList = nil
        detailProblem = nil
        detailGeneration += 1
        listedRevision = nil
        shownRevision = nil
        missingVideos = nil
        if !keepingPlace {
            isOffline = false
            rows = []
            stopChoosing()
            selectedID = nil
            detail = nil
            libraryCount = 0
            lastScan = nil
            collections = []
            collectionTag = nil
            soundOnlyVideos = []
            startupSnapshot = nil
            startupDatabasePath = nil
        }
        groupingNote = nil
        groupingDetail = nil
        groupingPausedUntil = nil
        groupingCompleted = 0
        groupingTotal = 0
        statusBanner = nil
        identityChoices = nil
        libraryToken += 1
        let attempt = libraryToken
        indexConnected = false
        forgetThumbnails()
        await closeStore()
        return attempt
    }

    private func closeStore() async {
        guard let store else { return }
        self.store = nil
        await store.close()
    }

    private func refreshCollections() async {
        guard store != nil else {
            collections = []
            return
        }
        do {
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
            // Filters still work on the saved list while the server is away, and so does a search of what a row shows.
            if let startupSnapshot {
                applyStartupSnapshot(startupSnapshot)
                if collection == nil, SearchQuery.matchExpression(for: query, scope: scope) != nil {
                    rows = (startupSnapshot.displayedRows(
                        watch: watch, favoritesOnly: favorites, recentOnly: recent, searching: false, collection: nil
                    ) ?? []).filter { SearchQuery.savedRow($0, matches: query, scope: scope) }
                    listedRevision = startupSnapshot.revision
                    applySort()
                }
                return
            }
            libraryCount = 0
            favoriteCount = 0
            recentCount = 0
            lastScan = nil
            return
        }
        do {
            // Asked first, so a change that arrives during the read is noticed by the next check.
            let info = try await store.info()
            let listed = try await store.list(
                matching: query,
                scope: scope,
                watch: watch,
                collection: collection,
                favoritesOnly: favorites,
                recentOnly: recent
            )
            guard token == libraryToken else { return }
            if SearchQuery.matchExpression(for: query, scope: scope) == nil, watch == .all, collection == nil,
               !favorites, !recent {
                lastFullList = (info.revision, listed)
            }
            guard query == searchText, scope == searchScope, watch == watchFilter,
                  collection == collectionTag, favorites == favoritesOnly, recent == recentOnly else {
                reloadWanted = true
                return
            }
            rows = listed
            applySort()
            listedRevision = info.revision
            libraryCount = info.revision.videoCount
            favoriteCount = info.revision.favoriteCount
            recentCount = info.revision.recentCount
            lastScan = info.scan.finishedAt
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
        guard let store, !isHeld(videoID, progress) else { return }
        let previous = lastNoted[videoID]
        if let previous,
           previous.status == progress.status,
           abs(previous.position - progress.position) < 5 {
            return
        }
        let library = libraryToken
        let stored: StoredWatch?
        // Kept until the server has it. The app can be closed before the server answers.
        let progress = unsaved?.keep(progress, for: String(videoID)) ?? progress
        savingWatch[videoID] = progress
        defer { if savingWatch[videoID] == progress { savingWatch[videoID] = nil } }
        do {
            stored = try await store.setWatch(videoID: videoID, progress: progress)
        } catch {
            forgetIfRefused(progress, videoID: videoID, error: error, library: library)
            return
        }
        guard library == libraryToken else { return }
        unsaved?.forget(progress, for: String(videoID))
        // Marked by hand while this was on its way.
        guard !isHeld(videoID, progress) else { return }
        lastNoted[videoID] = progress
        showWatch(videoID: videoID, progress: progress, previous: previous, stored: stored)
    }

    /// Sends the places that the server did not get, now that it may be back.
    private func saveWaitingWatches() async {
        guard let store, let waiting = unsaved?.waiting, !waiting.isEmpty else { return }
        let library = libraryToken
        for (key, progress) in waiting {
            guard let videoID = Int64(key), savingWatch[videoID] == nil, unsaved?.waiting[key] == progress else { continue }
            let stored: StoredWatch?
            do {
                stored = try await store.setWatch(videoID: videoID, progress: progress)
            } catch {
                forgetIfRefused(progress, videoID: videoID, error: error, library: library)
                if (error as? StoreError)?.isServerUnavailable == true { return }
                continue
            }
            guard library == libraryToken else { return }
            // A newer place was saved in the meantime, or another device went on with this video.
            guard unsaved?.forget(progress, for: key) == true, stored?.isChange != false else { continue }
            showWatch(videoID: videoID, progress: progress, previous: lastNoted[videoID], stored: stored)
            lastNoted[videoID] = progress
        }
    }

    /// Without a server the place is kept. A refusal would only be repeated.
    private func forgetIfRefused(_ progress: WatchProgress, videoID: Int64, error: Error, library: Int) {
        guard library == libraryToken, (error as? StoreError)?.isServerUnavailable != true else { return }
        unsaved?.forget(progress, for: String(videoID))
    }

    private func showWatch(videoID: Int64, progress: WatchProgress, previous: WatchProgress?, stored: StoredWatch?) {
        patchStartupWatch(videoID: videoID, progress: progress, stored: stored)
        if let index = rows.firstIndex(where: { $0.id == videoID }) {
            if matchesFilter(progress.status) {
                var row = rows[index]
                row.watchStatus = progress.status
                row.watchPosition = progress.position
                rows[index] = row
                // The other orders do not change while a video plays.
                if sort == .progress, !recentOnly { applySort() }
            } else {
                rows.remove(at: index)
            }
        } else if matchesFilter(progress.status), !(previous.map { matchesFilter($0.status) } ?? (watchFilter == .all)) {
            // It belongs in this filter from now on. Otherwise a search or a collection leaves it out, and still would.
            scheduleReload()
        }
        if var current = detail, current.id == videoID {
            current.watchStatus = progress.status
            current.watchPosition = progress.position
            detail = current
        }
    }

    /// Playing on to the end still counts as watched, unless the mark was made in the last seconds.
    private func isHeld(_ id: Int64, _ progress: WatchProgress) -> Bool {
        guard let wasEnding = heldMarks[id] else { return false }
        return wasEnding || progress.status != .watched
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
                showGrouping(status)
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
        listedRevision = snapshot.revision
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
            return startupSnapshot.caughtUp(with: revision)
                .matches(revision: revision, databaseSize: revision.stamp)
        } catch {
            return false
        }
    }

    private func captureStartupSnapshot() async {
        guard let store, let startupDatabasePath else { return }
        let library = libraryToken
        do {
            // Asked first, so a change that arrives during the read makes this list old, not wrongly current.
            let info = try await store.info()
            let listed: [VideoListRow]
            if let full = lastFullList, !info.revision.hasOtherList(than: full.revision),
               info.revision.newestThumbnailFetch == full.revision.newestThumbnailFetch {
                listed = full.rows
            } else {
                listed = try await store.list(matching: "", scope: .all)
            }
            guard library == libraryToken else { return }
            let snapshot = StartupSnapshot(
                revision: info.revision,
                databaseSize: info.revision.stamp,
                rows: listed,
                collections: collections,
                scan: info.scan
            )
            startupSnapshot = snapshot
            startupSaveTask?.cancel()
            startupSaveTask = nil
            await StartupCache.save(snapshot, databasePath: startupDatabasePath)
        } catch {
            return
        }
    }

    private func patchStartupWatch(videoID: Int64, progress: WatchProgress, stored: StoredWatch?) {
        listedRevision?.note(stored, at: progress.updatedAt)
        guard let index = startupSnapshot?.rows.firstIndex(where: { $0.id == videoID }) else { return }
        startupSnapshot?.note(progress, row: index, stored: stored)
        scheduleStartupSave()
    }

    /// The file holds the whole list, so small changes are written together every few minutes and when the app
    /// leaves the screen. If the app is ended first, the next launch reads the list again.
    private func scheduleStartupSave() {
        guard startupSaveTask == nil else { return }
        startupSaveTask = Task {
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            await flushStartupSave()
        }
    }

    private func flushStartupSave() async {
        guard startupSaveTask != nil else { return }
        startupSaveTask?.cancel()
        startupSaveTask = nil
        guard let startupSnapshot, let startupDatabasePath else { return }
        await StartupCache.save(startupSnapshot, databasePath: startupDatabasePath)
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
