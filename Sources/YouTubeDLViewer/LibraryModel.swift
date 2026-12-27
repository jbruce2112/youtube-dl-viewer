import AppKit
import Foundation
import YouTubeDLViewerCore

@MainActor
@Observable
final class LibraryModel {
    static let shared = LibraryModel()

    var rows: [VideoListRow] = []
    var selection: Set<Int64> = []
    var detail: VideoDetail?
    var thumbnail: NSImage?
    /// Goes up when a stored thumbnail may have changed without its path changing.
    private(set) var thumbnailEpoch = 0
    var searchText = ""
    var searchScope: SearchScope
    var watchFilter: WatchFilter
    var favoritesOnly: Bool
    var recentOnly: Bool
    var layout: LibraryLayout
    var sortOrder: [KeyPathComparator<VideoListRow>] = [
        KeyPathComparator(\.dateSort, order: .reverse)
    ]
    var folderURL: URL?
    var serverLibraries: [ServerLibrary] = []
    var isScanning = false
    var scanProgress: ScanProgress?
    var libraryCount = 0
    var favoriteCount = 0
    var recentCount = 0
    var lastScan: Date?
    var statusBanner: String?
    var errorMessage: String?
    /// Videos the last rescan found missing and kept. The window asks whether to remove them.
    var missingVideos: Int?
    /// The server's setting. Nil until the app connects, and with a server that does not keep it yet.
    private(set) var includeSubfolders: Bool?
    var indexServerURL = ""
    var indexTokenIsSet = false
    var collections: [VideoCollection] = []
    var collectionTag: String?
    var tagFetchCompleted = 0
    var tagFetchTotal = 0
    var tagFetchRetries = 0
    var tagFetchRunning = false
    var tagFetchNote: JobNote?
    var groupingCompleted = 0
    var groupingTotal = 0
    var groupingRunning = false
    var groupingNote: JobNote?
    var groupingDetail: String?
    var commentFetchCompleted = 0
    var commentFetchTotal = 0
    var commentFetchRetries = 0
    var commentFetchRunning = false
    var commentFetchNote: JobNote?
    var commentFetchCurrentID: String?
    var thumbnailFetchCompleted = 0
    var thumbnailFetchTotal = 0
    var thumbnailFetchRetries = 0
    var thumbnailFetchRunning = false
    var thumbnailFetchNote: JobNote?
    var frameCompleted = 0
    var frameTotal = 0
    var frameRunning = false
    var frameNote: JobNote?
    /// Files the server found sound and no picture in.
    var soundOnlyVideos: Set<Int64> = []
    var availabilityCheckCompleted = 0
    var availabilityCheckTotal = 0
    var availabilityCheckRunning = false
    var availabilityCheckNote: String?
    var detailComments: [SavedComment] = []
    var detailCommentsFetched = false
    var archivedComments: [CommentArchiveEntry] = []
    var archivedCommentID: String?
    var archivedComment: CommentArchiveEntry?
    var serverKeyConfigured = false

    private var store: RemoteIndex?
    private var didStart = false
    private var scanGeneration = 0
    private var scanSession: ScanSession?
    private var libraryToken = 0
    private var detailGeneration = 0
    private var reloadWanted = false
    private var reloadTask: Task<Void, Never>?
    let viewer = InlineViewer()
    private var playback: PlaybackMonitor?
    private var lastNoted: [String: WatchProgress] = [:]
    private var startupDatabasePath: String?
    private var startupSnapshot: StartupSnapshot?
    /// Set while the list in memory is newer than the one on disk.
    private var startupSaveTask: Task<Void, Never>?
    private var quitObserver: NSObjectProtocol?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectTarget: (archive: URL?, database: String?)?
    /// Set while downloads wait for YouTube or the index server to answer again.
    private var fetchPause: Task<Void, Never>?
    private var fetchPauseNote: String?
    private var toldAboutVLCControl = false
    private var activeObserver: NSObjectProtocol?
    private var subfolderSave: Task<Void, Never>?
    /// The server's revision when `rows` was read. The startup snapshot can be newer than what is listed.
    private var listedRevision: IndexRevision?
    /// The revision whose videos the downloads were last started for. Nil until the library has opened.
    private var fetchedRevision: IndexRevision?
    private var changeCheck: Task<Void, Never>?
    private var changeTimer: Task<Void, Never>?
    /// Downloads that were busy with an older list when new videos arrived.
    private var fetchesWaiting: Set<FetchKind> = []

    private enum FetchKind: CaseIterable { case tags, comments, thumbnails }
    private var tagFetchTask: Task<Void, Never>?
    private var tagFetchToken = 0
    private var tagFetchSuppressed = false
    private let tagFetchBox = TagFetchBox()
    private var groupingTask: Task<Void, Never>?
    private var groupingToken = 0
    private var groupingSuppressed = false
    private var tagRetryWake: Task<Void, Never>?
    private var tagRetries = BackgroundRetryList.load(from: LocalRetries.tags)
    private var commentFetchTask: Task<Void, Never>?
    private var commentFetchToken = 0
    private var commentFetchSuppressed = false
    private let commentFetchBox = TagFetchBox()
    private var commentRetryWake: Task<Void, Never>?
    private var commentRetries = BackgroundRetryList.load(from: LocalRetries.comments)
    private var commentPriorityID: String?
    private var thumbnailFetchTask: Task<Void, Never>?
    private var thumbnailFetchToken = 0
    private var thumbnailFetchSuppressed = false
    private let thumbnailFetchBox = TagFetchBox()
    private var thumbnailRetryWake: Task<Void, Never>?
    private var thumbnailRetries = BackgroundRetryList.load(from: LocalRetries.thumbnails)

    private var frameTask: Task<Void, Never>?
    private var frameToken = 0
    private var frameWatchWanted = false
    /// When the newest server frame already in the list was saved. Zero asks for all of them.
    private var frameNewest = 0.0
    private var frameUnsaved = 0
    private var availabilityCheckTask: Task<Void, Never>?
    private var availabilityCheckToken = 0
    private let availabilityCheckBox = TagFetchBox()

    private init() {
        let raw = UserDefaults.standard.string(forKey: "searchScope") ?? SearchScope.all.rawValue
        searchScope = SearchScope(rawValue: raw) ?? .all
        let filterRaw = UserDefaults.standard.string(forKey: "watchFilter") ?? WatchFilter.all.rawValue
        watchFilter = WatchFilter(rawValue: filterRaw) ?? .all
        let savedRecent = UserDefaults.standard.bool(forKey: "recentOnly")
        favoritesOnly = savedRecent ? false : UserDefaults.standard.bool(forKey: "favoritesOnly")
        recentOnly = savedRecent
        let layoutRaw = UserDefaults.standard.string(forKey: "libraryLayout") ?? LibraryLayout.list.rawValue
        layout = LibraryLayout(rawValue: layoutRaw) ?? .list
        indexServerURL = UserDefaults.standard.string(forKey: IndexSettings.urlKey) ?? ""
        indexTokenIsSet = IndexSettings.token() != nil
        viewer.onSample = { path, progress in
            _ = await self.notePlayback(path: path, progress: progress)
        }
        viewer.onContinue = { path, position in
            self.continuePlayback(path: path, from: position)
        }
    }

    var folderTitle: String {
        guard let name = folderURL?.lastPathComponent, !name.isEmpty else { return "YouTube DL Viewer" }
        return name
    }

    var subtitle: String {
        if isScanning { return "Scanning…" }
        if folderURL == nil { return "No library" }
        if libraryCount == 0 { return "Empty index" }
        if let collectionName {
            return "\(Format.decimal(Int64(rows.count))) in \(collectionName)"
        }
        if recentOnly {
            return "\(Format.decimal(Int64(rows.count))) recent"
        }
        if favoritesOnly {
            return "\(Format.decimal(Int64(rows.count))) favorites"
        }
        return "\(Format.decimal(Int64(libraryCount))) videos"
    }

    var preferredPlayerID: String {
        UserDefaults.standard.string(forKey: Players.preferredKey) ?? "system"
    }

    var statusLine: String {
        if isScanning, let scanProgress {
            let videos = Format.decimal(Int64(scanProgress.videosFound))
            let seen = Format.decimal(Int64(scanProgress.seenEntries))
            if scanProgress.currentFile.isEmpty {
                return "Scanning… \(videos) videos · \(seen) items"
            }
            return "Scanning… \(videos) videos · \(seen) items · \(scanProgress.currentFile)"
        }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty || watchFilter != .all || favoritesOnly || recentOnly {
            let shown = Format.decimal(Int64(rows.count))
            let total = Format.decimal(Int64(libraryCount))
            if trimmed.isEmpty {
                if recentOnly, watchFilter == .all {
                    return "\(shown) recent · \(total) in the library"
                }
                if recentOnly {
                    return "\(shown) recent · \(watchFilter.label.lowercased()) · \(total) in the library"
                }
                if favoritesOnly, watchFilter == .all {
                    return "\(shown) favorites · \(total) in the library"
                }
                if favoritesOnly {
                    return "\(shown) favorites · \(watchFilter.label.lowercased()) · \(total) in the library"
                }
                return "\(shown) \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            let noun = searchScope == .all ? "matches" : "\(searchScope.label.lowercased()) matches"
            if recentOnly, watchFilter == .all {
                return "\(shown) \(noun) · recent · \(total) in the library"
            }
            if recentOnly {
                return "\(shown) \(noun) · recent · \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            if watchFilter == .all, !favoritesOnly {
                return "\(shown) \(noun) · \(total) in the library"
            }
            if favoritesOnly, watchFilter == .all {
                return "\(shown) \(noun) · favorites · \(total) in the library"
            }
            if favoritesOnly {
                return "\(shown) \(noun) · favorites · \(watchFilter.label.lowercased()) · \(total) in the library"
            }
            return "\(shown) \(noun) · \(watchFilter.label.lowercased()) · \(total) in the library"
        }
        if let statusBanner { return statusBanner }
        if let lastScan {
            return "Indexed \(lastScan.formatted(.relative(presentation: .named)))"
        }
        if folderURL != nil { return "Not scanned yet" }
        return "Set the index server in Settings"
    }

    var listPresentation: ListPresentation {
        if !rows.isEmpty { return .videos }
        if isScanning { return .scanning }
        if folderURL == nil { return .welcome }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noMatches }
        if (collectionTag != nil || watchFilter != .all || favoritesOnly || recentOnly), libraryCount > 0 { return .filteredEmpty }
        return .noVideos
    }

