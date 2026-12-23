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
    var tagFetchCompleted = 0
    var tagFetchTotal = 0
    var tagFetchRetries = 0
    var tagFetchRunning = false
    var tagFetchNote: String?
    var groupingCompleted = 0
    var groupingTotal = 0
    var groupingRunning = false
    var groupingNote: String?
    var groupingDetail: String?
    var commentFetchCompleted = 0
    var commentFetchTotal = 0
    var commentFetchRetries = 0
    var commentFetchRunning = false
    var commentFetchNote: String?
    var commentFetchCurrentID: String?
    var detailComments: [SavedComment] = []
    var detailCommentsFetched = false
    var archivedComments: [CommentArchiveEntry] = []
    var archivedCommentID: String?
    var archivedComment: CommentArchiveEntry?
    var apiKeyIsSet = false
    var apiKeyFromEnvironment = false

    private var store: LibraryStore?
    private var didStart = false
    private var scanGeneration = 0
    private var scanSession: ScanSession?
    private var libraryToken = 0
    private var detailGeneration = 0
    private var reloadWanted = false
    private var reloadTask: Task<Void, Never>?
    private var accessedURL: URL?
    let viewer = InlineViewer()
    private var playback: PlaybackMonitor?
    private var lastNoted: [String: WatchProgress] = [:]
    private var startupDatabasePath: String?
    private var startupSnapshot: StartupSnapshot?
    private var startupSaveTask: Task<Void, Never>?
    private var toldAboutVLCControl = false
    private var activeObserver: NSObjectProtocol?
    private var persistLibrary = false
    private var appDataAccess: URL?
    private var tagFetchTask: Task<Void, Never>?
    private var tagFetchToken = 0
    private var tagFetchSuppressed = false
    private let tagFetchBox = TagFetchBox()
    private var groupingTask: Task<Void, Never>?
    private var groupingToken = 0
    private var groupingSuppressed = false
    private var tagRetryWake: Task<Void, Never>?
    private var groupingRetryWake: Task<Void, Never>?
    private var tagRetries = BackgroundRetryList.load(from: LocalRetries.tags)
    private var groupingRetries = BackgroundRetryList.load(from: LocalRetries.grouping)
    private var commentFetchTask: Task<Void, Never>?
    private var commentFetchToken = 0
    private var commentFetchSuppressed = false
    private let commentFetchBox = TagFetchBox()
    private var commentRetryWake: Task<Void, Never>?
    private var commentRetries = BackgroundRetryList.load(from: LocalRetries.comments)
    private var commentPriorityID: String?

    private init() {
        UserDefaults.standard.register(defaults: ["includeSubfolders": true])
        let raw = UserDefaults.standard.string(forKey: "searchScope") ?? SearchScope.all.rawValue
        searchScope = SearchScope(rawValue: raw) ?? .all
        let filterRaw = UserDefaults.standard.string(forKey: "watchFilter") ?? WatchFilter.all.rawValue
        watchFilter = WatchFilter(rawValue: filterRaw) ?? .all
        let savedRecent = UserDefaults.standard.bool(forKey: "recentOnly")
        favoritesOnly = savedRecent ? false : UserDefaults.standard.bool(forKey: "favoritesOnly")
        recentOnly = savedRecent
        let layoutRaw = UserDefaults.standard.string(forKey: "libraryLayout") ?? LibraryLayout.list.rawValue
        layout = LibraryLayout(rawValue: layoutRaw) ?? .list
        apiKeyFromEnvironment = APIKeyStore.environmentKey() != nil
        apiKeyIsSet = APIKeyStore.load() != nil
        if let saved = AppDataPreference.savedRoot() {
            appDataURL = saved
            appDataIsDefault = false
        } else {
            appDataURL = AppDataStore.defaultRoot()
            appDataIsDefault = true
        }
        viewer.onSample = { path, progress in
            _ = await self.notePlayback(path: path, progress: progress)
        }
    }

    var folderTitle: String {
        guard let name = folderURL?.lastPathComponent, !name.isEmpty else { return "YouTube DL Viewer" }
        return name
    }

    var subtitle: String {
        if isScanning { return "Scanning…" }
        if folderURL == nil { return "No archive chosen" }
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
        return "Choose a folder to begin"
    }

    var listPresentation: ListPresentation {
        if folderURL == nil { return .welcome }
        if !rows.isEmpty { return .videos }
        if isScanning { return .scanning }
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
            await openLibrary(override, persist: false)
        } else if let saved = Self.savedLibraryURL() {
            await openLibrary(saved, persist: false)
        }
        if CommandLine.arguments.contains("--rescan"), folderURL != nil {
            rescan()
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that contains your downloaded videos."
        if let folderURL {
            panel.directoryURL = folderURL
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await openLibrary(url, persist: true) }
    }

    func chooseAppDataFolder() {
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the app data folder."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose a folder for the video index and watch state. A folder on a shared drive can be used by other devices on your network."
        panel.directoryURL = appDataURL
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await switchAppData(to: url) }
    }

    func useDefaultAppDataFolder() {
        guard !appDataIsDefault else { return }
        guard !isScanning else {
            errorMessage = "Wait until the scan finishes before changing the app data folder."
            return
        }
        Task { await restoreDefaultAppData() }
    }

    func revealAppData() {
        let url = appDataURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            errorMessage = "The app data folder is unavailable. Connect the drive that holds the shared index, or choose another folder in Settings."
        }
    }

    func rescan() {
        guard let folderURL, !isScanning else { return }
        stopTagFetch(suppress: tagFetchSuppressed)
        stopCommentFetch(suppress: commentFetchSuppressed)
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
            await self.performScan(folder: folderURL, generation: generation, session: session, started: started)
        }
    }

    func stopScan() {
        scanSession?.cancel()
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

    /// Plays one video in this window. A multi-selection starts with the first file.
    func playInline(ids: Set<Int64>, fromStart: Bool = false) {
        let row = rows.first { ids.contains($0.id) }
        guard let row else { return }
        let url = URL(fileURLWithPath: row.path)
        guard !available([url]).isEmpty else { return }
        let resume = resumeSeconds(for: [row.id], fromStart: fromStart)
        do {
            try viewer.play(url: url, resume: resume)
            noteViewed([row.id])
        } catch {
            errorMessage = "Couldn't play that video."
        }
    }

    /// The first id is the most recently viewed.
    private func noteViewed(_ ids: [Int64]) {
        guard !ids.isEmpty else { return }
        Task {
            guard let store else { return }
            let now = Date()
            do {
                for (index, id) in ids.enumerated() {
                    try await store.recordView(videoID: id, at: now.addingTimeInterval(-Double(index)))
                }
                if recentOnly {
                    await reloadAndWait()
                } else {
                    recentCount = try await store.recentCount()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            await captureStartupSnapshot()
        }
    }

    func open(ids: Set<Int64>, playerID: String, fromStart: Bool = false) {
        noteViewed(rows.filter { ids.contains($0.id) }.map(\.id))
        let urls = fileURLs(for: ids)
        let resume = resumeSeconds(for: ids, fromStart: fromStart)
        if playerID == "system" {
            openWithDefaultApp(urls, resumeSeconds: resume)
            return
        }
        guard let appURL = Players.applicationURL(for: playerID) else {
            errorMessage = "That player isn't available. Opening with the default app."
            openWithDefaultApp(urls, resumeSeconds: resume)
            return
        }
        open(urls: urls, appURL: appURL, resumeSeconds: resume)
    }

    func chooseAppAndOpen(ids: Set<Int64>) {
        guard let appURL = pickApplication() else { return }
        noteViewed(rows.filter { ids.contains($0.id) }.map(\.id))
        open(urls: fileURLs(for: ids), appURL: appURL, resumeSeconds: resumeSeconds(for: ids, fromStart: false))
    }

    func mark(_ ids: Set<Int64>, watched: Bool) {
        let progress = watched ? WatchRules.markWatched() : WatchRules.markUnwatched()
        Task {
            guard let store else { return }
            do {
                for id in ids {
                    try await store.setWatch(videoID: id, progress: progress)
                    if let path = rows.first(where: { $0.id == id })?.path {
                        lastNoted[LibraryPath.normalize(path)] = progress
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            await reloadAndWait()
            await captureStartupSnapshot()
            if selection.count == 1, let id = selection.first {
                await loadDetail(id: id)
            }
        }
    }

    func setFavorite(_ ids: Set<Int64>, isFavorite: Bool) {
        Task {
            guard let store else { return }
            do {
                for id in ids {
                    try await store.setFavorite(videoID: id, isFavorite: isFavorite)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            await reloadAndWait()
            await captureStartupSnapshot()
            if selection.count == 1, let id = selection.first {
                await loadDetail(id: id)
            }
        }
    }

    func chooseDefaultApp() {
        guard let appURL = pickApplication() else { return }
        Players.saveCustom(appURL)
        UserDefaults.standard.set("custom", forKey: Players.preferredKey)
    }

    func reveal(ids: Set<Int64>) {
        let urls = fileURLs(for: ids)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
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
        startTagFetch()
    }

    func fetchCommentsNow() {
        startCommentFetch()
    }

    func stopFetchingComments() {
        stopCommentFetch(suppress: true)
        commentFetchNote = "Comment fetch stopped. Saved comments stay in the app data folder."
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
        tagFetchNote = "Tag fetch stopped. Fetched tags stay in the app data folder."
    }

    func saveAPIKey(_ raw: String) {
        do {
            try APIKeyStore.save(raw)
            apiKeyIsSet = APIKeyStore.load() != nil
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

    private func startTagFetch() {
        tagFetchSuppressed = false
        guard tagFetchTask == nil, !isScanning, folderURL != nil else { return }
        let token = tagFetchToken
        tagFetchTask = Task { await self.runTagFetch(token: token) }
    }

    private func startCommentFetch() {
        commentFetchSuppressed = false
        guard commentFetchTask == nil, !isScanning, folderURL != nil else { return }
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
            commentFetchNote = "yt-dlp is not available, so comments were not fetched."
            return
        }
        await performCommentPass(token: token)
    }

    private func performCommentPass(token: Int) async {
        guard let store, let executable = TagFetcher.executable() else { return }
        do {
            try await repairEmptyCommentFetchesIfNeeded(store: store)
        } catch {
            commentFetchNote = error.localizedDescription
            return
        }
        var queue: [CommentFetchTarget]
        do {
            queue = try await commentWorklist(store: store)
        } catch {
            commentFetchNote = error.localizedDescription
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
        while !queue.isEmpty {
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
            switch outcome {
            case .comments(let comments):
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
                    commentFetchRetries += 1
                }
            case .unavailable:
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
                    commentFetchRetries += 1
                }
                commentRetries.park(key)
            case .retry:
                commentFetchRetries += 1
            }
            commentFetchCompleted += 1
        }
        commentFetchCurrentID = nil
        commentRetries.write(to: LocalRetries.comments)
        guard token == commentFetchToken else { return }
        if savedChange {
            await captureStartupSnapshot()
        }
        if commentFetchRetries > 0 {
            let noun = commentFetchRetries == 1 ? "video" : "videos"
            commentFetchNote = "Comments saved. \(commentFetchRetries) \(noun) will be tried again next time."
        } else if savedChange {
            commentFetchNote = "Comments saved."
        } else {
            commentFetchNote = nil
        }
    }

    /// The first comment pass used a parent limit of 0, so every video was saved with no text.
    private func repairEmptyCommentFetchesIfNeeded(store: LibraryStore) async throws {
        let marker = LocalRetries.commentRefetch
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        _ = try await store.discardEmptyCommentFetches()
        let directory = marker.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: marker.path, contents: Data())
    }

    private func commentWorklist(store: LibraryStore) async throws -> [CommentFetchTarget] {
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
            tagFetchNote = "yt-dlp is not available, so YouTube tags were not fetched."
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
            if announce { tagFetchNote = error.localizedDescription }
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
        for target in queue {
            if Task.isCancelled || token != tagFetchToken { break }
            guard let url = TagFetcher.watchURL(videoID: target.videoID, webpageURL: target.webpageURL) else {
                continue
            }
            let outcome = await TagFetcher.fetch(executable: executable, url: url, processBox: tagFetchBox)
            if Task.isCancelled || token != tagFetchToken { break }
            let key = YouTubeTagLine.retryKey(videoID: target.videoID, webpageURL: target.webpageURL)
            switch outcome {
            case .tags(let tags):
                do {
                    try await store.saveFetchedTags(videoID: target.id, tags: tags)
                    tagRetries.clear(key)
                    savedChange = true
                    if !announce, !tags.isEmpty { startSubjectGrouping() }
                } catch {
                    if announce {
                        tagFetchRetries += 1
                    } else {
                        tagRetries.park(key, interval: BackgroundRetryList.day)
                    }
                }
            case .unavailable:
                // An empty row lets grouping use the title. Rewriting it on a later refusal
                // would change tag_fetch.fetched_at and force a full startup read.
                do {
                    if try await store.tagFetchExists(videoID: target.id) == false {
                        try await store.saveFetchedTags(videoID: target.id, tags: [])
                        savedChange = true
                    }
                } catch {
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
            if tagFetchRetries > 0 {
                tagFetchNote = "YouTube tags saved. \(tagFetchRetries) \(tagFetchRetries == 1 ? "video" : "videos") will be tried again next time."
            } else if savedChange {
                tagFetchNote = "YouTube tags saved."
            } else {
                tagFetchNote = nil
            }
            if savedChange || tagFetchRetries > 0 { scheduleReload() }
        }
    }

    /// Fresh videos, plus parked videos whose wait has elapsed. Videos still inside their wait are left out.
    private func tagWorklist(store: LibraryStore, includeFresh: Bool) async throws -> [TagFetchTarget] {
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
        guard !tagFetchSuppressed, tagFetchTask == nil, !isScanning else {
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

    private func startSubjectGrouping(announce: Bool = true) {
        guard !groupingSuppressed, groupingTask == nil, !isScanning, folderURL != nil else { return }
        let token = groupingToken
        groupingTask = Task { await self.runSubjectGrouping(token: token, announce: announce) }
    }

    private func stopSubjectGrouping(suppress: Bool) {
        if suppress { groupingSuppressed = true }
        groupingToken += 1
        groupingTask?.cancel()
        groupingTask = nil
        groupingRetryWake?.cancel()
        groupingRetryWake = nil
        groupingRunning = false
    }

    private func runSubjectGrouping(token: Int, announce: Bool) async {
        defer {
            if token == groupingToken {
                groupingRunning = false
                groupingTask = nil
                scheduleGroupingRetryWake()
            }
        }
        guard let store else { return }
        guard APIKeyStore.load() != nil else {
            apiKeyIsSet = false
            if announce {
                groupingNote = "Add an xAI API key in Settings to group videos by subject."
            }
            return
        }
        apiKeyIsSet = true
        if announce {
            groupingRunning = true
            groupingNote = nil
            groupingDetail = nil
        }
        var run = GroupingRun()
        var waitedForTagFetch = false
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
            if batch.isEmpty {
                let tagsAreArriving = tagFetchRunning || tagFetchTask != nil
                if tagsAreArriving || !waitedForTagFetch {
                    waitedForTagFetch = true
                    if tagsAreArriving, announce {
                        groupingDetail = "Waiting for YouTube tags."
                    }
                    do {
                        try await Task.sleep(nanoseconds: tagsAreArriving ? 2_000_000_000 : 1_000_000_000)
                    } catch {
                        return
                    }
                    continue
                }
                break
            }
            waitedForTagFetch = true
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
                        try? await reloadSubjectCollections()
                        await captureStartupSnapshot()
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
                if announce { groupingDetail = message }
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
            let before = run.deferred
            if run.record(batchIDs: batch.map(\.id), matched: matched.count, busy: busy) == .retry {
                let parked = run.deferred.subtracting(before)
                if !parked.isEmpty {
                    for id in parked {
                        groupingRetries.park(String(id))
                    }
                    groupingRetries.write(to: LocalRetries.grouping)
                }
                if !busy, announce {
                    groupingDetail = "The xAI API returned no subject list. Trying again."
                }
                do {
                    try await Task.sleep(nanoseconds: UInt64(max(run.waitSeconds, 1)) * 1_000_000_000)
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
        if announce {
            groupingNote = SubjectGrouping.finishedNote(
                assigned: groupingCompleted,
                total: groupingTotal,
                deferred: run.deferred.count
            )
        }
    }

    /// A video that stayed unreadable is parked for a week. The next launch skips it, so the sidebar stays quiet.
    private func scheduleGroupingRetryWake() {
        groupingRetryWake?.cancel()
        groupingRetryWake = nil
        guard !groupingSuppressed, APIKeyStore.load() != nil else { return }
        guard let wait = groupingRetries.waitSeconds(), wait > 0 else { return }
        let nanoseconds = UInt64(wait * 1_000_000_000)
        groupingRetryWake = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.startSubjectGrouping(announce: false)
        }
    }

    private func nextSubjectBatch(_ run: GroupingRun) async throws -> [SubjectCandidate] {
        guard let store else { return [] }
        var fetchLimit = SubjectGrouping.batchSize
        while true {
            let queue = try await store.subjectQueue(limit: fetchLimit)
            let pending = queue.filter {
                !run.deferred.contains($0.id) && !groupingRetries.isWaiting(String($0.id))
            }
            if !pending.isEmpty || queue.count < fetchLimit {
                return Array(pending.prefix(run.limit))
            }
            fetchLimit += SubjectGrouping.batchSize
            if fetchLimit > 4_096 { return [] }
        }
    }

    private func openLibrary(_ url: URL, persist: Bool) async {
        tagFetchSuppressed = false
        commentFetchSuppressed = false
        groupingSuppressed = false
        stopTagFetch(suppress: false)
        stopCommentFetch(suppress: false)
        stopSubjectGrouping(suppress: false)
        persistLibrary = persist
        libraryToken += 1
        collectionTag = nil
        collections = []
        tagFetchNote = nil
        commentFetchNote = nil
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
        lastScan = nil

        startAccess(url)
        if persist {
            saveBookmark(url)
        }
        let folder = URL(fileURLWithPath: LibraryPath.normalize(url.path), isDirectory: true)
        folderURL = folder
        prepareAppDataAccess()
        let expectedDatabase = appDataURL
            .appendingPathComponent(AppDataStore.librariesName, isDirectory: true)
            .appendingPathComponent(LibraryPath.databaseFileName(for: folder.path))
            .path
        startupDatabasePath = expectedDatabase
        let snapshot = StartupCache.load(databasePath: expectedDatabase)
        if let snapshot {
            applyStartupSnapshot(snapshot)
        }
        do {
            let database = try databasePath(for: folder)
            startupDatabasePath = database
            store = try LibraryStore(path: database)
            let playback = SMBMount.playbackUpdate(for: folder.path)
            if playback.update {
                try? AppDataStore.record(
                    archivePath: folder.path,
                    root: appDataURL,
                    createRoot: appDataIsDefault,
                    playbackURL: playback.url,
                    updatePlaybackURL: true
                )
            } else {
                try? AppDataStore.record(archivePath: folder.path, root: appDataURL, createRoot: appDataIsDefault)
            }
        } catch {
            if snapshot != nil, !StartupCache.directoryIsReachable(expectedDatabase) {
                statusBanner = "The shared index isn't available. Showing the library from the last time it opened. Changes from this session are not saved."
                return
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
            startTagFetch()
            startCommentFetch()
            startSubjectGrouping()
            refreshAvailabilityInBackground()
            return
        }
        await reloadAndWait()
        await refreshCollections()
        await captureStartupSnapshot()
        startTagFetch()
        startCommentFetch()
        startSubjectGrouping()
        refreshAvailabilityInBackground()
    }

    private func performScan(folder: URL, generation: Int, session: ScanSession, started: Date) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
                self.startTagFetch()
                self.startCommentFetch()
                self.startSubjectGrouping()
                Task { await self.reloadArchivedComments() }
            }
        }
        guard let store else { return }
        let includeSubfolders = UserDefaults.standard.object(forKey: "includeSubfolders") as? Bool ?? true
        do {
            let summary = try await LibraryScanner.scan(
                root: folder,
                includeSubfolders: includeSubfolders,
                store: store,
                session: session,
                progress: { progress in
                    Task { @MainActor in
                        LibraryModel.shared.consume(progress, generation: generation)
                    }
                }
            )
            guard scanGeneration == generation else { return }
            statusBanner = Self.banner(for: summary, started: started)
            await reloadAndWait()
            guard scanGeneration == generation else { return }
            await refreshCollections()
            await captureStartupSnapshot()
            if selection.count == 1, let id = selection.first {
                await loadDetail(id: id)
            }
        } catch {
            guard scanGeneration == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func refreshAvailabilityInBackground() {
        guard let path = folderURL?.path else {
            folderMissing = false
            return
        }
        Task {
            let readable = await Task.detached {
                FileManager.default.fileExists(atPath: path)
                    && FileManager.default.isReadableFile(atPath: path)
            }.value
            guard self.folderURL?.path == path else { return }
            self.folderMissing = !readable
            if readable, self.libraryCount == 0, !self.isScanning {
                self.rescan()
            }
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
            guard let path = loaded?.thumbnailPath else { return }
            let data = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: URL(fileURLWithPath: path))
            }.value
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
            applySort()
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

    private func startAccess(_ url: URL) {
        if let accessedURL, accessedURL != url {
            accessedURL.stopAccessingSecurityScopedResource()
        }
        _ = url.startAccessingSecurityScopedResource()
        accessedURL = url
    }

    private func saveBookmark(_ url: URL) {
        UserDefaults.standard.set(LibraryPath.normalize(url.path), forKey: "libraryPath")
        if let data = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: "libraryBookmark")
        }
    }

    private func switchAppData(to url: URL) async {
        if let folderURL {
            let archive = LibraryPath.normalize(folderURL.path)
            let chosen = LibraryPath.normalize(url.path)
            if chosen == archive || chosen.hasPrefix(archive + "/") {
                errorMessage = "Choose a folder that is not inside the video archive."
                return
            }
        }
        let destination = URL(fileURLWithPath: LibraryPath.normalize(url.path), isDirectory: true)
        if LibraryPath.normalize(destination.path) == LibraryPath.normalize(AppDataStore.defaultRoot().path) {
            await restoreDefaultAppData()
            return
        }
        if LibraryPath.normalize(appDataURL.path) == destination.path { return }
        let copy: AppDataCopy
        do {
            await flushPlayback()
            copy = try AppDataStore.copyMissingLibraries(from: appDataURL, to: destination)
        } catch {
            errorMessage = "Couldn't copy the index to that folder. \(error.localizedDescription)"
            if let folderURL {
                await openLibrary(folderURL, persist: persistLibrary)
            }
            return
        }
        AppDataPreference.save(destination)
        appDataURL = destination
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
        if let folderURL {
            await openLibrary(folderURL, persist: persistLibrary)
        }
        if store != nil {
            statusBanner = notice
        }
    }

    private func restoreDefaultAppData() async {
        await flushPlayback()
        AppDataPreference.reset()
        appDataURL = AppDataStore.defaultRoot()
        appDataIsDefault = true
        if let folderURL {
            await openLibrary(folderURL, persist: persistLibrary)
        }
        if store != nil {
            statusBanner = "Using the index stored on this Mac. Progress saved only in the other folder stays there."
        }
    }

    /// Write the current playhead, then close the index so a copy includes that write.
    private func flushPlayback() async {
        if let sample = viewer.currentSample() {
            _ = await notePlayback(path: sample.0, progress: sample.1)
        }
        playback?.stop()
        viewer.stop()
        await flushStartupSnapshot()
        if let store {
            await store.close()
            self.store = nil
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
        guard let store, let startupDatabasePath, let startupSnapshot else { return false }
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
            let size = StartupCache.byteSize(startupDatabasePath) ?? -1
            return startupSnapshot.matches(revision: revision, databaseSize: size)
        } catch {
            return false
        }
    }

    private func captureStartupSnapshot() async {
        guard let store, let startupDatabasePath else { return }
        do {
            let listed = try await store.list(matching: "", scope: .all)
            let revision = try await store.indexRevision()
            guard let size = StartupCache.byteSize(startupDatabasePath) else { return }
            let info = try await store.scanInfo()
            let snapshot = StartupSnapshot(
                revision: revision,
                databaseSize: size,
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

    private func patchStartupWatch(path: String, progress: WatchProgress) {
        guard var snapshot = startupSnapshot, let startupDatabasePath else { return }
        guard let index = snapshot.rows.firstIndex(where: { LibraryPath.normalize($0.path) == path }) else { return }
        snapshot.rows[index].watchStatus = progress.status
        snapshot.rows[index].watchPosition = progress.position
        if let updated = progress.updatedAt?.timeIntervalSince1970 {
            snapshot.revision.newestWatchUpdate = max(snapshot.revision.newestWatchUpdate, updated)
        }
        if let size = StartupCache.byteSize(startupDatabasePath) {
            snapshot.databaseSize = size
        }
        startupSnapshot = snapshot
        startupSaveTask?.cancel()
        startupSaveTask = Task {
            await StartupCache.save(snapshot, databasePath: startupDatabasePath)
        }
    }

    private func flushStartupSnapshot() async {
        startupSaveTask?.cancel()
        startupSaveTask = nil
        guard let startupSnapshot, let startupDatabasePath else { return }
        await StartupCache.save(startupSnapshot, databasePath: startupDatabasePath)
    }

    private func prepareAppDataAccess() {
        guard let saved = AppDataPreference.savedRoot() else {
            appDataAccess?.stopAccessingSecurityScopedResource()
            appDataAccess = nil
            return
        }
        if appDataAccess != saved {
            appDataAccess?.stopAccessingSecurityScopedResource()
            _ = saved.startAccessingSecurityScopedResource()
            appDataAccess = saved
        }
    }

    private func databasePath(for folder: URL) throws -> String {
        try AppDataStore.databasePath(
            archivePath: folder.path,
            root: appDataURL,
            createRoot: appDataIsDefault
        )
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
    static var grouping: URL { AppDataStore.defaultRoot().appendingPathComponent("grouping-retry.json") }
    static var comments: URL { AppDataStore.defaultRoot().appendingPathComponent("comment-retry.json") }
    /// Written after the empty fetches from the old comment limit are cleared once.
    static var commentRefetch: URL { AppDataStore.defaultRoot().appendingPathComponent("comment-refetch-empty") }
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
