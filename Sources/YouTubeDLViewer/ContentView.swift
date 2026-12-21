import AppKit
import SwiftUI
import YouTubeDLViewerCore

struct ContentView: View {
    @Bindable var model: LibraryModel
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
        .frame(minWidth: full ? 640 : 1240, minHeight: 640)
        .toolbarVisibility(model.videoFullScreen ? .hidden : .automatic, for: .windowToolbar)
        .background {
            if model.viewer.isActive {
                PlayerWindowHost(
                    viewer: model.viewer,
                    fullScreen: full,
                    windowFrame: playerWindowFrame,
                    onFullScreen: {
                        if model.videoFullScreen {
                            model.leaveVideoFullScreen()
                        } else {
                            model.enterVideoFullScreen()
                        }
                    }
                )
                .allowsHitTesting(false)
            }
        }
        .onChange(of: model.viewer.isActive) { _, active in
            if !active { model.leaveVideoFullScreen() }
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
            if model.folderMissing {
                unavailableBanner
            }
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

    private var unavailableBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive.badge.exclamationmark")
            Text("The archive folder isn't available. This list is the saved index.")
                .lineLimit(2)
            Spacer()
            Button("Choose Folder…") { model.chooseFolder() }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary)
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("Choose Your Archive", systemImage: "folder")
        } description: {
            Text("Pick the folder where youtube-dl or yt-dlp saved your videos. The index stays on this Mac, so the next launch opens straight away.")
        } actions: {
            Button("Choose Archive Folder…") { model.chooseFolder() }
                .buttonStyle(.borderedProminent)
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

    private var filteredEmpty: some View {
        if model.favoritesOnly, model.collectionTag == nil, model.watchFilter == .all,
           model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
                    model.favoritesOnly ? "Favorites" : model.watchFilter.label,
                    systemImage: model.favoritesOnly ? "heart" : "line.3.horizontal.decrease.circle"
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
            Button {
                model.chooseFolder()
            } label: {
                Label("Folder", systemImage: "folder")
            }
            .help("Choose archive folder")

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
        ToolbarItemGroup(placement: .automatic) {
            Button {
                if model.favoritesOnly {
                    model.favoritesOnly = false
                } else {
                    model.favoritesOnly = true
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

struct VideoTable: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Table(model.rows, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("Title", value: \.titleSort) { row in
                HStack(spacing: 6) {
                    if row.isFavorite {
                        Image(systemName: "heart.fill")
                            .foregroundStyle(.red)
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    Text(row.title)
                        .lineLimit(1)
                }
                .help(row.filename)
            }
            .width(min: 200, ideal: 360)

            TableColumn("Progress", value: \.progressSort) { row in
                progressCell(row)
            }
            .width(min: 72, ideal: 96, max: 120)

            TableColumn("Channel", value: \.channelSort) { row in
                Text(row.channel.isEmpty ? "—" : row.channel)
                    .lineLimit(1)
                    .foregroundStyle(row.channel.isEmpty ? .tertiary : .primary)
            }
            .width(min: 110, ideal: 160, max: 240)

            TableColumn("Date", value: \.dateSort) { row in
                Text(row.dateLabel)
                    .monospacedDigit()
                    .foregroundStyle(row.dateIsUploadDate ? .primary : .secondary)
                    .help(row.dateIsUploadDate ? "Upload date" : "File modification date")
            }
            .width(min: 96, ideal: 112, max: 130)

            TableColumn("Duration", value: \.durationSort) { row in
                Text(row.durationLabel)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 72, ideal: 84, max: 110)

            TableColumn("Size", value: \.sizeSort) { row in
                Text(row.sizeLabel)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 72, ideal: 88, max: 120)
        }
        .contextMenu(forSelectionType: Int64.self) { ids in
            tableMenu(ids)
        } primaryAction: { ids in
            model.playInline(ids: ids)
        }
    }

    @ViewBuilder
    private func tableMenu(_ ids: Set<Int64>) -> some View {
        if ids.isEmpty {
            Button("Choose Archive Folder…") { model.chooseFolder() }
            Button("Rescan Archive") { model.rescan() }
                .disabled(model.folderURL == nil || model.isScanning)
        } else {
            Button(playLabel(for: ids)) { model.playInline(ids: ids) }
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
            Button(allFavorited(ids) ? "Unfavorite" : "Favorite") {
                model.setFavorite(ids, isFavorite: !allFavorited(ids))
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

    @ViewBuilder
    private func progressCell(_ row: VideoListRow) -> some View {
        switch row.watchStatus {
        case .unwatched:
            Text("—")
                .foregroundStyle(.tertiary)
        case .inProgress:
            Text(row.progressLabel)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .help("Stopped at \(row.progressLabel)")
        case .watched:
            Image(systemName: "checkmark")
                .foregroundStyle(.secondary)
                .help("Watched")
        }
    }

    private func allFavorited(_ ids: Set<Int64>) -> Bool {
        let chosen = model.rows.filter { ids.contains($0.id) }
        return !chosen.isEmpty && chosen.allSatisfy(\.isFavorite)
    }

    private func playLabel(for ids: Set<Int64>) -> String {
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

    private let columns = [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(model.rows) { row in
                    VideoGridCard(row: row, selected: model.selection.contains(row.id))
                        .onTapGesture(count: 2) {
                            model.playInline(ids: [row.id])
                        }
                        .onTapGesture {
                            select(row.id)
                        }
                        .contextMenu {
                            gridMenu(row)
                        }
                }
            }
            .padding(16)
        }
    }

    private func allFavorited(_ ids: Set<Int64>) -> Bool {
        let chosen = model.rows.filter { ids.contains($0.id) }
        return !chosen.isEmpty && chosen.allSatisfy(\.isFavorite)
    }

    private func select(_ id: Int64) {
        if NSEvent.modifierFlags.contains(.command) {
            if model.selection.contains(id) {
                model.selection.remove(id)
            } else {
                model.selection.insert(id)
            }
        } else {
            model.selection = [id]
        }
    }

    @ViewBuilder
    private func gridMenu(_ row: VideoListRow) -> some View {
        let ids = model.selection.contains(row.id) && model.selection.count > 1 ? model.selection : [row.id]
        Button(row.resumePosition > 0 && ids.count == 1 ? "Resume" : "Play") {
            model.playInline(ids: ids)
        }
        if ids.count == 1, row.resumePosition > 0 {
            Button("Play from Start") {
                model.playInline(ids: ids, fromStart: true)
            }
        }
        Button("Open in External Player") { model.open(ids: ids, playerID: model.preferredPlayerID) }
        Divider()
        Button("Mark as Watched") { model.mark(ids, watched: true) }
        Button("Mark as Unwatched") { model.mark(ids, watched: false) }
        Button(allFavorited(ids) ? "Unfavorite" : "Favorite") {
            model.setFavorite(ids, isFavorite: !allFavorited(ids))
        }
        Divider()
        Button("Reveal in Finder") { model.reveal(ids: ids) }
        if let url = model.youtubeURL(for: ids) {
            Button("Open on YouTube") { model.openYouTube(url) }
        }
    }
}

private struct VideoGridCard: View {
    var row: VideoListRow
    var selected: Bool
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottom) {
                thumbnail
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16 / 9, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .background(Color(nsColor: .controlBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                if let fraction = row.progressFraction, row.watchStatus == .inProgress {
                    ProgressView(value: fraction)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
                if row.watchStatus == .watched {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                        .font(.title3)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .accessibilityHidden(true)
                }
                if row.isFavorite {
                    Image(systemName: "heart.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.red, .white)
                        .font(.title3)
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .accessibilityHidden(true)
                }
            }
            Text(row.title)
                .font(.callout.weight(.medium))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text(row.channel.isEmpty ? row.filename : row.channel)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(row.watchStatus == .unwatched ? row.durationLabel : row.progressLabel)
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .task(id: row.thumbnailPath) {
            image = await ThumbnailCache.shared.image(at: row.thumbnailPath)
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Image(systemName: "film")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct CollectionSidebar: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VStack(spacing: 0) {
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
            if showsFooter {
                footer
            }
        }
    }

    private var showsFooter: Bool {
        model.tagFetchRunning || model.tagFetchNote != nil
            || model.groupingRunning || model.groupingNote != nil
            || !model.apiKeyIsSet
    }

    private static let favoritesTag = "\u{1}favorites"

    private var selection: Binding<String> {
        Binding(
            get: { model.favoritesOnly ? Self.favoritesTag : (model.collectionTag ?? "") },
            set: { newValue in
                if newValue == Self.favoritesTag {
                    model.favoritesOnly = true
                    model.collectionTag = nil
                } else {
                    model.favoritesOnly = false
                    model.collectionTag = newValue.isEmpty ? nil : newValue
                }
            }
        )
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.tagFetchRunning {
                ProgressView(value: Double(model.tagFetchCompleted), total: Double(max(model.tagFetchTotal, 1)))
                Text("Fetching YouTube tags · \(model.tagFetchCompleted) of \(model.tagFetchTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Stop Fetch") { model.stopFetchingTags() }
                    .buttonStyle(.borderless)
            } else if let note = model.tagFetchNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Fetch YouTube Tags") { model.fetchTagsNow() }
                    .buttonStyle(.borderless)
                    .disabled(model.folderURL == nil || model.isScanning)
            }
            if model.groupingRunning {
                ProgressView(value: Double(model.groupingCompleted), total: Double(max(model.groupingTotal, 1)))
                Text("Grouping subjects · \(model.groupingCompleted) of \(model.groupingTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let detail = model.groupingDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Stop Grouping") { model.stopGroupingSubjects() }
                    .buttonStyle(.borderless)
            } else if let note = model.groupingNote {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.apiKeyIsSet {
                    Button("Group Subjects") { model.groupSubjectsNow() }
                        .buttonStyle(.borderless)
                        .disabled(model.folderURL == nil || model.isScanning)
                }
            } else if !model.apiKeyIsSet {
                Text("Add an xAI API key in Settings to group videos by subject.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
    }
}

@MainActor
private final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()

    init() {
        cache.countLimit = 300
    }

    func image(at path: String?) async -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        let key = path as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let data = await Task.detached(priority: .utility) {
            try? Data(contentsOf: URL(fileURLWithPath: path))
        }.value
        guard let data, let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