    var videoFullScreen = false
    var pictureInPicture = false
    private var enteredWindowFullScreen = false
    private var fullScreenObserver: NSObjectProtocol?

    /// Moves the playing video into a floating window. The same player view is reused.
    func enterPictureInPicture() {
        guard viewer.isActive else { return }
        if videoFullScreen { leaveVideoFullScreen() }
        pictureInPicture = true
    }

    /// Puts the playing video back in the detail column.
    func leavePictureInPicture() {
        pictureInPicture = false
    }

    /// Fills the screen with the video that is already playing.
    func enterVideoFullScreen() {
        guard viewer.isActive else { return }
        pictureInPicture = false
        videoFullScreen = true
        guard let window = hostWindow() else { return }
        if window.styleMask.contains(.fullScreen) {
            enteredWindowFullScreen = false
        } else {
            enteredWindowFullScreen = true
            window.toggleFullScreen(nil)
        }
    }

    /// Returns to the player in the detail column. Exits window full screen only when this view entered it.
    func leaveVideoFullScreen() {
        let exitWindow = enteredWindowFullScreen
        enteredWindowFullScreen = false
        videoFullScreen = false
        guard exitWindow, let window = hostWindow(), window.styleMask.contains(.fullScreen) else { return }
        window.toggleFullScreen(nil)
    }

    func noteWindowLeftFullScreen(_ window: NSWindow?) {
        guard videoFullScreen || enteredWindowFullScreen else { return }
        guard let window, window === hostWindow() || window.isMainWindow else { return }
        enteredWindowFullScreen = false
        videoFullScreen = false
    }

