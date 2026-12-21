import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Bindable var model: LibraryModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if !model.didStart {
                ProgressView("Opening Library")
            } else if model.identityChoices != nil {
                IdentityPicker(model: model)
            } else if model.mediaRoot == nil {
                WelcomeView(model: model)
            } else if sizeClass == .regular {
                PadShell(model: model)
            } else {
                PhoneShell(model: model)
            }
        }
        .fileImporter(
            isPresented: Binding(
                get: { model.folderRequest != nil },
                set: { if !$0 { model.folderRequest = nil } }
            ),
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: model.completePick
        )
        .sheet(isPresented: $model.showSettings) {
            NavigationStack {
                SettingsScreen(model: model)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showSettings = false }
                        }
                    }
            }
        }
        .alert(
            "Couldn't Complete That",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                model.checkpointPlayback()
            }
        }
        .task {
            await model.startup()
        }
    }
}

struct PhoneShell: View {
    @Bindable var model: LibraryModel

    var body: some View {
        NavigationStack {
            LibraryScreen(model: model, showsCollectionsButton: true)
                .navigationDestination(item: $model.selectedID) { id in
                    DetailScreen(model: model, videoID: id)
                }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomChrome(model: model)
        }
        .fullScreenCover(isPresented: $model.playerExpanded) {
            FullPlayer(model: model)
        }
        .sheet(isPresented: $model.showCollections) {
            NavigationStack {
                CollectionsScreen(model: model)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showCollections = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

struct PadShell: View {
    @Bindable var model: LibraryModel

    var body: some View {
        NavigationSplitView {
            CollectionsScreen(model: model)
        } content: {
            LibraryScreen(model: model, showsCollectionsButton: false)
        } detail: {
            if let id = model.selectedID {
                DetailScreen(model: model, videoID: id)
            } else {
                ContentUnavailableView(
                    "No Video Selected",
                    systemImage: "play.rectangle",
                    description: Text("Choose a video. It plays on this screen, and you can keep browsing.")
                )
            }
        }
        .navigationSplitViewStyle(.balanced)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            BottomChrome(model: model)
        }
        .fullScreenCover(isPresented: $model.playerExpanded) {
            FullPlayer(model: model)
        }
    }
}

struct WelcomeView: View {
    @Bindable var model: LibraryModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.primary)
                        .padding(.top, 12)
                    Text("A library for the videos you keep")
                        .font(.largeTitle.weight(.semibold))
                    Text("Choose the folder of videos saved with yt-dlp. Search, collections, and playback all use the index, so opening the app does not walk the archive.")
                    Text("To share watch progress and favorites with the Mac app, also choose that Mac's app-data folder. The video folder on this iPhone can live at a different path. The shared catalog keeps the archive's original path, and a rescan writes that path back.")
                        .foregroundStyle(.secondary)
                    VStack(spacing: 12) {
                        Button {
                            model.beginPick(.videos)
                        } label: {
                            Label("Choose Videos", systemImage: "folder")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Button {
                            model.beginPick(.appData)
                        } label: {
                            Label("Choose Shared Index", systemImage: "externaldrive")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                    if !model.appDataIsDefault {
                        Text("Shared index: \(model.appDataURL.path)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("YouTube DL Viewer")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        model.showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
        }
    }
}

struct IdentityPicker: View {
    @Bindable var model: LibraryModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("This folder name matches more than one library in the shared index. Choose which index should record watch progress.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Section("Shared indexes") {
                    ForEach(model.identityChoices ?? [], id: \.archivePath) { entry in
                        Button {
                            Task { await model.chooseIdentity(.shared(entry.archivePath)) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.archivePath)
                                    .foregroundStyle(.primary)
                                Text(entry.database)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section {
                    Button("Keep a Separate Index on This iPhone") {
                        Task { await model.chooseIdentity(.local) }
                    }
                }
            }
            .navigationTitle("Which Library?")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
