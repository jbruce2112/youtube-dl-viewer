import AppKit
import SwiftUI
import YouTubeDLViewerCore

struct ContentView: View {
    @Bindable var model: LibraryModel
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var columnsBeforeFullScreen: NavigationSplitViewVisibility?
    @State private var playerWindowFrame = CGRect.zero

    var body: some View {
        let full = model.videoFullScreen
        NavigationSplitView(columnVisibility: $columnVisibility) {
            CollectionSidebar(model: model)
                .navigationSplitViewColumnWidth(
                    min: full ? 0 : 180,
                    ideal: full ? 0 : 220,
                    max: full ? 0 : 280
                )
        } content: {
            listColumn
                .navigationSplitViewColumnWidth(
                    min: full ? 0 : 520,
                    ideal: full ? 0 : 680,
                    max: full ? 0 : nil
                )
        } detail: {
            DetailView(model: model) { frame in
                if !Self.framesMatch(playerWindowFrame, frame) {
                    playerWindowFrame = frame
                }
            }
            .navigationSplitViewColumnWidth(min: 420, ideal: 640)
        }
        .navigationTitle(model.folderTitle)
        .navigationSubtitle(model.subtitle)
        .toolbar { toolbar }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search videos")
        .searchScopes($model.searchScope) {
            Text("All").tag(SearchScope.all)
            Text("Filename").tag(SearchScope.filename)
            Text("Metadata").tag(SearchScope.metadata)
        }
        .onChange(of: model.searchText) { _, _ in
            model.searchChanged()
        }
        .onChange(of: model.searchScope) { _, _ in
            model.searchChanged()
        }
        .onChange(of: model.watchFilter) { _, _ in
            model.watchFilterChanged()
        }
        .onChange(of: model.favoritesOnly) { _, _ in
            model.favoritesChanged()
        }
        .onChange(of: model.recentOnly) { _, _ in
            model.recentChanged()
        }
        .onChange(of: model.collectionTag) { _, _ in
            model.collectionChanged()
        }
        .onChange(of: model.layout) { _, _ in
            model.layoutChanged()
        }
        .onChange(of: model.selection) { _, newValue in
            Task { await model.selectionChanged(newValue) }
        }
        .onChange(of: model.sortOrder) { _, _ in
            model.applySort()
        }
        .task {
            await model.startup()
        }
        .alert(
            "Couldn't Complete That",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert(
            "\(Format.decimal(Int64(model.missingVideos ?? 0))) Videos Are Missing",
            isPresented: Binding(
                get: { model.missingVideos != nil },
                set: { if !$0 { model.missingVideos = nil } }
            ),
            presenting: model.missingVideos
        ) { count in
            Button("Keep Them", role: .cancel) {}
            Button("Remove from Library", role: .destructive) { model.rescan(confirmedRemovals: count) }
        } message: { _ in
            Text(
                "Their files are not in the archive folder, so the library kept them. If a drive isn't mounted on the "
                    + "server, keep them, mount it, and rescan. Removing them also removes their watch progress and favorites."
            )
        }
        .frame(minWidth: full ? 640 : 1240, minHeight: 640)
        .toolbarVisibility(model.videoFullScreen ? .hidden : .automatic, for: .windowToolbar)
        .background {
            PlaybackSpaceMonitor(model: model)
        }
        .background {
            if model.viewer.isActive {
                PlayerWindowHost(
                    viewer: model.viewer,
                    fullScreen: full,
                    pictureInPicture: model.pictureInPicture,
                    windowFrame: playerWindowFrame,
                    onFullScreen: {
                        if model.videoFullScreen {
                            model.leaveVideoFullScreen()
                        } else {
                            model.enterVideoFullScreen()
                        }
                    },
                    onPictureInPicture: {
                        if model.pictureInPicture {
                            model.leavePictureInPicture()
                        } else {
                            model.enterPictureInPicture()
                        }
                    }
                )
                .allowsHitTesting(false)
            }
        }
        .onChange(of: model.viewer.isActive) { _, active in
            if !active {
                model.leaveVideoFullScreen()
                model.leavePictureInPicture()
            }
        }
        .onChange(of: model.videoFullScreen) { _, fullScreen in
            if fullScreen {
                columnsBeforeFullScreen = columnVisibility
                columnVisibility = .detailOnly
            } else if let previous = columnsBeforeFullScreen {
                columnVisibility = previous
                columnsBeforeFullScreen = nil
            }
        }
    }

    private static func framesMatch(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.5
            && abs(lhs.minY - rhs.minY) < 0.5
            && abs(lhs.width - rhs.width) < 0.5
            && abs(lhs.height - rhs.height) < 0.5
    }

    private var listColumn: some View {
        VStack(spacing: 0) {
            Group {
                switch model.listPresentation {
                case .videos:
                    if model.layout == .grid {
                        VideoGrid(model: model)
                    } else {
                        VideoTable(model: model)
                    }
                case .welcome:
                    welcome
                case .scanning:
                    scanning
                case .noMatches:
                    ContentUnavailableView.search(text: model.searchText)
                case .filteredEmpty:
                    filteredEmpty
                case .noVideos:
                    noVideos
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            statusBar
        }
    }

    @ViewBuilder
    private var welcome: some View {
        if model.serverLibraries.count > 1 {
            ContentUnavailableView {
                Label("Choose a Library", systemImage: "folder")
            } description: {
                Text("This server has more than one archive.")
            } actions: {
                VStack {
                    ForEach(model.serverLibraries) { library in
                        Button(library.title) { model.openLibrary(library.database) }
                    }
                }
            }
        } else {
            ContentUnavailableView {
                Label("Index Server", systemImage: "externaldrive")
            } description: {
                Text("Set the index server in Settings. The archive folder is configured on that server.")
            }
        }
    }

    private var scanning: some View {
        ContentUnavailableView {
            Label("Scanning Archive", systemImage: "film")
        } description: {
            Text(model.statusLine)
        } actions: {
            ProgressView()
            Button("Stop") { model.stopScan() }
        }
    }

    private var noVideos: some View {
        ContentUnavailableView {
            Label("No Videos Found", systemImage: "film")
        } description: {
            Text("This folder doesn't have any video files yet.")
        } actions: {
            Button("Rescan") { model.rescan() }
        }
    }

    @ViewBuilder
    private var filteredEmpty: some View {
        let searchIsEmpty = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if model.recentOnly, model.collectionTag == nil, model.watchFilter == .all, searchIsEmpty {
            ContentUnavailableView {
                Label("No Recent Videos", systemImage: "clock")
            } description: {
                Text("Play a video and it shows up here. \(Format.decimal(Int64(model.libraryCount))) videos are indexed.")
            } actions: {
                Button("Show All Videos") { model.showEntireLibrary() }
            }
        } else if model.favoritesOnly, model.collectionTag == nil, model.watchFilter == .all, searchIsEmpty {
            ContentUnavailableView {
                Label("No Favorites", systemImage: "heart")
            } description: {
                Text("Favorite a video and it shows up here. \(Format.decimal(Int64(model.libraryCount))) videos are indexed.")
            } actions: {
                Button("Show All Videos") { model.showEntireLibrary() }
            }
        } else if let name = model.collectionName {
            ContentUnavailableView {
                Label(name, systemImage: "rectangle.stack")
            } description: {
                Text("Nothing in this collection matches the current search and watch filter. \(Format.decimal(Int64(model.libraryCount))) videos are indexed.")
            } actions: {
                Button("Show All Videos") { model.showEntireLibrary() }
            }
        } else {
            ContentUnavailableView {
                Label(
                    model.recentOnly ? "Recent" : (model.favoritesOnly ? "Favorites" : model.watchFilter.label),
                    systemImage: model.recentOnly ? "clock" : (model.favoritesOnly ? "heart" : "line.3.horizontal.decrease.circle")
                )
            } description: {
                Text("Nothing in the library matches this filter. \(Format.decimal(Int64(model.libraryCount))) videos are indexed.")
            } actions: {
                Button("Show All") { model.showEntireLibrary() }
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if model.isScanning {
                ProgressView()
                    .controlSize(.small)
            }
            Text(model.statusLine)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let path = model.folderURL?.path {
                Text(path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// Wide enough for the longest watch-filter name, so shorter names sit in the middle.
    private static let watchFilterTitleWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let widest = WatchFilter.allCases.map {
            ($0.label as NSString).size(withAttributes: [.font: font]).width
        }.max() ?? 0
        return ceil(widest)
    }()

    private var watchFilterPicker: some View {
        Menu {
            Picker("Show", selection: $model.watchFilter) {
                ForEach(WatchFilter.allCases, id: \.self) { filter in
                    Text(filter.label).tag(filter)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Text(model.watchFilter.label)
                .frame(width: Self.watchFilterTitleWidth, alignment: .center)
        }
        .menuIndicator(.visible)
        .fixedSize()
        .help("Filter by watch state")
        .disabled(model.folderURL == nil)
        .accessibilityLabel("Show")
        .accessibilityValue(model.watchFilter.label)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if model.isScanning {
                Button {
                    model.stopScan()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .help("Stop scanning")
            } else {
                Button {
                    model.rescan()
                } label: {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
                .help("Rescan the archive folder")
                .disabled(model.folderURL == nil)
            }
        }
        // The toolbar joins neighboring buttons into one control. The library menu, or this
        // empty item when there is nothing to choose, keeps Rescan and Library Status separate.
        // A ToolbarSpacer does not: it lands beside the sidebar button instead.
        if model.serverLibraries.count > 1 {
            ToolbarItem(placement: .navigation) {
                Menu {
                    ForEach(model.serverLibraries) { library in
                        Button(library.title) { model.openLibrary(library.database) }
                    }
                } label: {
                    Label("Library", systemImage: "folder")
                }
                .help("Choose a library")
            }
        } else {
            ToolbarItem(placement: .navigation) {
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItem(placement: .navigation) {
            Button {
                openWindow(id: LibraryStatusView.windowID)
            } label: {
                Label("Library Status", systemImage: "chart.bar")
            }
            .help("Size, formats, and what the library is missing")
            .disabled(model.folderURL == nil)
        }
        ToolbarItemGroup(placement: .automatic) {
            Button {
                if model.favoritesOnly {
                    model.favoritesOnly = false
                } else {
                    model.favoritesOnly = true
                    model.recentOnly = false
                    model.collectionTag = nil
                }
            } label: {
                Label(
                    model.favoritesOnly ? "Showing Favorites" : "Show Favorites",
                    systemImage: model.favoritesOnly ? "heart.fill" : "heart"
                )
            }
            .foregroundStyle(model.favoritesOnly ? Color.red : Color.primary)
            .help(model.favoritesOnly ? "Showing favorites" : "Show favorites")
            .disabled(model.folderURL == nil)

            watchFilterPicker

            Picker("Layout", selection: $model.layout) {
                Label("List", systemImage: "list.bullet").tag(LibraryLayout.list)
                Label("Grid", systemImage: "square.grid.2x2").tag(LibraryLayout.grid)
            }
            .pickerStyle(.segmented)
            .help("List or thumbnail grid")
            .disabled(model.folderURL == nil)
        }
    }
}

/// The grid uses this menu. The list builds the same actions on its AppKit table.
private struct LibrarySelectionMenu: View {
    var model: LibraryModel
    var ids: Set<Int64>

    var body: some View {
        if ids.isEmpty {
            if model.serverLibraries.count > 1 {
                Menu("Library") {
                    ForEach(model.serverLibraries) { library in
                        Button(library.title) { model.openLibrary(library.database) }
                    }
                }
            }
            Button("Rescan Archive") { model.rescan() }
                .disabled(model.folderURL == nil || model.isScanning)
        } else {
            Button(playLabel) { model.playInline(ids: ids) }
            if ids.count == 1, model.rows.first(where: { $0.id == ids.first })?.resumePosition ?? 0 > 0 {
                Button("Play from Start") { model.playInline(ids: ids, fromStart: true) }
            }
            Button("Open in External Player") { model.open(ids: ids, playerID: model.preferredPlayerID) }
            Button("Open with Default App") { model.open(ids: ids, playerID: "system") }
            Menu("Open With") {
                ForEach(Players.options().filter { $0.id != "system" }) { player in
                    Button(player.title) { model.open(ids: ids, playerID: player.id) }
                }
                Divider()
                Button("Choose App…") { model.chooseAppAndOpen(ids: ids) }
            }
            Divider()
            Button("Mark as Watched") { model.mark(ids, watched: true) }
            Button("Mark as Unwatched") { model.mark(ids, watched: false) }
            Button(allFavorited ? "Unfavorite" : "Favorite") {
                model.setFavorite(ids, isFavorite: !allFavorited)
            }
            Divider()
            Button("Reveal in Finder") { model.reveal(ids: ids) }
            if let url = model.youtubeURL(for: ids) {
                Button(sourceMenuTitle(url)) { model.openYouTube(url) }
                Button("Copy Link") { model.copy(url.absoluteString) }
            }
            Button("Copy File Path") { model.copyPaths(ids: ids) }
        }
    }

    private var allFavorited: Bool {
        let chosen = model.rows.filter { ids.contains($0.id) }
        return !chosen.isEmpty && chosen.allSatisfy(\.isFavorite)
    }

    private var playLabel: String {
        guard ids.count == 1,
              let id = ids.first,
              let row = model.rows.first(where: { $0.id == id }),
              row.resumePosition > 0
        else { return "Play" }
        return "Resume"
    }

    private func sourceMenuTitle(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtube") || host.contains("youtu.be") {
            return "Open on YouTube"
        }
        return "Open Source Video"
    }
}

struct VideoGrid: View {
    @Bindable var model: LibraryModel
    @State private var selectionAnchor: Int64?

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: ThumbnailCache.cardWidth), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(model.rows) { row in
                    VideoGridCard(model: model, row: row, selected: model.selection.contains(row.id))
                        .onTapGesture(count: 2) {
                            model.selection = [row.id]
                            selectionAnchor = row.id
                            model.playInline(ids: [row.id])
                        }
                        .onTapGesture {
                            select(row.id)
                        }
                        .contextMenu {
                            LibrarySelectionMenu(model: model, ids: menuIDs(for: row.id))
                        }
                }
            }
            .padding(16)
        }
    }

    /// Right-click keeps a multi-selection when the card is already in it.
    /// Otherwise the menu is for that card alone, matching the list.
    private func menuIDs(for id: Int64) -> Set<Int64> {
        if model.selection.contains(id) {
            return model.selection
        }
        return [id]
    }

    private func select(_ id: Int64) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift),
           let anchor = selectionAnchor,
           let start = model.rows.firstIndex(where: { $0.id == anchor }),
           let end = model.rows.firstIndex(where: { $0.id == id }) {
            let range = model.rows[min(start, end)...max(start, end)].map(\.id)
            if flags.contains(.command) {
                for rowID in range { model.selection.insert(rowID) }
            } else {
                model.selection = Set(range)
            }
        } else if flags.contains(.command) {
            if model.selection.contains(id) {
                model.selection.remove(id)
            } else {
                model.selection.insert(id)
            }
            selectionAnchor = id
        } else {
            model.selection = [id]
            selectionAnchor = id
        }
    }
}

private struct VideoGridCard: View {
    var model: LibraryModel
    var row: VideoListRow
    var selected: Bool
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The 16:9 color is the layout size. The photo is an overlay, so a
            // tall image cannot grow the cell and cover the cards around it.
            Color(nsColor: .controlBackgroundColor)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { thumbnail }
                .overlay(alignment: .bottom) { thumbnailFacts }
                .overlay(alignment: .topTrailing) {
                    if row.watchStatus == .watched {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.55))
                            .font(.title3)
                            .padding(8)
                            .accessibilityLabel("Watched")
                    }
                }
                .overlay(alignment: .topLeading) {
                    if row.isFavorite {
                        Image(systemName: "heart.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.red, .white)
                            .font(.title3)
                            .padding(8)
                            .accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(row.title)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.channel.isEmpty ? row.filename : row.channel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .task(id: thumbnailKey) {
            guard let key = thumbnailKey else {
                image = nil
                return
            }
            let loaded = await ThumbnailCache.shared.image(key) {
                await model.thumbnailData(videoID: row.id)
            }
            guard !Task.isCancelled else { return }
            image = loaded
        }
        // The grid keeps the state of cards that scrolled away. The cache decides which pictures stay in memory.
        .onDisappear { image = nil }
    }

    private var thumbnailKey: ThumbnailKey? {
        guard let path = row.thumbnailPath, !path.isEmpty else { return nil }
        return ThumbnailKey(videoID: row.id, path: path, epoch: model.thumbnailEpoch, scale: displayScale)
    }

    /// Duration stays on the picture. Watch progress sits beside it, with a bar while a video is in progress.
    private var thumbnailFacts: some View {
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 6) {
                if row.watchStatus == .inProgress {
                    thumbnailBadge(row.progressLabel)
                        .help("Stopped at \(row.progressLabel)")
                }
                Spacer(minLength: 0)
                if row.durationLabel != "—" {
                    thumbnailBadge(row.durationLabel)
                        .help("Duration \(row.durationLabel)")
                }
            }
            if let fraction = row.progressFraction, row.watchStatus == .inProgress {
                ProgressView(value: fraction)
                    .tint(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .padding(6)
    }

    private func thumbnailBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let shown = image ?? thumbnailKey.flatMap(ThumbnailCache.shared.cached) {
            Image(decorative: shown, scale: displayScale)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: model.soundOnlyVideos.contains(row.id) ? "music.note" : "film")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
        }
    }
}

struct CollectionSidebar: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VStack(spacing: 0) {
            SidebarCollectionList(model: model)
            SidebarFetchFooter(model: model)
        }
    }
}

/// Library, saved comments, and collections. Fetch progress lives in the footer
/// view, so a tag or comment tick does not diff this outline.
private struct SidebarCollectionList: View {
    @Bindable var model: LibraryModel

    var body: some View {
        List(selection: selection) {
                Section("Library") {
                    Label("All Videos", systemImage: "film")
                        .tag("")
                    HStack {
                        Label("Favorites", systemImage: model.favoritesOnly ? "heart.fill" : "heart")
                        Spacer(minLength: 8)
                        Text(Format.decimal(Int64(model.favoriteCount)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .tag(Self.favoritesTag)
                    HStack {
                        Label("Recent", systemImage: model.recentOnly ? "clock.fill" : "clock")
                        Spacer(minLength: 8)
                        Text(Format.decimal(Int64(model.recentCount)))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .tag(Self.recentTag)
                }
                if !model.archivedComments.isEmpty {
                    Section("Saved comments") {
                        ForEach(model.archivedComments) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .lineLimit(1)
                                if !entry.channel.isEmpty {
                                    Text(entry.channel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .tag(Self.commentPrefix + entry.id)
                        }
                    }
                }
                Section("Collections") {
                    if model.collections.isEmpty {
                        Text("Subjects shared by at least three videos show up here.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.collections) { collection in
                            HStack {
                                Text(collection.name)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(Format.decimal(Int64(collection.count)))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            .tag(collection.tag)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
    }

    private static let favoritesTag = "\u{1}favorites"
    private static let recentTag = "\u{1}recent"
    private static let commentPrefix = "\u{1}comments:"

    private var selection: Binding<String> {
        Binding(
            get: {
                if let id = model.archivedCommentID { return Self.commentPrefix + id }
                if model.recentOnly { return Self.recentTag }
                if model.favoritesOnly { return Self.favoritesTag }
                return model.collectionTag ?? ""
            },
            set: { newValue in
                if newValue.hasPrefix(Self.commentPrefix) {
                    model.showArchivedComments(String(newValue.dropFirst(Self.commentPrefix.count)))
                    return
                }
                model.dismissArchivedComments()
                if newValue == Self.recentTag {
                    model.recentOnly = true
                    model.favoritesOnly = false
                    model.collectionTag = nil
                } else if newValue == Self.favoritesTag {
                    model.favoritesOnly = true
                    model.recentOnly = false
                    model.collectionTag = nil
                } else {
                    model.favoritesOnly = false
                    model.recentOnly = false
                    model.collectionTag = newValue.isEmpty ? nil : newValue
                }
            }
        )
    }
}

/// A job that is running, or that ended with something to report, gets its own row.
/// Finished jobs share one line, which opens to show their notes and buttons.
struct SidebarFetchFooter: View {
    var model: LibraryModel
    @State private var showsFinished = false

    var body: some View {
        let jobs = self.jobs
        let open = jobs.filter { !$0.isFinished }
        let finished = jobs.filter(\.isFinished)
        if !jobs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(open) { SidebarJobRow(job: $0) }
                if !finished.isEmpty {
                    finishedLine(isEverything: open.isEmpty)
                    if showsFinished {
                        ForEach(finished) { SidebarJobRow(job: $0) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
    }

    private func finishedLine(isEverything: Bool) -> some View {
        Button {
            showsFinished.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle")
                Text(isEverything ? "Everything is up to date" : "The rest is up to date")
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .rotationEffect(.degrees(showsFinished ? 90 : 0))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Tags, comments, thumbnails, and subjects")
        .accessibilityValue(showsFinished ? "Expanded" : "Collapsed")
    }

    /// Jobs with nothing to say are left out.
    private var jobs: [SidebarJob] {
        let canStart = model.folderURL != nil && !model.isScanning
        var jobs = [
            SidebarJob(
                id: "tags",
                progress: model.tagFetchRunning
                    ? .init(label: "Fetching YouTube tags", completed: model.tagFetchCompleted, total: model.tagFetchTotal) : nil,
                note: model.tagFetchNote,
                stop: .init(title: "Stop Fetch") { model.stopFetchingTags() },
                start: .init(title: "Fetch YouTube Tags", isEnabled: canStart) { model.fetchTagsNow() }
            ),
            SidebarJob(
                id: "comments",
                progress: model.commentFetchRunning
                    ? .init(label: "Fetching comments", completed: model.commentFetchCompleted, total: model.commentFetchTotal) : nil,
                note: model.commentFetchNote,
                stop: .init(title: "Stop Fetch") { model.stopFetchingComments() },
                start: .init(title: "Fetch Comments", isEnabled: canStart) { model.fetchCommentsNow() }
            ),
            SidebarJob(
                id: "thumbnails",
                progress: model.thumbnailFetchRunning
                    ? .init(label: "Fetching thumbnails", completed: model.thumbnailFetchCompleted, total: model.thumbnailFetchTotal) : nil,
                note: model.thumbnailFetchNote,
                stop: .init(title: "Stop Fetch") { model.stopFetchingThumbnails() },
                start: .init(title: "Fetch Thumbnails", isEnabled: canStart) { model.fetchThumbnailsNow() }
            ),
            SidebarJob(
                id: "frames",
                progress: model.frameRunning
                    ? .init(label: "Server making thumbnails", completed: model.frameCompleted, total: model.frameTotal) : nil,
                note: model.frameNote
            ),
        ]
        var grouping = SidebarJob(
            id: "grouping",
            progress: model.groupingRunning
                ? .init(label: "Grouping subjects", completed: model.groupingCompleted, total: model.groupingTotal) : nil,
            detail: model.groupingDetail,
            note: model.groupingNote,
            stop: .init(title: "Stop Grouping") { model.stopGroupingSubjects() }
        )
        if model.serverKeyConfigured {
            grouping.start = .init(title: "Group Subjects", isEnabled: canStart) { model.groupSubjectsNow() }
        } else if grouping.note == nil, model.folderURL != nil {
            grouping.note = .attention("Add an xAI API key on the index server to group videos by subject.")
        }
        jobs.append(grouping)
        return jobs.filter { $0.progress != nil || $0.note != nil }
    }
}

private struct SidebarJob: Identifiable {
    struct Progress {
        var label: String
        var completed: Int
        var total: Int
    }

    struct Action {
        var title: String
        var isEnabled = true
        var run: () -> Void
    }

    var id: String
    /// Nil when the job is not running.
    var progress: Progress?
    /// Shown under the progress while the job runs.
    var detail: String?
    var note: JobNote?
    var stop: Action?
    var start: Action?

    var isFinished: Bool { progress == nil && note?.needsAttention == false }
}

private struct SidebarJobRow: View {
    var job: SidebarJob

    var body: some View {
        if let progress = job.progress {
            ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
            caption("\(progress.label) · \(progress.completed) of \(progress.total)")
            if let detail = job.detail { caption(detail) }
            if let stop = job.stop { button(stop) }
        } else if let note = job.note {
            caption(note.text)
            if let start = job.start { button(start) }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func button(_ action: SidebarJob.Action) -> some View {
        Button(action.title, action: action.run)
            .buttonStyle(.borderless)
            .disabled(!action.isEnabled)
    }
}