    private func hostWindow() -> NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.canBecomeMain }
    }

    func startup() async {
        guard !didStart else { return }
        didStart = true
        Players.ensureDefaultPreference()
        NSApplication.shared.activate()
        Self.bringMainWindowOnScreen()
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    LibraryModel.shared.samplePlaybackIfVLCIsOpen()
                    LibraryModel.shared.reconnectNow()
                    LibraryModel.shared.checkForChanges()
                }
            }
        }
        if quitObserver == nil {
            quitObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    LibraryModel.shared.saveStartupBeforeQuitting()
                }
            }
        }
        if fullScreenObserver == nil {
            fullScreenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didExitFullScreenNotification,
                object: nil,
                queue: .main
            ) { note in
                let window = note.object as? NSWindow
                Task { @MainActor in
                    LibraryModel.shared.noteWindowLeftFullScreen(window)
                }
            }
        }
        if let override = Self.libraryOverride() {
            await connect(preferredArchive: override)
        } else {
            await connect(preferredArchive: Self.savedLibraryURL())
        }
        if CommandLine.arguments.contains("--rescan"), folderURL != nil {
            rescan()
        }
        if changeTimer == nil {
            changeTimer = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(300))
                    checkForChanges()
                }
            }
        }
    }

    /// The server rescans by itself, and other devices change the library too. This asks for its revision, which
    /// is one small request, and reads the list again only when that shows a change.
    private func checkForChanges() {
        guard changeCheck == nil, fetchedRevision != nil, !isScanning else { return }
        changeCheck = Task {
            await performChangeCheck()
            changeCheck = nil
        }
    }

    private func performChangeCheck() async {
        guard let store else { return }
        let library = libraryToken
        // An unreachable server is asked again next time.
        guard let info = try? await store.info() else { return }
        guard library == libraryToken, !isScanning, let fetchedRevision else { return }
        lastScan = info.scan.finishedAt
        includeSubfolders = info.includeSubfolders
        let newVideos = info.revision.hasOtherVideos(than: fetchedRevision)
        if listedRevision.map({ info.revision.hasOtherList(than: $0) }) ?? true {
            if newVideos { forgetThumbnails() }
            await reloadAndWait()
            if newVideos { try? await reloadSubjectCollections() }
            await captureStartupSnapshot()
            guard library == libraryToken, !isScanning else { return }
        }
        if newVideos {
            self.fetchedRevision = info.revision
            fetchesWaiting = Set(FetchKind.allCases)
            startSubjectGrouping()
        }
        startWaitingFetches()
        // The server may have taken frames for new videos since the last look.
        watchFrames()
    }

    /// A download that is still running keeps its place here until a later check. One the user stopped stays stopped.
    private func startWaitingFetches() {
        guard fetchPause == nil else { return }
        if tagFetchTask == nil, fetchesWaiting.remove(.tags) != nil, !tagFetchSuppressed { startTagFetch() }
        if commentFetchTask == nil, fetchesWaiting.remove(.comments) != nil, !commentFetchSuppressed {
            startCommentFetch()
        }
        if thumbnailFetchTask == nil, fetchesWaiting.remove(.thumbnails) != nil, !thumbnailFetchSuppressed {
            startThumbnailFetch()
        }
    }

    func openLibrary(_ database: String) {
        Task { await connect(preferredArchive: nil, database: database) }
    }

    func saveIndexServer(url: String, token: String) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = typed.isEmpty ? (IndexSettings.token() ?? "") : typed
        IndexSettings.save(url: trimmedURL, token: kept)
        indexServerURL = trimmedURL
        indexTokenIsSet = !kept.isEmpty
        Task { await connect(preferredArchive: nil) }
    }

    /// `confirmedRemovals` is how many missing videos the user agreed to remove.
    func rescan(confirmedRemovals: Int? = nil) {
        guard store != nil, !isScanning else { return }
        stopTagFetch(suppress: tagFetchSuppressed)
        stopCommentFetch(suppress: commentFetchSuppressed)
        stopThumbnailFetch(suppress: thumbnailFetchSuppressed)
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
            await self.performScan(
                generation: generation,
                started: started,
                confirmedRemovals: confirmedRemovals
            )
        }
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

    /// A server that does not keep the setting needs it with each rescan.
    private var subfoldersForOlderServer: Bool? {
        guard includeSubfolders == nil else { return nil }
        return UserDefaults.standard.object(forKey: "includeSubfolders") as? Bool ?? true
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
            startJobs()
            await reloadAndWait()
            await reloadArchivedComments()
            guard generation == scanGeneration else { return }
            await captureStartupSnapshot()
        }
    }

    /// The downloads and the grouping that a rescan or a new connection stopped.
    private func startJobs() {
        fetchesWaiting = []
        fetchedRevision = listedRevision ?? .empty
        startTagFetch()
        startCommentFetch()
        startThumbnailFetch()
        startSubjectGrouping()
        watchFrames()
    }

    var collectionName: String? {
        guard let collectionTag else { return nil }
        return collections.first { $0.tag == collectionTag }?.name ?? collectionTag
    }

    func collectionChanged() {
        scheduleReload()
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

    /// Clears the watch filter, favorites, recent, and the open collection.
    func showEntireLibrary() {
        watchFilter = .all
        favoritesOnly = false
        recentOnly = false
        collectionTag = nil
        UserDefaults.standard.set(watchFilter.rawValue, forKey: "watchFilter")
        UserDefaults.standard.set(false, forKey: "favoritesOnly")
        UserDefaults.standard.set(false, forKey: "recentOnly")
        scheduleReload()
    }

    func layoutChanged() {
        UserDefaults.standard.set(layout.rawValue, forKey: "libraryLayout")
    }

    func applySort() {
        if recentOnly {
            rows.sort { lhs, rhs in
                if lhs.viewedSort == rhs.viewedSort { return lhs.id < rhs.id }
                return lhs.viewedSort > rhs.viewedSort
            }
            return
        }
        let comparators = sortOrder.isEmpty
            ? [KeyPathComparator(\VideoListRow.dateSort, order: .reverse)]
            : sortOrder
        rows.sort(using: comparators)
    }

    func selectionChanged(_ ids: Set<Int64>) async {
        if ids.count == 1, let id = ids.first {
            archivedCommentID = nil
            archivedComment = nil
            await loadDetail(id: id)
        } else if archivedCommentID == nil {
            detailGeneration += 1
            detail = nil
            thumbnail = nil
            detailComments = []
            detailCommentsFetched = false
        }
    }

    func playSelected(fromStart: Bool = false) {
        playInline(ids: selection, fromStart: fromStart)
    }

    /// Plays one video in this window by asking the server for the bytes. A multi-selection starts with the first video.
    func playInline(ids: Set<Int64>, fromStart: Bool = false) {
        guard let row = rows.first(where: { ids.contains($0.id) }) else { return }
        let resume = resumeSeconds(for: [row.id], fromStart: fromStart)
        let videoID = row.id
        let progressPath = row.path
        Task {
            do {
                guard let store else {
                    errorMessage = "Add the index server in Settings."
                    return
                }
                let ticket = try await store.playbackTicket(videoID: videoID)
                guard let url = Self.mediaURL(ticket: ticket) else {
                    errorMessage = "Couldn't play that video."
                    return
                }
                try viewer.play(url: url, resume: resume, progressPath: progressPath)
                noteViewed([videoID])
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func continuePlayback(path: String, from position: TimeInterval) {
        Task {
            do {
                guard let store, let videoID = try await store.videoID(forPath: path) else { return }
                let ticket = try await store.playbackTicket(videoID: videoID)
                guard viewer.path == path, let url = Self.mediaURL(ticket: ticket) else { return }
                try viewer.play(url: url, resume: position, progressPath: path)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func thumbnailData(videoID: Int64) async -> Data? {
        guard let store else { return nil }
        return try? await store.thumbnailData(videoID: videoID)
    }

    /// Loads the grid's pictures again. A scan can find a different image at the same path.
    private func forgetThumbnails() {
        ThumbnailCache.shared.removeAll()
        thumbnailEpoch += 1
    }

    private static func mediaURL(ticket: String) -> URL? {
        IndexSettings.url().flatMap { NetworkPlayback.mediaURL(baseURL: $0, ticket: ticket) }
    }

    /// The first id is the most recently viewed.
    private func noteViewed(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        Task {
            let now = Date()
            // Stored one at a time, oldest first, so each one is the newest view when it is recorded.
            for (index, id) in ids.enumerated().reversed() {
                let date = now.addingTimeInterval(-Double(index))
                await apply(.viewed(date), to: [id]) { store in
                    try await store.recordView(videoID: id, at: date)
                }
            }
        }
    }

    func open(ids: Set<Int64>, playerID: String, fromStart: Bool = false) {
        let urls = fileURLs(for: ids)
        let present = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else {
            playInline(ids: ids, fromStart: fromStart)
            return
        }
        noteViewed(rows.filter { ids.contains($0.id) }.map(\.id))
        let resume = resumeSeconds(for: ids, fromStart: fromStart)
        if playerID == "system" {
            openWithDefaultApp(present, resumeSeconds: resume)
            return
        }
        guard let appURL = Players.applicationURL(for: playerID) else {
            errorMessage = "That player isn't available. Opening with the default app."
            openWithDefaultApp(present, resumeSeconds: resume)
            return
        }
        open(urls: present, appURL: appURL, resumeSeconds: resume)
    }

    func chooseAppAndOpen(ids: Set<Int64>) {
        guard let appURL = pickApplication() else { return }
        let present = fileURLs(for: ids).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else {
            playInline(ids: ids)
            return
        }
        noteViewed(rows.filter { ids.contains($0.id) }.map(\.id))
        open(urls: present, appURL: appURL, resumeSeconds: resumeSeconds(for: ids, fromStart: false))
    }

    func mark(_ ids: Set<Int64>, watched: Bool) {
        let progress = watched ? WatchRules.markWatched() : WatchRules.markUnwatched()
        Task {
            await apply(.watch(progress), to: ids) { store in
                for id in ids {
                    try await store.setWatch(videoID: id, progress: progress)
                    if let path = self.rows.first(where: { $0.id == id })?.path {
                        self.lastNoted[LibraryPath.normalize(path)] = progress
                    }
                }
            }
            if selection.count == 1, let id = selection.first {
                await loadDetail(id: id)
            }
        }
    }

    func setFavorite(_ ids: Set<Int64>, isFavorite: Bool) {
        Task {
            await apply(.favorite(isFavorite), to: ids) { store in
                for id in ids {
                    try await store.setFavorite(videoID: id, isFavorite: isFavorite)
                }
            }
            if selection.count == 1, let id = selection.first {
                await loadDetail(id: id)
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
        let after = try? await store.indexRevision()
        guard library == libraryToken else { return }
        if stored, let before, let after,
           let snapshot = startupSnapshot?.applying(change, to: ids, before: before, after: after) {
            startupSnapshot = snapshot
            scheduleStartupSave()
            if let listedRevision, !before.hasOtherList(than: listedRevision) { self.listedRevision = after }
            favoriteCount = after.favoriteCount
            recentCount = after.recentCount
            await show(change, for: ids)
            return
        }
        await reloadAndWait()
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
        pruneSelectionIfBrowsing()
        // A list that is being read right now may be from before the change.
        if reloadTask != nil { scheduleReload() }
    }

    func chooseDefaultApp() {
        guard let appURL = pickApplication() else { return }
        Players.saveCustom(appURL)
        UserDefaults.standard.set("custom", forKey: Players.preferredKey)
    }

    func reveal(ids: Set<Int64>) {
        let present = fileURLs(for: ids).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else {
            errorMessage = "That file is on the index server."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(present)
    }

    func revealSelected() {
        reveal(ids: selection)
    }

    func openYouTube(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    func youtubeURL(for ids: Set<Int64>) -> URL? {
        guard ids.count == 1, let id = ids.first else { return nil }
        let raw = rows.first(where: { $0.id == id })?.webpageURL
            ?? (detail?.id == id ? detail?.webpageURL : nil)
        guard let raw, let url = URL(string: raw) else { return nil }
        return url
    }

    func copy(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func copyPaths(ids: Set<Int64>) {
        let text = rows.filter { ids.contains($0.id) }.map(\.path).joined(separator: "\n")
        copy(text)
    }

    func consume(_ progress: ScanProgress, generation: Int) {
        guard scanGeneration == generation else { return }
        scanProgress = progress
        if progress.wroteRows {
            scheduleReload()
        }
    }

    func fetchTagsNow() {
        endFetchPause()
        startTagFetch()
    }

    func fetchCommentsNow() {
        endFetchPause()
        startCommentFetch()
    }

    func fetchThumbnailsNow() {
        endFetchPause()
        startThumbnailFetch()
    }

    func stopFetchingComments() {
        stopCommentFetch(suppress: true)
        commentFetchNote = .attention("Comment fetch stopped. Saved comments stay on the index server.")
    }

    func dismissArchivedComments() {
        guard archivedCommentID != nil else { return }
        archivedCommentID = nil
        archivedComment = nil
        detailComments = []
        detailCommentsFetched = false
        detailGeneration += 1
    }

    func showArchivedComments(_ youtubeID: String) {
        guard let entry = archivedComments.first(where: { $0.id == youtubeID }) else { return }
        detailGeneration += 1
        let generation = detailGeneration
        archivedCommentID = youtubeID
        archivedComment = entry
        detail = nil
        thumbnail = nil
        detailComments = []
        detailCommentsFetched = false
        selection = []
        Task { await self.loadSavedComments(youtubeID: youtubeID, generation: generation, prioritize: false) }
    }

    func stopFetchingTags() {
        stopTagFetch(suppress: true)
        tagFetchNote = .attention("Tag fetch stopped. Fetched tags stay on the index server.")
    }

    func stopFetchingThumbnails() {
        stopThumbnailFetch(suppress: true)
        thumbnailFetchNote = .attention("Thumbnail fetch stopped. Saved thumbnails stay on the index server.")
    }

    /// Nil when no library is open.
    func libraryStats() async throws -> LibraryStats? {
        try await store?.stats()
    }

    /// Nil when no library is open.
    func duplicateReport() async throws -> DuplicateReport? {
        try await store?.duplicates()
    }

    func markDuplicates(_ ids: [Int64], marked: Bool) async throws -> DuplicateReport? {
        try await store?.markDuplicates(ids, marked: marked)
    }

    func duplicateFiles() async throws -> DuplicateFileList? {
        try await store?.duplicateFiles()
    }

    func setArchiveFolder(_ folder: String) async throws -> DuplicateFileList? {
        try await store?.setArchiveFolder(folder)
    }

    /// Selects one video in the main window. Filters are cleared so the list can show it.
    func showVideo(_ id: Int64) {
        searchText = ""
        showEntireLibrary()
        selection = [id]
        NSApp.windows.first {
            $0.isVisible && $0.canBecomeMain && !($0 is NSPanel)
                && $0.identifier?.rawValue.contains(LibraryStatusView.windowID) != true
                && $0.identifier?.rawValue.contains(DuplicatesView.windowID) != true
        }?.makeKeyAndOrderFront(nil)
    }

    /// Asks YouTube about each video that has not been checked lately. This only runs when it is asked for.
    func checkAvailabilityNow() {
        guard !availabilityCheckRunning, let store else { return }
        guard let executable = TagFetcher.executable() else {
            availabilityCheckNote = "yt-dlp is not available, so YouTube was not checked."
            return
        }
        availabilityCheckToken += 1
        let token = availabilityCheckToken
        availabilityCheckCompleted = 0
        availabilityCheckTotal = 0
        availabilityCheckRunning = true
        availabilityCheckNote = nil
        availabilityCheckTask = Task {
            let note = await self.performAvailabilityCheck(token: token, store: store, executable: executable)
            guard token == self.availabilityCheckToken else { return }
            self.availabilityCheckRunning = false
            self.availabilityCheckTask = nil
            self.availabilityCheckNote = note
        }
    }

    func stopAvailabilityCheck() {
        guard availabilityCheckRunning else { return }
        availabilityCheckToken += 1
        availabilityCheckTask?.cancel()
        availabilityCheckTask = nil
        availabilityCheckBox.cancel()
        availabilityCheckRunning = false
        availabilityCheckNote = "Check stopped. The next one carries on from here."
    }

    private func performAvailabilityCheck(token: Int, store: RemoteIndex, executable: URL) async -> String? {
        let queue: [TagFetchTarget]
        do {
            queue = try await store.availabilityQueue()
        } catch {
            return error.localizedDescription
        }
        guard token == availabilityCheckToken else { return nil }
        guard !queue.isEmpty else { return "Every video was checked in the last 30 days." }
        availabilityCheckTotal = queue.count
        var silent = 0
        for target in queue {
            guard let url = TagFetcher.watchURL(videoID: target.videoID, webpageURL: target.webpageURL) else { continue }
            let outcome = await TagFetcher.fetch(executable: executable, url: url, processBox: availabilityCheckBox)
            guard !Task.isCancelled, token == availabilityCheckToken else { return nil }
            let gone: Bool? = switch outcome {
            case .tags(_, let gone): gone
            case .unavailable(let gone): gone
            case .retry: nil
            }
            if let gone {
                silent = 0
                do {
                    try await store.saveAvailability(youtubeID: target.videoID, gone: gone)
                } catch {
                    return error.localizedDescription
                }
            } else {
                silent += 1
                // YouTube is refusing this Mac, or the network is down. Asking faster would make it worse.
                if silent == 5 { return "YouTube stopped answering. Try again later. The next check carries on from here." }
            }
            availabilityCheckCompleted += 1
        }
        return nil
    }

    private func noteAvailability(store: RemoteIndex, youtubeID: String, gone: Bool?) async {
        guard let gone, !youtubeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try? await store.saveAvailability(youtubeID: youtubeID, gone: gone)
    }

    func groupSubjectsNow() {
        groupingSuppressed = false
        startSubjectGrouping()
    }

    func stopGroupingSubjects() {
        stopSubjectGrouping(suppress: true)
        groupingNote = .attention("Grouping stopped. Subjects already saved stay on the index server.")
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
        guard let store else {
            collections = []
            return
        }
        let listed = try await store.subjectCollections()
        collections = listed
        if let collectionTag, !listed.contains(where: { $0.tag == collectionTag }) {
            self.collectionTag = nil
            scheduleReload()
        }
    }

    /// YouTube refused several videos in a row, or the network is down.
    private func pauseForYouTube() {
        pauseFetches(for: 60 * 60, note: "YouTube stopped answering. Trying again in an hour.")
    }

    /// Each download is wasted while there is nowhere to store it. Other errors concern one video and are left alone.
    private func pauseIfServerIsAway(_ error: Error) {
        guard (error as? StoreError)?.isServerUnavailable == true else { return }
        pauseFetches(for: 60, note: "The index server isn't available. Trying again in a minute.")
    }

    /// Every kind of download asks YouTube and saves to the same server, so they wait together.
    private func pauseFetches(for seconds: TimeInterval, note: String) {
        guard fetchPause == nil else { return }
        fetchPauseNote = note
        fetchPause = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            endFetchPause()
            if !tagFetchSuppressed { startTagFetch() }
            if !commentFetchSuppressed { startCommentFetch() }
            if !thumbnailFetchSuppressed { startThumbnailFetch() }
        }
    }

    private func endFetchPause() {
        fetchPause?.cancel()
        fetchPause = nil
        fetchPauseNote = nil
    }

    private func startTagFetch() {
        tagFetchSuppressed = false
        guard tagFetchTask == nil, fetchPause == nil, !isScanning, folderURL != nil else { return }
        let token = tagFetchToken
        tagFetchTask = Task { await self.runTagFetch(token: token) }
    }

    private func startCommentFetch() {
        commentFetchSuppressed = false
        guard commentFetchTask == nil, fetchPause == nil, !isScanning, folderURL != nil else { return }
        let token = commentFetchToken
        commentFetchTask = Task { await self.runCommentFetch(token: token) }
    }

    private func stopCommentFetch(suppress: Bool) {
        if suppress { commentFetchSuppressed = true }
        commentFetchToken += 1
        commentFetchBox.cancel()
        commentFetchTask?.cancel()
        commentFetchTask = nil
        commentRetryWake?.cancel()
        commentRetryWake = nil
        commentFetchRunning = false
        commentFetchCurrentID = nil
    }

    private func runCommentFetch(token: Int) async {
        defer {
            if token == commentFetchToken {
                commentFetchRunning = false
                commentFetchCurrentID = nil
                commentFetchTask = nil
                scheduleCommentRetryWake()
            }
        }
        guard TagFetcher.executable() != nil else {
            commentFetchNote = .attention("yt-dlp is not available, so comments were not fetched.")
            return
        }
        await performCommentPass(token: token)
    }

    private func performCommentPass(token: Int) async {
        guard let store, let executable = TagFetcher.executable() else { return }
        do {
            try await repairEmptyCommentFetchesIfNeeded(store: store)
        } catch {
            pauseIfServerIsAway(error)
            commentFetchNote = .attention(fetchPauseNote ?? error.localizedDescription)
            return
        }
        var queue: [CommentFetchTarget]
        do {
            queue = try await commentWorklist(store: store)
        } catch {
            pauseIfServerIsAway(error)
            commentFetchNote = .attention(fetchPauseNote ?? error.localizedDescription)
            return
        }
        guard !queue.isEmpty else {
            commentFetchNote = nil
            return
        }
        commentFetchCompleted = 0
        commentFetchRetries = 0
        commentFetchTotal = queue.count
        commentFetchRunning = true
        commentFetchNote = nil
        var savedChange = false
        var silent = UnansweredRun()
        while !queue.isEmpty, fetchPause == nil {
            if Task.isCancelled || token != commentFetchToken { break }
            let index: Int
            if let priority = commentPriorityID, let found = queue.firstIndex(where: { $0.youtubeID == priority }) {
                index = found
                commentPriorityID = nil
            } else {
                index = 0
            }
            let target = queue.remove(at: index)
            guard let url = TagFetcher.watchURL(videoID: target.youtubeID, webpageURL: target.webpageURL) else {
                commentFetchCompleted += 1
                continue
            }
            commentFetchCurrentID = target.youtubeID
            let outcome = await CommentFetcher.fetch(executable: executable, url: url, processBox: commentFetchBox)
            if Task.isCancelled || token != commentFetchToken { break }
            let key = YouTubeTagLine.retryKey(videoID: target.youtubeID, webpageURL: "")
            if case .retry = outcome { silent.unanswered(key) } else { silent.answered() }
            switch outcome {
            case .comments(let comments, let gone):
                await noteAvailability(store: store, youtubeID: target.youtubeID, gone: gone)
                do {
                    try await store.saveComments(
                        youtubeID: target.youtubeID,
                        title: target.title,
                        channel: target.channel,
                        webpageURL: target.webpageURL,
                        comments: comments
                    )
                    commentRetries.clear(key)
                    savedChange = true
                    showFetchedComments(comments, youtubeID: target.youtubeID)
                } catch {
                    pauseIfServerIsAway(error)
                    commentFetchRetries += 1
                }
            case .unavailable(let gone):
                await noteAvailability(store: store, youtubeID: target.youtubeID, gone: gone)
                do {
                    if try await store.comments(for: target.youtubeID) == nil {
                        try await store.saveComments(
                            youtubeID: target.youtubeID,
                            title: target.title,
                            channel: target.channel,
                            webpageURL: target.webpageURL,
                            comments: []
                        )
                        savedChange = true
                        showFetchedComments([], youtubeID: target.youtubeID)
                    }
                } catch {
                    pauseIfServerIsAway(error)
                    commentFetchRetries += 1
                }
                commentRetries.park(key)
            case .retry:
                commentFetchRetries += 1
            }
            if silent.shouldStop {
                // These wait a day, so the next pass starts with other videos.
                for key in silent.keys { commentRetries.park(key, interval: BackgroundRetryList.day) }
                pauseForYouTube()
            }
            commentFetchCompleted += 1
        }
        commentFetchCurrentID = nil
        commentRetries.write(to: LocalRetries.comments)
        guard token == commentFetchToken else { return }
        if savedChange {
            await captureStartupSnapshot()
        }
        if let fetchPauseNote {
            commentFetchNote = .attention(fetchPauseNote)
        } else if commentFetchRetries > 0 {
            let noun = commentFetchRetries == 1 ? "video" : "videos"
            commentFetchNote = .attention("Comments saved. \(commentFetchRetries) \(noun) will be tried again next time.")
        } else if savedChange {
            commentFetchNote = .done("Comments saved.")
        } else {
            commentFetchNote = nil
        }
    }

    /// The first comment pass used a parent limit of 0, so every video was saved with no text.
    private func repairEmptyCommentFetchesIfNeeded(store: RemoteIndex) async throws {
        let marker = LocalRetries.commentRefetch
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        _ = try await store.discardEmptyCommentFetches()
        let directory = marker.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: marker.path, contents: Data())
    }

    private func commentWorklist(store: RemoteIndex) async throws -> [CommentFetchTarget] {
        let now = Date()
        var targets = try await store.commentFetchQueue().filter {
            !commentRetries.isWaiting(YouTubeTagLine.retryKey(videoID: $0.youtubeID, webpageURL: ""), now: now)
        }
        let dueIDs = commentRetries.dueKeys(now: now).compactMap { key -> String? in
            guard key.hasPrefix("id:") else { return nil }
            return String(key.dropFirst(3))
        }
        guard !dueIDs.isEmpty else { return targets }
        let extra = try await store.commentTargets(youtubeIDs: dueIDs)
        let found = Set(extra.map(\.youtubeID))
        for id in dueIDs where !found.contains(id) {
            commentRetries.clear(YouTubeTagLine.retryKey(videoID: id, webpageURL: ""))
        }
        var seen = Set(targets.map(\.youtubeID))
        for target in extra where seen.insert(target.youtubeID).inserted {
            targets.append(target)
        }
        return targets
    }

    private func showFetchedComments(_ comments: [SavedComment], youtubeID: String) {
        let visibleID = detail?.videoID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard visibleID == youtubeID || archivedCommentID == youtubeID else { return }
        detailComments = comments
        detailCommentsFetched = true
    }

    private func loadSavedComments(youtubeID: String, generation: Int, prioritize: Bool) async {
        guard let store else { return }
        do {
            let saved = try await store.comments(for: youtubeID)
            guard generation == detailGeneration else { return }
            if let saved {
                detailComments = saved
                detailCommentsFetched = true
            } else if !detailCommentsFetched {
                if prioritize {
                    commentPriorityID = youtubeID
                    startCommentFetch()
                }
            }
        } catch {
            guard generation == detailGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func reloadArchivedComments() async {
        guard let store else { return }
        archivedComments = (try? await store.archivedComments()) ?? []
        if let archivedCommentID, !archivedComments.contains(where: { $0.id == archivedCommentID }) {
            self.archivedCommentID = nil
            archivedComment = nil
        }
    }

    private func scheduleCommentRetryWake() {
        commentRetryWake?.cancel()
        commentRetryWake = nil
        guard !commentFetchSuppressed, let wait = commentRetries.waitSeconds(), wait > 0 else { return }
        let nanoseconds = UInt64(wait * 1_000_000_000)
        commentRetryWake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.startCommentFetch()
        }
    }

    private func stopTagFetch(suppress: Bool) {
        if suppress { tagFetchSuppressed = true }
        tagFetchToken += 1
        tagFetchBox.cancel()
        tagFetchTask?.cancel()
        tagFetchTask = nil
        tagRetryWake?.cancel()
        tagRetryWake = nil
        tagFetchRunning = false
    }

    private func runTagFetch(token: Int) async {
        defer {
            if token == tagFetchToken {
                tagFetchRunning = false
                tagFetchTask = nil
                scheduleTagRetryWake()
            }
        }
        guard TagFetcher.executable() != nil else {
            tagFetchNote = .attention("yt-dlp is not available, so YouTube tags were not fetched.")
            return
        }
        await performTagPass(token: token, announce: true)
    }

    /// `announce` is the launch pass, which updates the sidebar. A later pass retries parked videos quietly.
    private func performTagPass(token: Int, announce: Bool) async {
        guard let store else { return }
        guard let executable = TagFetcher.executable() else { return }
        let queue: [TagFetchTarget]
        do {
            queue = try await tagWorklist(store: store, includeFresh: announce)
        } catch {
            pauseIfServerIsAway(error)
            if announce { tagFetchNote = .attention(fetchPauseNote ?? error.localizedDescription) }
            return
        }
        guard !queue.isEmpty else {
            if announce { tagFetchNote = nil }
            return
        }
        if announce {
            tagFetchCompleted = 0
            tagFetchRetries = 0
            tagFetchTotal = queue.count
            tagFetchRunning = true
            tagFetchNote = nil
        }
        var savedChange = false
        var silent = UnansweredRun()
        for target in queue {
            if fetchPause != nil { break }
            if Task.isCancelled || token != tagFetchToken { break }
            guard let url = TagFetcher.watchURL(videoID: target.videoID, webpageURL: target.webpageURL) else {
                continue
            }
            let outcome = await TagFetcher.fetch(executable: executable, url: url, processBox: tagFetchBox)
            if Task.isCancelled || token != tagFetchToken { break }
            let key = YouTubeTagLine.retryKey(videoID: target.videoID, webpageURL: target.webpageURL)
            if case .retry = outcome { silent.unanswered(key) } else { silent.answered() }
            switch outcome {
            case .tags(let tags, let gone):
                await noteAvailability(store: store, youtubeID: target.videoID, gone: gone)
                do {
                    try await store.saveFetchedTags(videoID: target.id, tags: tags)
                    tagRetries.clear(key)
                    savedChange = true
                    if !announce, !tags.isEmpty { startSubjectGrouping() }
                } catch {
                    pauseIfServerIsAway(error)
                    if announce {
                        tagFetchRetries += 1
                    } else {
                        tagRetries.park(key, interval: BackgroundRetryList.day)
                    }
                }
            case .unavailable(let gone):
                await noteAvailability(store: store, youtubeID: target.videoID, gone: gone)
                // An empty row lets grouping use the title. Rewriting it on a later refusal
                // would change tag_fetch.fetched_at and force a full startup read.
                do {
                    if try await store.tagFetchExists(videoID: target.id) == false {
                        try await store.saveFetchedTags(videoID: target.id, tags: [])
                        savedChange = true
                    }
                } catch {
                    pauseIfServerIsAway(error)
                    if announce { tagFetchRetries += 1 }
                }
                tagRetries.park(key)
            case .retry:
                if announce {
                    tagFetchRetries += 1
                } else {
                    tagRetries.park(key, interval: BackgroundRetryList.day)
                }
            }
            if silent.shouldStop {
                // These wait a day, so the next pass starts with other videos.
                for key in silent.keys { tagRetries.park(key, interval: BackgroundRetryList.day) }
                pauseForYouTube()
            }
            if announce {
                tagFetchCompleted += 1
                if tagFetchCompleted % 5 == 0 {
                    try? await reloadSubjectCollections()
                    if collectionTag != nil { scheduleReload() }
                }
            }
        }
        tagRetries.write(to: LocalRetries.tags)
        guard token == tagFetchToken else { return }
        if savedChange {
            try? await reloadSubjectCollections()
            await captureStartupSnapshot()
        }
        if announce {
            if let fetchPauseNote {
                tagFetchNote = .attention(fetchPauseNote)
            } else if tagFetchRetries > 0 {
                tagFetchNote = .attention("YouTube tags saved. \(tagFetchRetries) \(tagFetchRetries == 1 ? "video" : "videos") will be tried again next time.")
            } else if savedChange {
                tagFetchNote = .done("YouTube tags saved.")
            } else {
                tagFetchNote = nil
            }
            if savedChange || tagFetchRetries > 0 { scheduleReload() }
        }
        // The server groups these videos as their tags arrive. Without this the sidebar keeps saying they are waiting.
        // A quiet retry counts too: a video that turns out to be gone is grouped by its title.
        if savedChange { startSubjectGrouping() }
    }

    /// Fresh videos, plus parked videos whose wait has elapsed. Videos still inside their wait are left out.
    private func tagWorklist(store: RemoteIndex, includeFresh: Bool) async throws -> [TagFetchTarget] {
        let now = Date()
        var seen: Set<Int64> = []
        var targets: [TagFetchTarget] = []
        func append(_ target: TagFetchTarget) {
            let key = YouTubeTagLine.retryKey(videoID: target.videoID, webpageURL: target.webpageURL)
            if tagRetries.isWaiting(key, now: now) { return }
            guard seen.insert(target.id).inserted else { return }
            targets.append(target)
        }
        if includeFresh {
            for target in try await store.tagFetchQueue() { append(target) }
        }
        let due = tagRetries.dueKeys(now: now)
        if !due.isEmpty {
            let matches = try await store.tagFetchTargets(matchingKeys: due)
            let found = Set(matches.map {
                YouTubeTagLine.retryKey(videoID: $0.videoID, webpageURL: $0.webpageURL)
            })
            for key in due where !found.contains(key) {
                tagRetries.clear(key)
            }
            for target in matches { append(target) }
        }
        return targets
    }

    private func scheduleTagRetryWake() {
        tagRetryWake?.cancel()
        tagRetryWake = nil
        guard !tagFetchSuppressed, let wait = tagRetries.waitSeconds(), wait > 0 else { return }
        let nanoseconds = UInt64(wait * 1_000_000_000)
        tagRetryWake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await self?.runQuietTagRetry()
        }
    }

    private func runQuietTagRetry() async {
        guard !tagFetchSuppressed, tagFetchTask == nil, fetchPause == nil, !isScanning else {
            scheduleTagRetryWake()
            return
        }
        let token = tagFetchToken
        let task = Task { await self.performTagPass(token: token, announce: false) }
        tagFetchTask = task
        await task.value
        guard token == tagFetchToken else { return }
        if tagFetchTask == task { tagFetchTask = nil }
        scheduleTagRetryWake()
    }

    private func startThumbnailFetch() {
        thumbnailFetchSuppressed = false
        guard thumbnailFetchTask == nil, fetchPause == nil, !isScanning, folderURL != nil else { return }
        let token = thumbnailFetchToken
        thumbnailFetchTask = Task { await self.runThumbnailFetch(token: token) }
    }

    private func stopThumbnailFetch(suppress: Bool) {
        if suppress { thumbnailFetchSuppressed = true }
        thumbnailFetchToken += 1
        thumbnailFetchBox.cancel()
        thumbnailFetchTask?.cancel()
        thumbnailFetchTask = nil
        thumbnailRetryWake?.cancel()
        thumbnailRetryWake = nil
        thumbnailFetchRunning = false
    }

    private func runThumbnailFetch(token: Int) async {
        defer {
            if token == thumbnailFetchToken {
                thumbnailFetchRunning = false
                thumbnailFetchTask = nil
                scheduleThumbnailRetryWake()
            }
        }
        guard TagFetcher.executable() != nil else {
            thumbnailFetchNote = .attention("yt-dlp is not available, so thumbnails were not fetched.")
            return
        }
        await performThumbnailPass(token: token, announce: true)
    }

    /// `announce` is the launch pass, which updates the sidebar. A later pass retries parked videos quietly.
    private func performThumbnailPass(token: Int, announce: Bool) async {
        guard let store else { return }
        guard let executable = TagFetcher.executable() else { return }
        let queue: [TagFetchTarget]
        let adopted: [ThumbnailReady]
        do {
            let work = try await thumbnailWorklist(store: store, includeFresh: announce)
            queue = work.targets
            adopted = work.adopted
        } catch {
            pauseIfServerIsAway(error)
            if announce { thumbnailFetchNote = .attention(fetchPauseNote ?? error.localizedDescription) }
            return
        }
        for item in adopted {
            showFetchedThumbnail(videoID: item.id, path: item.thumbnailPath)
        }
        var savedChange = !adopted.isEmpty
        guard !queue.isEmpty else {
            if announce { thumbnailFetchNote = nil }
            if savedChange { await captureStartupSnapshot() }
            return
        }
        if announce {
            thumbnailFetchCompleted = 0
            thumbnailFetchRetries = 0
            thumbnailFetchTotal = queue.count
            thumbnailFetchRunning = true
            thumbnailFetchNote = nil
        }
        var silent = UnansweredRun()
        for target in queue {
            if fetchPause != nil { break }
            if Task.isCancelled || token != thumbnailFetchToken { break }
            guard let url = TagFetcher.watchURL(videoID: target.videoID, webpageURL: target.webpageURL) else {
                if announce { thumbnailFetchCompleted += 1 }
                continue
            }
            let outcome = await ThumbnailFetcher.fetch(executable: executable, url: url, processBox: thumbnailFetchBox)
            if Task.isCancelled || token != thumbnailFetchToken { break }
            let key = YouTubeTagLine.retryKey(videoID: target.videoID, webpageURL: target.webpageURL)
            if case .retry = outcome { silent.unanswered(key) } else { silent.answered() }
            switch outcome {
            case .image(let data):
                do {
                    let path = try await store.saveThumbnail(videoID: target.id, image: data)
                    thumbnailRetries.clear(key)
                    savedChange = true
                    if rows.first(where: { $0.id == target.id })?.thumbnailPath == path { forgetThumbnails() }
                    showFetchedThumbnail(videoID: target.id, path: path)
                } catch {
                    pauseIfServerIsAway(error)
                    if announce {
                        thumbnailFetchRetries += 1
                    } else {
                        thumbnailRetries.park(key, interval: BackgroundRetryList.day)
                    }
                }
            case .missing:
                do {
                    if try await store.recordThumbnailMiss(videoID: target.id) {
                        savedChange = true
                    }
                    watchFrames()
                    thumbnailRetries.clear(key)
                } catch {
                    pauseIfServerIsAway(error)
                    if announce { thumbnailFetchRetries += 1 }
                }
            case .unavailable:
                do {
                    if try await store.recordThumbnailMiss(videoID: target.id) {
                        savedChange = true
                    }
                    watchFrames()
                } catch {
                    pauseIfServerIsAway(error)
                    if announce { thumbnailFetchRetries += 1 }
                }
                thumbnailRetries.park(key)
            case .retry:
                if announce {
                    thumbnailFetchRetries += 1
                } else {
                    thumbnailRetries.park(key, interval: BackgroundRetryList.day)
                }
            }
            if silent.shouldStop {
                // These wait a day, so the next pass starts with other videos.
                for key in silent.keys { thumbnailRetries.park(key, interval: BackgroundRetryList.day) }
                pauseForYouTube()
            }
            if announce {
                thumbnailFetchCompleted += 1
                if savedChange, thumbnailFetchCompleted % 20 == 0 {
                    await captureStartupSnapshot()
                }
            }
        }
        thumbnailRetries.write(to: LocalRetries.thumbnails)
        guard token == thumbnailFetchToken else { return }
        if savedChange {
            await captureStartupSnapshot()
        }
        if announce {
            if let fetchPauseNote {
                thumbnailFetchNote = .attention(fetchPauseNote)
            } else if thumbnailFetchRetries > 0 {
                let noun = thumbnailFetchRetries == 1 ? "video" : "videos"
                thumbnailFetchNote = .attention("Thumbnails saved. \(thumbnailFetchRetries) \(noun) will be tried again next time.")
            } else if savedChange {
                thumbnailFetchNote = .done("Thumbnails saved.")
            } else {
                thumbnailFetchNote = nil
            }
        }
    }

    private func thumbnailWorklist(
        store: RemoteIndex,
        includeFresh: Bool
    ) async throws -> (targets: [TagFetchTarget], adopted: [ThumbnailReady]) {
        let now = Date()
        var seen: Set<Int64> = []
        var targets: [TagFetchTarget] = []
        var adopted: [ThumbnailReady] = []
        func append(_ target: TagFetchTarget) {
            let key = YouTubeTagLine.retryKey(videoID: target.videoID, webpageURL: target.webpageURL)
            if thumbnailRetries.isWaiting(key, now: now) { return }
            guard seen.insert(target.id).inserted else { return }
            targets.append(target)
        }
        if includeFresh {
            let work = try await store.thumbnailFetchQueue()
            adopted = work.ready
            for target in work.pending { append(target) }
        }
        let due = thumbnailRetries.dueKeys(now: now)
        if !due.isEmpty {
            let matches = try await store.thumbnailFetchTargets(matchingKeys: due)
            let found = Set(matches.map {
                YouTubeTagLine.retryKey(videoID: $0.videoID, webpageURL: $0.webpageURL)
            })
            for key in due where !found.contains(key) {
                thumbnailRetries.clear(key)
            }
            for target in matches { append(target) }
        }
        return (targets, adopted)
    }

    private func showFetchedThumbnail(videoID: Int64, path: String) {
        if let index = rows.firstIndex(where: { $0.id == videoID }) {
            rows[index] = rows[index].replacingThumbnailPath(path)
        }
        guard detail?.id == videoID, thumbnail == nil else { return }
        let generation = detailGeneration
        Task {
            guard let data = await self.thumbnailData(videoID: videoID),
                  generation == self.detailGeneration else { return }
            self.thumbnail = NSImage(data: data)
        }
    }

    /// Follows the thumbnails the server makes from video files. The server decides when to start, so this only watches.
    /// Call it after anything that can give the server more to do. It ends when the server is idle.
    private func watchFrames() {
        frameWatchWanted = true
        guard frameTask == nil, store != nil else { return }
        let token = frameToken
        frameTask = Task { await self.runFrameWatch(token: token) }
    }

    private func stopFrameWatch() {
        frameToken += 1
        frameTask?.cancel()
        frameTask = nil
        frameWatchWanted = false
        frameRunning = false
        frameNote = nil
        soundOnlyVideos = []
        frameNewest = 0
        frameUnsaved = 0
    }

    private func runFrameWatch(token: Int) async {
        defer {
            if token == frameToken {
                frameRunning = false
                frameTask = nil
            }
        }
        guard let store else { return }
        var failures = 0
        while token == frameToken, frameWatchWanted || frameRunning {
            frameWatchWanted = false
            do {
                let status = try await store.frameSnapshotStatus(after: frameNewest)
                guard token == frameToken else { return }
                failures = 0
                frameNewest = status.newest
                frameCompleted = status.completed
                frameTotal = status.total
                frameRunning = status.running
                frameNote = status.idleCaption.map { JobNote(text: $0, needsAttention: status.hasProblem) }
                let soundOnly = Set(status.soundOnly ?? [])
                if soundOnlyVideos != soundOnly { soundOnlyVideos = soundOnly }
                frameUnsaved += showServerFrames(status.ready)
                // The download pass saves its own list, so a short run between two misses does not.
                if frameUnsaved >= 20 || (frameUnsaved > 0 && !status.running && !thumbnailFetchRunning) {
                    frameUnsaved = 0
                    await captureStartupSnapshot()
                }
            } catch {
                // An older server has no such route. A few tries cover a dropped request, then the row goes away.
                guard token == frameToken else { return }
                failures += 1
                guard failures < 5 else {
                    frameNote = nil
                    return
                }
                frameWatchWanted = true
            }
            guard token == frameToken else { return }
            if frameRunning || failures > 0 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// Puts new frames in the list with one change to `rows`. Returns how many rows changed.
    private func showServerFrames(_ ready: [ThumbnailReady]) -> Int {
        guard !ready.isEmpty else { return 0 }
        let paths = Dictionary(ready.map { ($0.id, $0.thumbnailPath) }, uniquingKeysWith: { $1 })
        var updated = rows
        var changed = 0
        for index in updated.indices {
            guard let path = paths[updated[index].id], updated[index].thumbnailPath != path else { continue }
            updated[index] = updated[index].replacingThumbnailPath(path)
            changed += 1
        }
        if changed > 0 { rows = updated }
        if let id = detail?.id, let path = paths[id] {
            showFetchedThumbnail(videoID: id, path: path)
        }
        return changed
    }

    private func scheduleThumbnailRetryWake() {
        thumbnailRetryWake?.cancel()
        thumbnailRetryWake = nil
        guard !thumbnailFetchSuppressed, let wait = thumbnailRetries.waitSeconds(), wait > 0 else { return }
        let nanoseconds = UInt64(wait * 1_000_000_000)
        thumbnailRetryWake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await self?.runQuietThumbnailRetry()
        }
    }

    private func runQuietThumbnailRetry() async {
        guard !thumbnailFetchSuppressed, thumbnailFetchTask == nil, fetchPause == nil, !isScanning else {
            scheduleThumbnailRetryWake()
            return
        }
        let token = thumbnailFetchToken
        let task = Task { await self.performThumbnailPass(token: token, announce: false) }
        thumbnailFetchTask = task
        await task.value
        guard token == thumbnailFetchToken else { return }
        if thumbnailFetchTask == task { thumbnailFetchTask = nil }
        scheduleThumbnailRetryWake()
    }

    private func startSubjectGrouping(announce: Bool = true) {
        guard !groupingSuppressed, groupingTask == nil, !isScanning, store != nil else { return }
        let token = groupingToken
        groupingTask = Task { await self.watchGrouping(token: token, announce: announce) }
    }

    private func stopSubjectGrouping(suppress: Bool) {
        if suppress { groupingSuppressed = true }
        groupingToken += 1
        groupingTask?.cancel()
        groupingTask = nil
        groupingRunning = false
        let store = store
        Task { try? await store?.stopGrouping() }
    }

    private func watchGrouping(token: Int, announce: Bool) async {
        defer {
            if token == groupingToken {
                groupingRunning = false
                groupingTask = nil
            }
        }
        guard let store else { return }
        var lastAssigned = -1
        do {
            if announce {
                _ = try await store.startGrouping()
            }
            while !Task.isCancelled && token == groupingToken {
                let status = try await store.groupingStatus()
                guard token == groupingToken else { return }
                groupingRunning = status.running
                groupingCompleted = status.assigned
                groupingTotal = status.total
                groupingNote = status.note.map {
                    JobNote(text: $0, needsAttention: !SubjectGrouping.isSettled(note: $0))
                }
                groupingDetail = status.detail
                serverKeyConfigured = status.keyConfigured
                if status.assigned != lastAssigned {
                    lastAssigned = status.assigned
                    try? await reloadSubjectCollections()
                    await captureStartupSnapshot()
                    if collectionTag != nil { scheduleReload() }
                }
                if !status.running { break }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
        } catch {
            guard token == groupingToken else { return }
            groupingNote = .attention(error.localizedDescription)
            groupingDetail = nil
        }
    }

    /// The server was away when the app connected, so this asks until it is back.
    private func waitForServer(preferredArchive: URL?, database: String?, firstWait: TimeInterval = 5) {
        reconnectTask?.cancel()
        reconnectTarget = (preferredArchive, database)
        reconnectTask = Task {
            var wait = firstWait
            while true {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let base = IndexSettings.url(), let token = IndexSettings.token() else { return }
                if (try? await IndexDirectory.catalog(baseURL: base, token: token)) != nil {
                    guard !Task.isCancelled else { return }
                    // Connecting cancels this task, so it runs in its own.
                    Task { await self.reconnect(preferredArchive: preferredArchive, database: database) }
                    return
                }
                wait = min(max(wait, 5) * 2, 60)
            }
        }
    }

    private func reconnect(preferredArchive: URL?, database: String?) async {
        let selected = selection
        await connect(preferredArchive: preferredArchive, database: database)
        if store != nil, selection.isEmpty {
            selection = selected.intersection(Set(rows.map(\.id)))
        }
    }

    /// Someone who comes back to the app does not wait for the next try.
    private func reconnectNow() {
        guard reconnectTask != nil, let target = reconnectTarget else { return }
        waitForServer(preferredArchive: target.archive, database: target.database, firstWait: 0)
    }

    private func connect(preferredArchive: URL?, database: String? = nil) async {
        reconnectTask?.cancel()
        reconnectTask = nil
        await flushStartupSave()
        endFetchPause()
        tagFetchSuppressed = false
        commentFetchSuppressed = false
        thumbnailFetchSuppressed = false
        groupingSuppressed = false
        stopTagFetch(suppress: false)
        stopCommentFetch(suppress: false)
        stopThumbnailFetch(suppress: false)
        stopSubjectGrouping(suppress: false)
        stopFrameWatch()
        stopAvailabilityCheck()
        availabilityCheckNote = nil
        libraryToken += 1
        forgetThumbnails()
        collectionTag = nil
        collections = []
        tagFetchNote = nil
        commentFetchNote = nil
        thumbnailFetchNote = nil
        commentFetchCurrentID = nil
        commentPriorityID = nil
        detailComments = []
        detailCommentsFetched = false
        archivedComments = []
        archivedCommentID = nil
        archivedComment = nil
        groupingNote = nil
        groupingDetail = nil
        groupingCompleted = 0
        groupingTotal = 0
        serverKeyConfigured = false
        includeSubfolders = nil
        scanGeneration += 1
        scanSession?.cancel()
        playback?.stop()
        viewer.stop()
        lastNoted = [:]
        isScanning = false
        scanProgress = nil
        statusBanner = nil
        rows = []
        selection = []
        detail = nil
        thumbnail = nil
        detailGeneration += 1
        libraryCount = 0
        favoriteCount = 0
        recentCount = 0
        lastScan = nil
        folderURL = nil
        store = nil
        listedRevision = nil
        fetchedRevision = nil
        fetchesWaiting = []
        startupSnapshot = nil
        startupDatabasePath = nil
        serverLibraries = []
        let attempt = libraryToken

        guard let base = IndexSettings.url(), let token = IndexSettings.token() else {
            statusBanner = "Add the index server in Settings."
            return
        }
        indexServerURL = base.absoluteString

        let preferredPath = preferredArchive.map { LibraryPath.normalize($0.path) }
        let savedDatabase = UserDefaults.standard.string(forKey: IndexSettings.databaseKey)
        do {
            let catalog = try await IndexDirectory.catalog(baseURL: base, token: token)
            guard attempt == libraryToken else { return }
            serverLibraries = catalog.libraries.map {
                ServerLibrary(database: $0.database, title: Self.libraryTitle($0.archivePath))
            }
            let entry: AppDataCatalog.Entry
            if let database,
               let match = catalog.libraries.first(where: { $0.database == database }) {
                entry = match
            } else if let preferredPath,
                      let match = catalog.libraries.first(where: { LibraryPath.normalize($0.archivePath) == preferredPath }) {
                entry = match
            } else if let savedDatabase,
                      let match = catalog.libraries.first(where: { $0.database == savedDatabase }) {
                entry = match
            } else if catalog.libraries.count == 1, let only = catalog.libraries.first {
                entry = only
            } else if catalog.libraries.isEmpty {
                statusBanner = "The index server has no library yet. Add the archive folder on the server."
                return
            } else {
                statusBanner = "This server has more than one library."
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
            let info = try await remote.info()
            guard attempt == libraryToken else { return }
            folderURL = URL(fileURLWithPath: info.archivePath, isDirectory: true)
            serverKeyConfigured = info.keyConfigured
            includeSubfolders = info.includeSubfolders
        } catch {
            guard attempt == libraryToken else { return }
            store = nil
            waitForServer(preferredArchive: preferredArchive, database: database)
            if let savedDatabase {
                let key = IndexSettings.snapshotKey(base: base, database: savedDatabase)
                if let snapshot = StartupCache.load(databasePath: key) {
                    startupDatabasePath = key
                    applyStartupSnapshot(snapshot)
                    if let root = snapshot.scan.rootPath, !root.isEmpty {
                        folderURL = URL(fileURLWithPath: root, isDirectory: true)
                    }
                    statusBanner = "The index server isn't available. Showing the library from the last time it opened. This app connects again when the server is back."
                    refreshAvailabilityInBackground()
                    return
                }
            }
            rows = []
            collections = []
            libraryCount = 0
            favoriteCount = 0
            recentCount = 0
            startupSnapshot = nil
            errorMessage = error.localizedDescription
            statusBanner = error.localizedDescription
            return
        }
        if let store {
            archivedComments = (try? await store.archivedComments()) ?? []
        }
        if await startupSnapshotIsCurrent() {
            startJobs()
            refreshAvailabilityInBackground()
            return
        }
        await reloadAndWait()
        await refreshCollections()
        await captureStartupSnapshot()
        startJobs()
        refreshAvailabilityInBackground()
    }

    private func performScan(generation: Int, started: Date, confirmedRemovals: Int?) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
                self.startJobs()
                Task { await self.reloadArchivedComments() }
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
                    if selection.count == 1, let id = selection.first {
                        await loadDetail(id: id)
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

    private func refreshAvailabilityInBackground() {
        if store != nil, libraryCount == 0, !isScanning {
            rescan()
        }
    }

    private static func libraryTitle(_ path: String) -> String {
        let name = (path as NSString).lastPathComponent
        return name.isEmpty ? path : name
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
            pruneSelectionIfBrowsing()
        } catch {
            guard token == libraryToken else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func loadDetail(id: Int64) async {
        guard let store else { return }
        detailGeneration += 1
        let generation = detailGeneration
        do {
            let loaded = try await store.detail(id: id)
            guard generation == detailGeneration else { return }
            detail = loaded
            thumbnail = nil
            detailComments = []
            detailCommentsFetched = false
            if let youtubeID = loaded?.videoID?.trimmingCharacters(in: .whitespacesAndNewlines), !youtubeID.isEmpty {
                await loadSavedComments(youtubeID: youtubeID, generation: generation, prioritize: true)
            }
            guard generation == detailGeneration else { return }
            guard loaded?.thumbnailPath != nil else { return }
            let data = await thumbnailData(videoID: id)
            guard generation == detailGeneration, let data else { return }
            thumbnail = NSImage(data: data)
        } catch {
            guard generation == detailGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func pruneSelectionIfBrowsing() {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let valid = Set(rows.map(\.id))
        let kept = selection.intersection(valid)
        guard kept != selection else { return }
        selection = kept
        if kept.isEmpty {
            detail = nil
            thumbnail = nil
            if archivedCommentID == nil {
                detailComments = []
                detailCommentsFetched = false
            }
            detailGeneration += 1
        }
    }

    private func fileURLs(for ids: Set<Int64>) -> [URL] {
        rows.filter { ids.contains($0.id) }.map { URL(fileURLWithPath: $0.path) }
    }

    private func available(_ urls: [URL]) -> [URL] {
        let present = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        let missing = urls.count - present.count
        if present.isEmpty {
            errorMessage = urls.count > 1
                ? "Those files aren't available. The archive may be offline."
                : "That file isn't available. The archive may be offline."
            return []
        }
        if missing > 0 {
            errorMessage = "\(missing) of the selected files aren't available."
        }
        return present
    }

    private func openWithDefaultApp(_ urls: [URL], resumeSeconds: TimeInterval?) {
        let present = available(urls)
        guard !present.isEmpty else { return }
        beginVLCTracking(present, appURL: nil, resumeSeconds: resumeSeconds)
        let failed = present.contains { !NSWorkspace.shared.open($0) }
        if failed {
            errorMessage = "The system couldn't open the selection."
        }
    }

    private func open(urls: [URL], appURL: URL, resumeSeconds: TimeInterval?) {
        let present = available(urls)
        guard !present.isEmpty else { return }
        beginVLCTracking(present, appURL: appURL, resumeSeconds: resumeSeconds)
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(present, withApplicationAt: appURL, configuration: configuration) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in
                self.errorMessage = message
            }
        }
    }

    private func resumeSeconds(for ids: Set<Int64>, fromStart: Bool) -> TimeInterval? {
        guard !fromStart, ids.count == 1, let id = ids.first else { return nil }
        guard let seconds = rows.first(where: { $0.id == id })?.resumePosition, seconds > 0 else { return nil }
        return seconds
    }

    private func beginVLCTracking(_ urls: [URL], appURL: URL?, resumeSeconds: TimeInterval?) {
        let application: URL?
        if let appURL {
            application = appURL
        } else if let first = urls.first {
            application = NSWorkspace.shared.urlForApplication(toOpen: first)
        } else {
            application = nil
        }
        guard let application, Bundle(url: application)?.bundleIdentifier == VLCScript.bundleID else { return }
        let resume = urls.count == 1 ? resumeSeconds : nil
        ensurePlayback().track(resumePath: urls.first?.path, resumeSeconds: resume)
    }

    private func ensurePlayback() -> PlaybackMonitor {
        if let playback { return playback }
        let monitor = PlaybackMonitor(
            onSample: { path, progress in
                await LibraryModel.shared.notePlayback(path: path, progress: progress)
            },
            onControlDenied: {
                LibraryModel.shared.reportVLCControlDenied()
            }
        )
        playback = monitor
        return monitor
    }

    private func samplePlaybackIfVLCIsOpen() {
        guard VLCScript.isRunning() else { return }
        ensurePlayback().sampleOnce()
    }

    private func reportVLCControlDenied() {
        guard !toldAboutVLCControl else { return }
        toldAboutVLCControl = true
        statusBanner = "Couldn't read the playback position from VLC. You can still mark videos watched."
    }

    /// Returns true when the path is in this library, even if the position did not move enough to store again.
    private func notePlayback(path: String, progress: WatchProgress) async -> Bool {
        guard let store else { return false }
        let normalized = LibraryPath.normalize(path)
        do {
            guard try await store.videoID(forPath: normalized) != nil else { return false }
            if let previous = lastNoted[normalized],
               previous.status == progress.status,
               abs(previous.position - progress.position) < 5 {
                return true
            }
            guard try await store.setWatch(path: normalized, progress: progress) else { return false }
        } catch {
            return false
        }
        lastNoted[normalized] = progress
        patchStartupWatch(path: normalized, progress: progress)
        if matchesFilter(progress.status),
           let index = rows.firstIndex(where: { LibraryPath.normalize($0.path) == normalized }) {
            rows[index].watchStatus = progress.status
            rows[index].watchPosition = progress.position
            // Date, title, and size stay put. Sorting here rewrites every row
            // while a video is playing, and the list then rebuilds on resize.
            if sortOrder.contains(where: { $0.keyPath == \VideoListRow.progressSort }) {
                applySort()
            }
        } else if let index = rows.firstIndex(where: { LibraryPath.normalize($0.path) == normalized }) {
            rows.remove(at: index)
        } else if matchesFilter(progress.status) {
            scheduleReload()
        }
        if var current = detail, LibraryPath.normalize(current.path) == normalized {
            current.watchStatus = progress.status
            current.watchPosition = progress.position
            detail = current
        }
        return true
    }

    private func matchesFilter(_ status: WatchStatus) -> Bool {
        switch watchFilter {
        case .all: true
        case .unfinished: status != .watched
        case .inProgress: status == .inProgress
        case .watched: status == .watched
        }
    }

    private func pickApplication() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application, .applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        panel.message = "Choose an app to open videos."
        guard panel.runModal() == .OK else { return nil }
        return panel.url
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
            return startupSnapshot.matches(revision: revision, databaseSize: revision.stamp)
        } catch {
            return false
        }
    }

    private func captureStartupSnapshot() async {
        guard let store, let startupDatabasePath else { return }
        let library = libraryToken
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
            guard library == libraryToken else { return }
            startupSnapshot = snapshot
            startupSaveTask?.cancel()
            startupSaveTask = nil
            await StartupCache.save(snapshot, databasePath: startupDatabasePath)
        } catch {
            return
        }
    }

    private func patchStartupWatch(path: String, progress: WatchProgress) {
        if let updated = progress.updatedAt?.timeIntervalSince1970, let listed = listedRevision {
            listedRevision?.newestWatchUpdate = max(listed.newestWatchUpdate, updated)
        }
        guard var snapshot = startupSnapshot else { return }
        guard let index = snapshot.rows.firstIndex(where: { LibraryPath.normalize($0.path) == path }) else { return }
        snapshot.rows[index].watchStatus = progress.status
        snapshot.rows[index].watchPosition = progress.position
        if let updated = progress.updatedAt?.timeIntervalSince1970 {
            snapshot.revision.newestWatchUpdate = max(snapshot.revision.newestWatchUpdate, updated)
        }
        snapshot.databaseSize = snapshot.revision.stamp
        startupSnapshot = snapshot
        scheduleStartupSave()
    }

    /// The file holds the whole list, so small changes are written together every few minutes and when the app quits.
    /// If the app is killed first, the next launch sees an old revision and reads the list again.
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

    private func saveStartupBeforeQuitting() {
        guard startupSaveTask != nil, let startupSnapshot, let startupDatabasePath else { return }
        startupSaveTask = nil
        try? StartupCache.write(startupSnapshot, databasePath: startupDatabasePath)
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

    /// SwiftUI sometimes restores a frame that hangs off the current display.
    /// Nudge the main window back into the visible area without recentering a window that already fits.
    private static func bringMainWindowOnScreen() {
        Task { @MainActor in
            moveMainWindowOnScreen()
            try? await Task.sleep(for: .milliseconds(400))
            moveMainWindowOnScreen()
        }
    }

    private static func moveMainWindowOnScreen() {
        for window in NSApp.windows where window.isVisible && window.canBecomeMain {
            let screen = window.screen
                ?? NSScreen.screens.first { $0.frame.intersects(window.frame) }
                ?? NSScreen.main
            guard let screen else { continue }
            let visible = screen.visibleFrame
            var frame = window.frame
            guard !visible.contains(frame) else { continue }
            if frame.width > visible.width { frame.size.width = visible.width }
            if frame.height > visible.height { frame.size.height = visible.height }
            if frame.maxX > visible.maxX { frame.origin.x = visible.maxX - frame.width }
            if frame.minX < visible.minX { frame.origin.x = visible.minX }
            if frame.maxY > visible.maxY { frame.origin.y = visible.maxY - frame.height }
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
            window.setFrame(frame, display: true)
        }
    }

    private static func libraryOverride() -> URL? {
        let args = CommandLine.arguments
        if let flag = args.firstIndex(of: "--library"), flag + 1 < args.count {
            let expanded = (args[flag + 1] as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        }
        if let env = ProcessInfo.processInfo.environment["YTVIEWER_LIBRARY"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return nil
    }

    private static func savedLibraryURL() -> URL? {
        if let data = UserDefaults.standard.data(forKey: "libraryBookmark") {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ) {
                if stale, let refreshed = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
                    UserDefaults.standard.set(refreshed, forKey: "libraryBookmark")
                }
                return url
            }
        }
        if let path = UserDefaults.standard.string(forKey: "libraryPath") {
            return URL(fileURLWithPath: path)
        }
        return nil
    }
}

/// Retry lists stay in Application Support on this Mac. They are not part of the shared app-data folder.
private enum LocalRetries {
    static var tags: URL { AppDataStore.defaultRoot().appendingPathComponent("tag-retry.json") }
    static var comments: URL { AppDataStore.defaultRoot().appendingPathComponent("comment-retry.json") }
    static var thumbnails: URL { AppDataStore.defaultRoot().appendingPathComponent("thumbnail-retry.json") }
    /// Written after the empty fetches from the old comment limit are cleared once.
    static var commentRefetch: URL { AppDataStore.defaultRoot().appendingPathComponent("comment-refetch-empty") }
}

struct ServerLibrary: Identifiable, Equatable, Sendable {
    var database: String
    var title: String
    var id: String { database }
}

enum ListPresentation {
    case welcome
    case scanning
    case noVideos
    case noMatches
    case filteredEmpty
    case videos
}

enum LibraryLayout: String, CaseIterable, Sendable, Hashable {
    case list
    case grid
}
