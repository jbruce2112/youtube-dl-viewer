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
    var folderRequest: VideoFolderRequest?
    /// Videos the last rescan found missing and kept. The window asks whether to remove them.
    var missingVideos: Int?
    var indexServerURL = ""
    var indexTokenIsSet = false
    var collections: [VideoCollection] = []
    var collectionTag: String?
    /// What the server is asking YouTube for.
    var youTube = YouTubeStatus()
    var groupingCompleted = 0
    var groupingTotal = 0
    var groupingRunning = false
    var groupingNote: JobNote?
    var groupingDetail: String?
    /// When the server's pause ends. Nil when grouping is not paused.
    var groupingPausedUntil: Double?
    var frameCompleted = 0
    var frameTotal = 0
    var frameRunning = false
    var frameNote: JobNote?
    /// Files the server found sound and no picture in.
    var soundOnlyVideos: Set<Int64> = []
    var detailComments: [SavedComment] = []
    var detailCommentsFetched = false
    /// Nil until the server has said so.
    var serverKeyConfigured: Bool?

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
    /// Progress that is on its way to the server.
    private var savingWatch: [String: WatchProgress] = [:]
    /// By normalized path. Nil until a library is open.
    private var unsaved: UnsavedWatches?
    /// Normalized paths that the server has in this library.
    private var knownPaths: Set<String> = []
    /// Goes up with each video that is asked for, so a late answer for an earlier one does not replace it.
    private var playGeneration = 0
    /// Videos that were marked by hand while they were in this window's player. The player leaves the mark alone until the
    /// video is played again. The value is whether the video was already in its last seconds.
    private var heldMarks: [String: Bool] = [:]
    /// The whole list as the server last sent it. While it is current, the startup snapshot is made from it.
    private var lastFullList: (revision: IndexRevision, rows: [VideoListRow])?
    private var startupDatabasePath: String?
    private var startupSnapshot: StartupSnapshot?
    /// Set while the list in memory is newer than the one on disk.
    private var startupSaveTask: Task<Void, Never>?
    private var quitObserver: NSObjectProtocol?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectTarget: (archive: URL?, database: String?)?
    private var toldAboutVLCControl = false
    private var activeObserver: NSObjectProtocol?
    /// The server's revision when `rows` was read. The startup snapshot can be newer than what is listed.
    private var listedRevision: IndexRevision?
    /// The revision whose videos the server jobs were last watched for. Nil until the library has opened.
    private var fetchedRevision: IndexRevision?
    private var changeCheck: Task<Void, Never>?
    private var changeTimer: Task<Void, Never>?
    private var groupingTask: Task<Void, Never>?
    private var groupingToken = 0
    private var youTubeTask: Task<Void, Never>?
    private var youTubeToken = 0
    private var youTubeWatchWanted = false
    /// When the newest video already shown was finished.
    private var youTubeNewest = 0.0
    private var youTubeUnsaved = 0

    private var frameTask: Task<Void, Never>?
    private var frameToken = 0
    private var frameWatchWanted = false
    /// When the newest server frame already in the list was saved. Zero asks for all of them.
    private var frameNewest = 0.0
    private var frameUnsaved = 0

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
            _ = await self.notePlayback(path: path, progress: progress, fromThisWindow: true)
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

    /// Showing the saved list, because the server doesn't answer or has not answered yet.
    var isOffline: Bool { folderURL != nil && store == nil }

    /// Changes when a different library or server connection is open. Nil without one.
    var connectionID: ObjectIdentifier? { store.map { ObjectIdentifier($0) } }

    /// What the other windows say while no server is connected.
    var noServerNote: String {
        folderURL == nil ? "Set the index server in Settings." : "The index server isn't available."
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
        // Otherwise the list would come back with an older place than the one that was reached here.
        await saveWaitingWatches()
        // An unreachable server is asked again next time.
        guard let info = try? await store.info() else { return }
        guard library == libraryToken, !isScanning, let fetchedRevision else { return }
        lastScan = info.scan.finishedAt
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
            startSubjectGrouping()
        } else if groupingPausedUntil != nil {
            // The pause may be over, or another device may have ended it.
            startSubjectGrouping(announce: false)
        }
        // The server may have started on new videos since the last look.
        watchYouTube()
        watchFrames()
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
        stopSubjectGrouping()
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
            guard generation == scanGeneration else { return }
            await captureStartupSnapshot()
        }
    }

    /// Follows the server's work, and starts the grouping that a rescan or a new connection stopped.
    private func startJobs() {
        fetchedRevision = listedRevision ?? .empty
        watchYouTube()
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
            await loadDetail(id: id)
        } else {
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
        guard let (videoID, progressPath) = videos(for: ids).first else { return }
        playGeneration += 1
        let generation = playGeneration
        Task {
            do {
                guard let store else {
                    errorMessage = folderURL == nil
                        ? "Add the index server in Settings."
                        : "The index server isn't available, so this video can't be played."
                    return
                }
                let resume = fromStart ? nil : try await currentPosition(of: videoID, path: progressPath, on: store)
                let ticket = try await store.playbackTicket(videoID: videoID)
                guard generation == playGeneration else { return }
                guard let url = Self.mediaURL(ticket: ticket) else {
                    errorMessage = "Couldn't play that video."
                    return
                }
                try viewer.play(url: url, resume: resume, progressPath: progressPath)
                heldMarks[LibraryPath.normalize(progressPath)] = nil
                noteViewed([videoID])
            } catch {
                guard generation == playGeneration else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func continuePlayback(path: String, from position: TimeInterval) {
        playGeneration += 1
        let generation = playGeneration
        Task {
            do {
                guard let store, let videoID = try await store.videoID(forPath: path) else { return }
                let ticket = try await store.playbackTicket(videoID: videoID)
                guard generation == playGeneration, viewer.path == path,
                      let url = Self.mediaURL(ticket: ticket) else { return }
                try viewer.play(url: url, resume: position, progressPath: path)
            } catch {
                guard generation == playGeneration else { return }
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
        noteViewed(videos(for: ids).map(\.id))
        Task {
            let resume = await resumeInOtherApp(for: ids, fromStart: fromStart)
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
    }

    func chooseAppAndOpen(ids: Set<Int64>) {
        guard let appURL = pickApplication() else { return }
        let present = fileURLs(for: ids).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !present.isEmpty else {
            playInline(ids: ids)
            return
        }
        noteViewed(videos(for: ids).map(\.id))
        Task { open(urls: present, appURL: appURL, resumeSeconds: await resumeInOtherApp(for: ids, fromStart: false)) }
    }

    func mark(_ ids: Set<Int64>, watched: Bool) {
        let progress = watched ? WatchRules.markWatched() : WatchRules.markUnwatched()
        let held = playingPath(in: ids)
        if let held {
            heldMarks[held] = viewer.currentSample()?.1.status == .watched
        }
        Task {
            await apply(.watch(progress), to: ids) { store in
                do {
                    for id in ids {
                        try await store.setWatch(videoID: id, progress: progress)
                        if let path = self.videos(for: [id]).first?.path {
                            let normalized = LibraryPath.normalize(path)
                            self.lastNoted[normalized] = progress
                            // A place that is still waiting to be saved is older than this.
                            self.unsaved?.forget(normalized)
                        }
                    }
                } catch {
                    if let held { self.heldMarks[held] = nil }
                    throw error
                }
            }
            if selection.count == 1, let id = selection.first {
                await loadDetail(id: id)
            }
        }
    }

    /// The normalized path of the video in this window's player, if it is one of these and has not ended.
    private func playingPath(in ids: Set<Int64>) -> String? {
        guard let path = viewer.path.map(LibraryPath.normalize), !viewer.player.didReachEnd else { return nil }
        let isListed = rows.contains { ids.contains($0.id) && LibraryPath.normalize($0.path) == path }
        let isOpen = detail.map { ids.contains($0.id) && LibraryPath.normalize($0.path) == path } ?? false
        return isListed || isOpen ? path : nil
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

    /// Shows the videos in Finder, through the folder where this Mac sees the server's library.
    func reveal(ids: Set<Int64>) {
        guard let library = startupDatabasePath else { return }
        reveal(videos(for: ids).map(\.path), library: library, picked: nil)
    }

    private func reveal(_ paths: [String], library: String, picked: String?) {
        guard !paths.isEmpty else { return }
        let storedRoot = folderURL?.path
        let chosen = picked ?? VideoFolderSetting.folder(for: library)
        Task {
            // A share that has stopped answering can hold up a file check, so it runs away from the window.
            let search = await Task.detached {
                VideoFolder.find(
                    paths,
                    storedRoot: storedRoot,
                    chosen: chosen,
                    earlier: picked == nil ? Self.savedLibraryURL()?.path : nil
                )
            }.value
            guard library == startupDatabasePath else { return }
            if case .found(let files) = search {
                if let picked { VideoFolderSetting.save(picked, for: library) }
                NSWorkspace.shared.activateFileViewerSelecting(files.map { URL(fileURLWithPath: $0) })
            } else {
                folderRequest = VideoFolderRequest(paths: paths, library: library, search: search)
            }
        }
    }

    /// Asks where the library is on this Mac, then shows the videos that `request` was about.
    func chooseVideoFolder(for request: VideoFolderRequest) {
        guard request.library == startupDatabasePath else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds the library's videos, as this Mac sees it."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        reveal(request.paths, library: request.library, picked: folder.path)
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

    func fetchFromYouTubeNow() {
        changeYouTube { try await $0.startYouTube() }
    }

    func pauseFetchingFromYouTube() {
        changeYouTube { try await $0.pauseYouTube() }
    }

    private func changeYouTube(_ change: @escaping @Sendable (RemoteIndex) async throws -> YouTubeStatus) {
        guard let store else { return }
        let token = youTubeToken
        Task {
            do {
                let status = try await change(store)
                guard token == youTubeToken else { return }
                youTube = status
            } catch {
                guard token == youTubeToken else { return }
                errorMessage = error.localizedDescription
            }
            watchYouTube()
        }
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

    func dismissDuplicates(_ ids: [Int64], from others: [Int64], dismissed: Bool) async throws -> DuplicateReport? {
        try await store?.dismissDuplicates(ids, from: others, dismissed: dismissed)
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

    func groupSubjectsNow() {
        startSubjectGrouping()
    }

    func pauseGroupingSubjects() {
        changeGroupingPause { try await $0.pauseGrouping() }
    }

    func resumeGroupingSubjects() {
        changeGroupingPause { try await $0.resumeGrouping() }
    }

    private func changeGroupingPause(_ change: @escaping @Sendable (RemoteIndex) async throws -> IndexGroupStatus) {
        guard let store else { return }
        stopGroupingWatch()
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
            startSubjectGrouping(announce: false)
        }
    }

    private func refreshCollections() async {
        do {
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

    private func loadSavedComments(youtubeID: String, generation: Int) async {
        guard let store else { return }
        do {
            let saved = try await store.comments(for: youtubeID)
            guard generation == detailGeneration else { return }
            if let saved {
                detailComments = saved
                detailCommentsFetched = true
            } else if !detailCommentsFetched {
                // An older server can't do this. The video then waits for its turn.
                _ = try? await store.fetchFirst(youtubeID: youtubeID)
                watchYouTube()
            }
        } catch {
            guard generation == detailGeneration else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Follows what the server asks YouTube for. The server decides when to start, so this only watches.
    /// It ends when the server is idle.
    private func watchYouTube() {
        youTubeWatchWanted = true
        guard youTubeTask == nil, store != nil else { return }
        let token = youTubeToken
        youTubeTask = Task { await self.runYouTubeWatch(token: token) }
    }

    private func stopYouTubeWatch() {
        youTubeToken += 1
        youTubeTask?.cancel()
        youTubeTask = nil
        youTubeWatchWanted = false
        youTube = YouTubeStatus()
        youTubeNewest = 0
        youTubeUnsaved = 0
    }

    private func runYouTubeWatch(token: Int) async {
        defer {
            if token == youTubeToken { youTubeTask = nil }
        }
        guard let store else { return }
        var failures = 0
        while token == youTubeToken, youTubeWatchWanted || youTube.running {
            youTubeWatchWanted = false
            do {
                let status = try await store.youTubeStatus()
                guard token == youTubeToken else { return }
                failures = 0
                if youTube != status { youTube = status }
                await showFinishedVideos(status.finished.filter { $0.at > youTubeNewest }, store: store, token: token)
                guard token == youTubeToken else { return }
                if youTubeUnsaved >= 20 || (youTubeUnsaved > 0 && !status.running) {
                    youTubeUnsaved = 0
                    await captureStartupSnapshot()
                }
            } catch {
                // A few tries cover a dropped request. An older server says so in the sidebar.
                guard token == youTubeToken else { return }
                failures += 1
                guard failures < 5 else {
                    youTube = YouTubeStatus()
                    youTube.note = error.localizedDescription
                    youTube.needsAttention = true
                    return
                }
                youTubeWatchWanted = true
            }
            guard token == youTubeToken else { return }
            if youTube.running || failures > 0 {
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Shows what has arrived for the videos the server just finished.
    private func showFinishedVideos(_ finished: [YouTubeStatus.Finished], store: RemoteIndex, token: Int) async {
        guard let newest = finished.map(\.at).max() else { return }
        youTubeNewest = newest
        youTubeUnsaved += finished.count
        _ = showServerThumbnails(finished.flatMap(\.thumbnails))
        // New tags give the server videos to group, and a download that found nothing gives it a frame to take.
        startSubjectGrouping(announce: false)
        watchFrames()

        let generation = detailGeneration
        guard !detailCommentsFetched,
              let open = detail?.videoID?.trimmingCharacters(in: .whitespacesAndNewlines),
              finished.contains(where: { $0.youtubeID == open }),
              let comments = try? await store.comments(for: open),
              token == youTubeToken, generation == detailGeneration else { return }
        detailComments = comments
        detailCommentsFetched = true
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
                frameUnsaved += showServerThumbnails(status.ready)
                // The YouTube watch saves the list too, so a short run between two misses does not.
                if frameUnsaved >= 20 || (frameUnsaved > 0 && !status.running && !youTube.running) {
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

    /// Puts new thumbnails in the list with one change to `rows`. Returns how many rows changed.
    private func showServerThumbnails(_ ready: [ThumbnailReady]) -> Int {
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

    private func startSubjectGrouping(announce: Bool = true) {
        guard groupingTask == nil, !isScanning, store != nil else { return }
        let token = groupingToken
        groupingTask = Task { await self.watchGrouping(token: token, announce: announce) }
    }

    /// The server starts grouping again after the rescan or the new connection that this makes way for.
    private func stopSubjectGrouping() {
        stopGroupingWatch()
        let store = store
        Task { try? await store?.stopGrouping() }
    }

    private func stopGroupingWatch() {
        groupingToken += 1
        groupingTask?.cancel()
        groupingTask = nil
        groupingRunning = false
    }

    private func showGrouping(_ status: IndexGroupStatus) {
        groupingRunning = status.running
        groupingCompleted = status.assigned
        groupingTotal = status.total
        groupingPausedUntil = status.pausedUntil
        if let until = status.pausedUntil {
            groupingNote = .attention(PauseNote.grouping(until: until))
        } else {
            groupingNote = status.note.map {
                JobNote(text: $0, needsAttention: !SubjectGrouping.isSettled(note: $0))
            }
        }
        groupingDetail = status.detail
        serverKeyConfigured = status.keyConfigured
    }

    private func watchGrouping(token: Int, announce: Bool) async {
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
            if announce {
                _ = try await store.startGrouping()
            }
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
            guard wasRunning || announce, token == groupingToken else { return }
            // The startup list is saved once, now that the subjects are complete.
            try? await reloadSubjectCollections()
            await captureStartupSnapshot()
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
        stopSubjectGrouping()
        stopFrameWatch()
        stopYouTubeWatch()
        libraryToken += 1
        forgetThumbnails()
        collectionTag = nil
        collections = []
        detailComments = []
        detailCommentsFetched = false
        groupingNote = nil
        groupingDetail = nil
        groupingPausedUntil = nil
        groupingCompleted = 0
        groupingTotal = 0
        serverKeyConfigured = nil
        scanGeneration += 1
        scanSession?.cancel()
        playback?.stop()
        playGeneration += 1
        if let (path, progress) = viewer.currentSample() {
            // Sent when this library is open again.
            let normalized = LibraryPath.normalize(path)
            if !isHeld(normalized, progress) { unsaved?.keep(progress, for: normalized) }
        }
        unsaved = nil
        knownPaths = []
        viewer.stop()
        lastNoted = [:]
        isScanning = false
        scanProgress = nil
        statusBanner = nil
        store = nil
        lastFullList = nil
        fetchedRevision = nil
        clearShownLibrary()
        serverLibraries = []
        let attempt = libraryToken

        guard let base = IndexSettings.url(), let token = IndexSettings.token() else {
            statusBanner = "Add the index server in Settings."
            return
        }
        indexServerURL = base.absoluteString

        let preferredPath = preferredArchive.map { LibraryPath.normalize($0.path) }
        let savedDatabase = UserDefaults.standard.string(forKey: IndexSettings.databaseKey)
        // The last list shows at once. The server can take a minute or more to fail.
        if let expected = database ?? savedDatabase,
           showSavedLibrary(IndexSettings.snapshotKey(base: base, database: expected)) {
            statusBanner = "Connecting…"
        }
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
                clearShownLibrary()
                statusBanner = "The index server has no library yet. Add the archive folder on the server."
                return
            } else {
                clearShownLibrary()
                statusBanner = "This server has more than one library."
                return
            }

            UserDefaults.standard.set(entry.database, forKey: IndexSettings.databaseKey)
            let snapshotKey = IndexSettings.snapshotKey(base: base, database: entry.database)
            if startupDatabasePath != snapshotKey {
                // The list that showed while connecting, if any, is another library's.
                clearShownLibrary()
                _ = showSavedLibrary(snapshotKey)
                startupDatabasePath = snapshotKey
            }
            let remote = RemoteIndex(baseURL: base, token: token, database: entry.database)
            store = remote
            let info = try await remote.info()
            guard attempt == libraryToken else { return }
            folderURL = URL(fileURLWithPath: info.archivePath, isDirectory: true)
            serverKeyConfigured = info.keyConfigured
            statusBanner = nil
            unsaved = UnsavedWatches(library: snapshotKey)
            // Cards that showed before the app connected had no server to ask for their pictures.
            forgetThumbnails()
        } catch {
            guard attempt == libraryToken else { return }
            store = nil
            waitForServer(preferredArchive: preferredArchive, database: database)
            if startupSnapshot != nil {
                statusBanner = "The index server isn't available. Showing the library from the last time it opened. This app connects again when the server is back."
                return
            }
            clearShownLibrary()
            errorMessage = error.localizedDescription
            statusBanner = error.localizedDescription
            return
        }
        await saveWaitingWatches()
        guard attempt == libraryToken else { return }
        // A video picked while the app was connecting has no details yet.
        if selection.count == 1, let id = selection.first { await loadDetail(id: id) }
        if await !startupSnapshotIsCurrent() {
            await reloadAndWait()
            await refreshCollections()
            await captureStartupSnapshot()
        }
        guard attempt == libraryToken else { return }
        startJobs()
        refreshAvailabilityInBackground()
    }

    /// Shows the list from the last time this library was open. False when there is none.
    private func showSavedLibrary(_ key: String) -> Bool {
        guard let snapshot = StartupCache.load(databasePath: key) else { return false }
        startupDatabasePath = key
        applyStartupSnapshot(snapshot)
        if let root = snapshot.scan.rootPath, !root.isEmpty {
            folderURL = URL(fileURLWithPath: root, isDirectory: true)
        }
        return true
    }

    private func clearShownLibrary() {
        rows = []
        selection = []
        detail = nil
        thumbnail = nil
        detailGeneration += 1
        collections = []
        libraryCount = 0
        favoriteCount = 0
        recentCount = 0
        lastScan = nil
        folderURL = nil
        listedRevision = nil
        startupSnapshot = nil
        startupDatabasePath = nil
    }

    private func performScan(generation: Int, started: Date, confirmedRemovals: Int?) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
                self.startJobs()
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
                pruneSelectionIfBrowsing()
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
                await loadSavedComments(youtubeID: youtubeID, generation: generation)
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
            detailComments = []
            detailCommentsFetched = false
            detailGeneration += 1
        }
    }

    /// These videos in the order of the list. A search can hide the selected video while its details stay open,
    /// so that one counts too.
    private func videos(for ids: Set<Int64>) -> [(id: Int64, path: String)] {
        let listed = rows.filter { ids.contains($0.id) }.map { (id: $0.id, path: $0.path) }
        guard let detail, ids.contains(detail.id), !listed.contains(where: { $0.id == detail.id }) else { return listed }
        return listed + [(id: detail.id, path: detail.path)]
    }

    private func fileURLs(for ids: Set<Int64>) -> [URL] {
        videos(for: ids).map { URL(fileURLWithPath: $0.path) }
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

    /// Another device may have played this video since the list was read, so the server says where to go on.
    private func currentPosition(of id: Int64, path: String, on store: RemoteIndex) async throws -> TimeInterval? {
        let key = LibraryPath.normalize(path)
        await saveWaitingWatches()
        let saving = savingWatch[key]
        let stored = try await store.detail(id: id)
        // What this Mac is still saving is newer than what the server just said.
        let position = (savingWatch[key] ?? unsaved?.waiting[key] ?? saving)?.resumePosition ?? stored?.resumePosition ?? 0
        return position > 0 ? position : nil
    }

    /// Another app can play the file without the server, so this doesn't wait long for it.
    private func resumeInOtherApp(for ids: Set<Int64>, fromStart: Bool) async -> TimeInterval? {
        guard !fromStart, ids.count == 1, let (id, path) = videos(for: ids).first else { return nil }
        let listed = rows.first(where: { $0.id == id })?.resumePosition
            ?? (detail?.id == id ? detail?.resumePosition : nil) ?? 0
        let known = listed > 0 ? listed : nil
        guard let store else { return known }
        let asking = Task { try await currentPosition(of: id, path: path, on: store) }
        let limit = Task {
            try await Task.sleep(for: .seconds(2))
            asking.cancel()
        }
        defer { limit.cancel() }
        do {
            return try await asking.value
        } catch {
            return known
        }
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
    private func notePlayback(path: String, progress: WatchProgress, fromThisWindow: Bool = false) async -> Bool {
        guard let store else { return false }
        let normalized = LibraryPath.normalize(path)
        let library = libraryToken
        // Another app can play any file. This window only plays the library's.
        if !fromThisWindow, !knownPaths.contains(normalized) {
            guard (try? await store.videoID(forPath: normalized)) != nil, library == libraryToken else { return false }
            knownPaths.insert(normalized)
        }
        let previous = lastNoted[normalized]
        if let previous,
           previous.status == progress.status,
           abs(previous.position - progress.position) < 5 {
            return true
        }
        if fromThisWindow, isHeld(normalized, progress) { return true }
        // Kept until the server has it. The app can be closed before the server answers.
        let progress = unsaved?.keep(progress, for: normalized) ?? progress
        savingWatch[normalized] = progress
        defer { if savingWatch[normalized] == progress { savingWatch[normalized] = nil } }
        let answer: (updated: Bool, watch: StoredWatch?)
        do {
            answer = try await store.setWatch(path: normalized, progress: progress)
        } catch {
            forgetIfRefused(progress, path: normalized, error: error, library: library)
            return true
        }
        guard library == libraryToken else { return false }
        unsaved?.forget(progress, for: normalized)
        guard answer.updated else {
            knownPaths.remove(normalized)
            return false
        }
        // Marked by hand while this was on its way.
        if fromThisWindow, isHeld(normalized, progress) { return true }
        lastNoted[normalized] = progress
        showWatch(path: normalized, progress: progress, previous: previous, stored: answer.watch)
        return true
    }

    /// Sends the places that the server did not get, now that it may be back.
    private func saveWaitingWatches() async {
        guard let store, let waiting = unsaved?.waiting, !waiting.isEmpty else { return }
        let library = libraryToken
        for (path, progress) in waiting {
            guard savingWatch[path] == nil, unsaved?.waiting[path] == progress else { continue }
            let answer: (updated: Bool, watch: StoredWatch?)
            do {
                answer = try await store.setWatch(path: path, progress: progress)
            } catch {
                forgetIfRefused(progress, path: path, error: error, library: library)
                if (error as? StoreError)?.isServerUnavailable == true { return }
                continue
            }
            guard library == libraryToken else { return }
            // A newer place was saved in the meantime, or another device went on with this video.
            guard unsaved?.forget(progress, for: path) == true, answer.updated, answer.watch?.isChange != false else { continue }
            showWatch(path: path, progress: progress, previous: lastNoted[path], stored: answer.watch)
            lastNoted[path] = progress
        }
    }

    /// Without a server the place is kept. A refusal would only be repeated.
    private func forgetIfRefused(_ progress: WatchProgress, path: String, error: Error, library: Int) {
        guard library == libraryToken, (error as? StoreError)?.isServerUnavailable != true else { return }
        unsaved?.forget(progress, for: path)
    }

    /// The paths in the list come from the index, which has them normalized. Normalizing each one again here would take
    /// longer than everything else, every few seconds while a video plays.
    private func showWatch(path normalized: String, progress: WatchProgress, previous: WatchProgress?, stored: StoredWatch?) {
        patchStartupWatch(path: normalized, progress: progress, stored: stored)
        let listed = rows.firstIndex { $0.path == normalized }
        if matchesFilter(progress.status), let index = listed {
            var row = rows[index]
            row.watchStatus = progress.status
            row.watchPosition = progress.position
            rows[index] = row
            // Date, title, and size stay put. Sorting here rewrites every row
            // while a video is playing, and the list then rebuilds on resize.
            if !recentOnly, sortOrder.contains(where: { $0.keyPath == \VideoListRow.progressSort }) {
                applySort()
            }
        } else if let index = listed {
            rows.remove(at: index)
        } else if matchesFilter(progress.status), !(previous.map { matchesFilter($0.status) } ?? (watchFilter == .all)) {
            // It belongs in this filter from now on. Otherwise a search or a collection leaves it out, and still would.
            scheduleReload()
        }
        if var current = detail, LibraryPath.normalize(current.path) == normalized {
            current.watchStatus = progress.status
            current.watchPosition = progress.position
            detail = current
        }
    }

    /// Playing on to the end still counts as watched, unless the mark was made in the last seconds.
    private func isHeld(_ normalized: String, _ progress: WatchProgress) -> Bool {
        guard let wasEnding = heldMarks[normalized] else { return false }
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
            let saved = startupSnapshot.map { (revision: $0.revision, rows: $0.rows) }
            let current = [lastFullList, saved].compactMap { $0 }.first {
                !info.revision.hasOtherList(than: $0.revision)
                    && info.revision.newestThumbnailFetch == $0.revision.newestThumbnailFetch
            }
            let listed: [VideoListRow]
            if let current {
                listed = current.rows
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

    private func patchStartupWatch(path: String, progress: WatchProgress, stored: StoredWatch?) {
        listedRevision?.note(stored, at: progress.updatedAt)
        guard let index = startupSnapshot?.rows.firstIndex(where: { $0.path == path }) else { return }
        startupSnapshot?.note(progress, row: index, stored: stored)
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

    private nonisolated static func savedLibraryURL() -> URL? {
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
