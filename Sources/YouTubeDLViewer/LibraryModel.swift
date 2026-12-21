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
    var sortOrder: [KeyPathComparator<VideoListRow>] = [
        KeyPathComparator(\.dateSort, order: .reverse)
    ]
    var folderURL: URL?
    var folderMissing = false
    var isScanning = false
    var scanProgress: ScanProgress?
    var libraryCount = 0
    var lastScan: Date?
    var statusBanner: String?
    var errorMessage: String?

    private var store: LibraryStore?
    private var didStart = false
    private var scanGeneration = 0
    private var scanSession: ScanSession?
    private var libraryToken = 0
    private var detailGeneration = 0
    private var reloadWanted = false
    private var reloadTask: Task<Void, Never>?
    private var accessedURL: URL?

    private init() {
        UserDefaults.standard.register(defaults: ["includeSubfolders": true])
        let raw = UserDefaults.standard.string(forKey: "searchScope") ?? SearchScope.all.rawValue
        searchScope = SearchScope(rawValue: raw) ?? .all
    }

    var folderTitle: String {
        guard let name = folderURL?.lastPathComponent, !name.isEmpty else { return "YouTube DL Viewer" }
        return name
    }

    var subtitle: String {
        if isScanning { return "Scanning…" }
        if folderURL == nil { return "No archive chosen" }
        if libraryCount == 0 { return "Empty index" }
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
        if !trimmed.isEmpty {
            let matches = Format.decimal(Int64(rows.count))
            let total = Format.decimal(Int64(libraryCount))
            let noun = searchScope == .all ? "matches" : "\(searchScope.label.lowercased()) matches"
            return "\(matches) \(noun) · \(total) in the library"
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
        if !rows.isEmpty { return .table }
        if isScanning { return .scanning }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noMatches }
        return .noVideos
    }

    func startup() async {
        guard !didStart else { return }
        didStart = true
        Players.ensureDefaultPreference()
        NSApplication.shared.activate()
        Self.bringMainWindowOnScreen()
        if let override = Self.libraryOverride() {
            await openLibrary(override, persist: false)
            return
        }
        if let saved = Self.savedLibraryURL() {
            await openLibrary(saved, persist: false)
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

    func rescan() {
        guard let folderURL, !isScanning else { return }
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

    func searchChanged() {
        UserDefaults.standard.set(searchScope.rawValue, forKey: "searchScope")
        scheduleReload()
    }

    func applySort() {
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
        }
    }

    func playSelected() {
        open(ids: selection, playerID: preferredPlayerID)
    }

    func open(ids: Set<Int64>, playerID: String) {
        let urls = fileURLs(for: ids)
        if playerID == "system" {
            openWithDefaultApp(urls)
            return
        }
        guard let appURL = Players.applicationURL(for: playerID) else {
            errorMessage = "That player isn't available. Opening with the default app."
            openWithDefaultApp(urls)
            return
        }
        open(urls: urls, appURL: appURL)
    }

    func chooseAppAndOpen(ids: Set<Int64>) {
        guard let appURL = pickApplication() else { return }
        open(urls: fileURLs(for: ids), appURL: appURL)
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

    private func openLibrary(_ url: URL, persist: Bool) async {
        libraryToken += 1
        scanGeneration += 1
        scanSession?.cancel()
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
        do {
            store = try LibraryStore(path: try databasePath(for: folder))
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        await reloadAndWait()
        refreshAvailabilityInBackground()
    }

    private func performScan(folder: URL, generation: Int, session: ScanSession, started: Date) async {
        defer {
            if self.scanGeneration == generation {
                self.isScanning = false
                self.scanProgress = nil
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
        guard let store else {
            rows = []
            libraryCount = 0
            lastScan = nil
            return
        }
        do {
            let listed = try await store.list(matching: query, scope: scope)
            let count = try await store.count()
            let info = try await store.scanInfo()
            guard token == libraryToken else { return }
            guard query == searchText, scope == searchScope else {
                reloadWanted = true
                return
            }
            rows = listed
            applySort()
            libraryCount = count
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

    private func openWithDefaultApp(_ urls: [URL]) {
        let present = available(urls)
        guard !present.isEmpty else { return }
        let failed = present.contains { !NSWorkspace.shared.open($0) }
        if failed {
            errorMessage = "The system couldn't open the selection."
        }
    }

    private func open(urls: [URL], appURL: URL) {
        let present = available(urls)
        guard !present.isEmpty else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(present, withApplicationAt: appURL, configuration: configuration) { _, error in
            guard let message = error?.localizedDescription else { return }
            Task { @MainActor in
                self.errorMessage = message
            }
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

    private func databasePath(for folder: URL) throws -> String {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = support.appendingPathComponent("YouTubeDLViewer/libraries", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(LibraryPath.databaseFileName(for: folder.path)).path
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

enum ListPresentation {
    case welcome
    case scanning
    case noVideos
    case noMatches
    case table
}
