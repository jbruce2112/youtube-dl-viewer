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
        .background {
            FolderImporterPresenter(model: model)
        }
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
            Form {
                Section {
                    Text("Choose the video folder, then choose where the index lives. The library opens after that.")
                }
                Section {
                    Text(model.setupVideoURL?.path ?? model.setupFolderStatus ?? "Not chosen")
                        .font(.callout)
                        .foregroundStyle(model.setupVideoURL == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                    Button("Choose Video Folder") { model.beginPick(.videos) }
                } header: {
                    Text("Videos")
                } footer: {
                    Text("This folder can sit at a different path than the one on the Mac. The shared catalog keeps the archive's original path.")
                }
                Section {
                    Text(model.appDataIsDefault ? "On this iPhone" : model.appDataURL.path)
                        .font(.callout)
                        .foregroundStyle(model.appDataIsDefault ? .secondary : .primary)
                        .textSelection(.enabled)
                    Button(model.appDataIsDefault ? "Choose the Mac's App Data Folder" : "Choose a Different App Data Folder") {
                        model.beginPick(.appData)
                    }
                    if !model.appDataIsDefault {
                        Button("Use the Index on This iPhone") {
                            Task { await model.useDeviceAppData() }
                        }
                    }
                } header: {
                    Text("Index")
                } footer: {
                    Text("Watch progress, favorites, and recent videos are stored here. Choose the folder the Mac uses to share them, or leave the index on this iPhone.")
                }
                Section {
                    Button("Open Library") {
                        Task { await model.openSetupLibrary() }
                    }
                    .disabled(model.setupVideoURL == nil)
                }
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

/// A fresh importer each time. SwiftUI's folder picker ignores a second request on the same modifier.
private struct FolderImporterPresenter: View {
    @Bindable var model: LibraryModel

    var body: some View {
        Color.clear
            .fileImporter(
                isPresented: Binding(
                    get: { model.folderRequest != nil },
                    set: { model.setFolderImporterPresented($0) }
                ),
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false,
                onCompletion: model.completePick
            )
            .id(model.folderPickerID)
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
