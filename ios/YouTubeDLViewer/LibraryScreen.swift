import SwiftUI
import YouTubeDLViewerCore

struct LibraryScreen: View {
    @Bindable var model: LibraryModel
    var showsCollectionsButton: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            switch model.presentation {
            case .videos:
                videos
            case .scanning:
                ContentUnavailableView(
                    "Scanning Archive",
                    systemImage: "timer",
                    description: Text(model.statusLine)
                )
            case .noMatches:
                ContentUnavailableView(
                    "No Matches",
                    systemImage: "magnifyingglass",
                    description: Text(model.isOffline
                        ? "The index server isn't answering, so this only looked at the titles, channels, and filenames saved on this device."
                        : "Try a title, channel, filename, or video id.")
                )
            case .serverAway:
                ContentUnavailableView {
                    Label("Server Is Away", systemImage: "wifi.slash")
                } description: {
                    Text("The index server isn't answering, and collections need it.")
                } actions: {
                    Button("Show All") { model.clearFilters() }
                }
            case .filteredEmpty:
                ContentUnavailableView {
                    Label(filteredEmptyTitle, systemImage: filteredEmptySymbol)
                } description: {
                    Text(filteredEmptyDetail)
                } actions: {
                    Button("Show All") { model.clearFilters() }
                }
            case .noVideos:
                ContentUnavailableView {
                    Label("No Videos Yet", systemImage: "film")
                } description: {
                    Text("Rescan asks the index server to read the archive again.")
                } actions: {
                    Button("Rescan") { model.rescan() }
                        .disabled(model.isScanning || !model.indexConnected)
                }
            }
        }
        .navigationTitle(title)
        .navigationSubtitle(model.statusLine)
        .searchable(
            text: $model.searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Titles, channels, or filenames"
        )
        .searchScopes($model.searchScope) {
            ForEach(SearchScope.allCases, id: \.self) { scope in
                Text(scope.label).tag(scope)
            }
        }
        .onChange(of: model.searchText) { _, _ in model.searchChanged() }
        .onChange(of: model.searchScope) { _, _ in model.searchChanged() }
        .onChange(of: model.watchFilter) { _, _ in model.watchFilterChanged() }
        .onChange(of: model.favoritesOnly) { _, _ in model.favoritesChanged() }
        .onChange(of: model.recentOnly) { _, _ in model.recentChanged() }
        .toolbar {
            if model.isChoosing {
                choosingToolbar
            } else {
                toolbar
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.isChoosing {
                ChoosingBar(model: model)
            }
        }
        .sheet(isPresented: $model.showLibraryStatus) {
            LibraryStatusScreen(model: model)
        }
    }

    private var title: String {
        guard model.isChoosing else { return model.folderTitle }
        let count = model.chosenRows.count
        return count == 0 ? "Select Videos" : "\(Format.decimal(Int64(count))) Selected"
    }

    private var recentEmpty: Bool {
        model.recentOnly && model.watchFilter == .all && model.collectionTag == nil
    }

    private var favoritesEmpty: Bool {
        model.favoritesOnly && model.watchFilter == .all && model.collectionTag == nil
    }

    private var filteredEmptyTitle: String {
        if recentEmpty { return "No Recent Videos" }
        if favoritesEmpty { return "No Favorites" }
        return "Nothing in This Filter"
    }

    private var filteredEmptySymbol: String {
        if model.recentOnly { return "clock" }
        if model.favoritesOnly { return "heart" }
        return "line.3.horizontal.decrease.circle"
    }

    private var filteredEmptyDetail: String {
        if recentEmpty { return "Play a video and it shows up here." }
        if favoritesEmpty { return "Favorite a video and it shows up here." }
        return "No videos match the current collection, favorites, recent views, or watch filter."
    }

    @ViewBuilder
    private var videos: some View {
        if model.layout == .grid {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(model.rows) { row in
                        VideoCard(model: model, row: row)
                    }
                }
                .padding(16)
            }
        } else {
            List(model.rows) { row in
                VideoRow(model: model, row: row)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            .listStyle(.plain)
        }
    }

    private var columns: [GridItem] {
        let minimum: CGFloat = sizeClass == .regular ? 210 : 156
        return [GridItem(.adaptive(minimum: minimum), spacing: 14, alignment: .top)]
    }

    @ToolbarContentBuilder
    private var choosingToolbar: some ToolbarContent {
        let allChosen = !model.rows.isEmpty && model.chosenRows.count == model.rows.count
        ToolbarItem(placement: .topBarLeading) {
            Button(allChosen ? "Deselect All" : "Select All") {
                if allChosen { model.chooseNone() } else { model.chooseAll() }
            }
            .disabled(model.rows.isEmpty)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") { model.stopChoosing() }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if showsCollectionsButton {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    model.showCollections = true
                } label: {
                    Image(systemName: "rectangle.stack")
                }
                .accessibilityLabel("Collections")
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                model.toggleFavorites()
            } label: {
                Image(systemName: model.favoritesOnly ? "heart.fill" : "heart")
            }
            .foregroundStyle(model.favoritesOnly ? Color.red : Color.primary)
            .accessibilityIdentifier("favorites-filter")
            .accessibilityLabel(model.favoritesOnly ? "Showing Favorites" : "Show Favorites")

            Button {
                model.layout = model.layout == .grid ? .list : .grid
                model.layoutChanged()
            } label: {
                Image(systemName: model.layout == .grid ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel(model.layout == .grid ? "Show List" : "Show Grid")

            Menu {
                Button("Select Videos", systemImage: "checkmark.circle") { model.startChoosing() }
                    .disabled(model.rows.isEmpty)
                Button {
                    model.toggleFavorites()
                } label: {
                    Label(
                        model.favoritesOnly ? "Showing Favorites" : "Show Favorites",
                        systemImage: model.favoritesOnly ? "heart.fill" : "heart"
                    )
                }
                Picker("Watch", selection: $model.watchFilter) {
                    ForEach(WatchFilter.allCases, id: \.self) { filter in
                        Text(filter.label).tag(filter)
                    }
                }
                Menu("Sort by \(model.sort.label)") {
                    ForEach(LibrarySort.allCases) { item in
                        Button {
                            if model.sort == item {
                                model.sortAscending.toggle()
                            } else {
                                model.sort = item
                                model.sortAscending = item != .date
                            }
                            model.sortChanged()
                        } label: {
                            if model.sort == item {
                                Label(item.label, systemImage: model.sortAscending ? "chevron.up" : "chevron.down")
                            } else {
                                Text(item.label)
                            }
                        }
                    }
                }
                Divider()
                Button("Library Status") { model.showLibraryStatus = true }
                if model.isScanning {
                    Button("Stop Scan") { model.stopScan() }
                } else {
                    Button("Rescan") { model.rescan() }
                }
                if model.groupingRunning {
                    Button("Pause Grouping") { model.pauseGroupingSubjects() }
                } else if model.groupingPausedUntil != nil {
                    Button("Resume Grouping") { model.resumeGroupingSubjects() }
                } else if model.serverKeyConfigured {
                    Button("Group Subjects") { model.groupSubjectsNow() }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .accessibilityLabel("Library Options")

            Button {
                model.showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Settings")
        }
    }
}

private struct VideoCard: View {
    var model: LibraryModel
    var row: VideoListRow
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            model.tap(row.id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    VideoThumbnail(model: model, videoID: row.id, path: row.thumbnailPath)
                        .wide()
                    if let fraction = row.progressFraction, row.watchStatus == .inProgress {
                        ProgressView(value: fraction)
                            .tint(.white)
                            .padding(8)
                    }
                    VStack {
                        HStack {
                            if row.isFavorite {
                                Image(systemName: "heart.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.red, .white)
                                    .accessibilityHidden(true)
                            }
                            Spacer()
                            if row.watchStatus == .watched {
                                Image(systemName: "checkmark.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, .black.opacity(0.55))
                                    .accessibilityHidden(true)
                            }
                        }
                        Spacer()
                        HStack {
                            Spacer()
                            if row.durationSort > 0 {
                                Text(row.durationLabel)
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.black.opacity(0.62), in: Capsule())
                            }
                        }
                    }
                    .padding(8)
                    .foregroundStyle(.white)
                }
                // The row can be taller than this card when a neighbor's title takes two lines.
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if model.isChoosing ? model.isChosen(row.id) : model.selectedID == row.id {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: model.isChoosing ? 3 : 2)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if model.isChoosing {
                        ChoiceMark(chosen: model.isChosen(row.id))
                            .padding(8)
                    }
                }

                Text(row.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !model.isChoosing { actions }
        }
        .accessibilityAddTraits(model.isChosen(row.id) ? .isSelected : [])
        .accessibilityLabel(row.title)
        .accessibilityHint(subtitle)
    }

    private var subtitle: String {
        let channel = row.channel.isEmpty ? row.filename : row.channel
        if row.dateLabel.isEmpty { return channel }
        return "\(channel) · \(row.dateLabel)"
    }

    @ViewBuilder
    private var actions: some View {
        Button(row.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill") {
            model.play(id: row.id, fromStart: false)
        }
        if row.resumePosition > 0 {
            Button("Play from Start", systemImage: "gobackward") {
                model.play(id: row.id, fromStart: true)
            }
        }
        Button(row.watchStatus == .watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark") {
            model.mark(ids: [row.id], watched: row.watchStatus != .watched)
        }
        Button(row.isFavorite ? "Unfavorite" : "Favorite", systemImage: row.isFavorite ? "heart.slash" : "heart") {
            model.setFavorite(ids: [row.id], isFavorite: !row.isFavorite)
        }
        if let url = model.webpageURL(for: row) {
            Button("Source Video", systemImage: "safari") { openURL(url) }
        }
    }
}

private struct VideoRow: View {
    var model: LibraryModel
    var row: VideoListRow
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            model.tap(row.id)
        } label: {
            HStack(spacing: 12) {
                if model.isChoosing {
                    ChoiceMark(chosen: model.isChosen(row.id))
                }
                VideoThumbnail(model: model, videoID: row.id, path: row.thumbnailPath, width: 112)
                    .frame(width: 112, height: 63)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(row.channel.isEmpty ? row.filename : row.channel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(row.dateLabel)
                        if row.durationSort > 0 {
                            Text(row.durationLabel).monospacedDigit()
                        }
                        Text(row.progressLabel)
                    }
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    if let fraction = row.progressFraction, row.watchStatus == .inProgress {
                        ProgressView(value: fraction)
                    }
                }
                Spacer(minLength: 0)
                if row.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.isChosen(row.id) ? .isSelected : [])
        .listRowBackground((model.isChoosing ? model.isChosen(row.id) : model.selectedID == row.id) ? Color.accentColor.opacity(0.12) : Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !model.isChoosing {
                Button {
                    model.play(id: row.id, fromStart: false)
                } label: {
                    Label(row.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill")
                }
                .tint(.accentColor)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !model.isChoosing {
                Button {
                    model.mark(ids: [row.id], watched: row.watchStatus != .watched)
                } label: {
                    Label(row.watchStatus == .watched ? "Unwatched" : "Watched", systemImage: "checkmark")
                }
                .tint(row.watchStatus == .watched ? .gray : .green)
                Button {
                    model.setFavorite(ids: [row.id], isFavorite: !row.isFavorite)
                } label: {
                    Label(row.isFavorite ? "Unfavorite" : "Favorite", systemImage: row.isFavorite ? "heart.slash" : "heart")
                }
                .tint(.red)
            }
        }
        .contextMenu {
            if !model.isChoosing {
                Button(row.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill") {
                    model.play(id: row.id, fromStart: false)
                }
                if row.resumePosition > 0 {
                    Button("Play from Start", systemImage: "gobackward") {
                        model.play(id: row.id, fromStart: true)
                    }
                }
                Button(row.watchStatus == .watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark") {
                    model.mark(ids: [row.id], watched: row.watchStatus != .watched)
                }
                Button(row.isFavorite ? "Unfavorite" : "Favorite", systemImage: row.isFavorite ? "heart.slash" : "heart") {
                    model.setFavorite(ids: [row.id], isFavorite: !row.isFavorite)
                }
                if let url = model.webpageURL(for: row) {
                    Button("Source Video", systemImage: "safari") { openURL(url) }
                }
            }
        }
    }
}

/// The circle that shows whether a video is picked.
private struct ChoiceMark: View {
    var chosen: Bool

    var body: some View {
        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, chosen ? Color.accentColor : Color.white)
            .background(chosen ? Color.clear : Color.black.opacity(0.35), in: Circle())
            .font(.title2)
            .accessibilityHidden(true)
    }
}

/// What can be done to the picked videos. The server makes each change.
private struct ChoosingBar: View {
    var model: LibraryModel

    var body: some View {
        let chosen = model.chosenRows
        let allFavorited = !chosen.isEmpty && chosen.allSatisfy(\.isFavorite)
        HStack(spacing: 0) {
            action("Watched", "checkmark.circle") { model.markChosen(watched: true) }
            action("Unwatched", "circle.dashed") { model.markChosen(watched: false) }
            action(allFavorited ? "Unfavorite" : "Favorite", allFavorited ? "heart.slash" : "heart") {
                model.setChosenFavorite(!allFavorited)
            }
        }
        .disabled(chosen.isEmpty || !model.indexConnected)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func action(_ title: String, _ symbol: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("chosen-\(title.lowercased())")
    }
}
