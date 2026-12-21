import AppKit
import SwiftUI
import YouTubeDLViewerCore

struct ContentView: View {
    @Bindable var model: LibraryModel

    var body: some View {
        NavigationSplitView {
            listColumn
                .navigationSplitViewColumnWidth(min: 560, ideal: 720)
        } detail: {
            DetailView(model: model)
                .navigationSplitViewColumnWidth(min: 320, ideal: 400)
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
        .frame(minWidth: 900, minHeight: 540)
    }

    private var listColumn: some View {
        VStack(spacing: 0) {
            if model.folderMissing {
                unavailableBanner
            }
            Group {
                switch model.listPresentation {
                case .table:
                    VideoTable(model: model)
                case .welcome:
                    welcome
                case .scanning:
                    scanning
                case .noMatches:
                    ContentUnavailableView.search(text: model.searchText)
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
        ToolbarItem(placement: .primaryAction) {
            Button {
                model.playSelected()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .help("Open the selected video")
            .disabled(model.selection.isEmpty)
        }
    }
}

struct VideoTable: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Table(model.rows, selection: $model.selection, sortOrder: $model.sortOrder) {
            TableColumn("Title", value: \.titleSort) { row in
                Text(row.title)
                    .lineLimit(1)
                    .help(row.filename)
            }
            .width(min: 200, ideal: 360)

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
            model.open(ids: ids, playerID: model.preferredPlayerID)
        }
    }

    @ViewBuilder
    private func tableMenu(_ ids: Set<Int64>) -> some View {
        if ids.isEmpty {
            Button("Choose Archive Folder…") { model.chooseFolder() }
            Button("Rescan Archive") { model.rescan() }
                .disabled(model.folderURL == nil || model.isScanning)
        } else {
            Button("Play") { model.open(ids: ids, playerID: model.preferredPlayerID) }
            Button("Open with Default App") { model.open(ids: ids, playerID: "system") }
            Menu("Open With") {
                ForEach(Players.options().filter { $0.id != "system" }) { player in
                    Button(player.title) { model.open(ids: ids, playerID: player.id) }
                }
                Divider()
                Button("Choose App…") { model.chooseAppAndOpen(ids: ids) }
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

    private func sourceMenuTitle(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtube") || host.contains("youtu.be") {
            return "Open on YouTube"
        }
        return "Open Source Video"
    }
}
