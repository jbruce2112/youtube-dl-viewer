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
            } else if !model.indexReady {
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
    @State private var serverURLDraft = ""
    @State private var serverTokenDraft = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Enter the index server address and token. The catalog, watch progress, and subjects live there.")
                }
                Section {
                    TextField("http://server:8765", text: $serverURLDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Access token", text: $serverTokenDraft)
                        .textContentType(.password)
                    Button("Connect") {
                        model.saveIndexServer(url: serverURLDraft, token: serverTokenDraft)
                        serverTokenDraft = ""
                    }
                    .disabled(serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Index Server")
                } footer: {
                    Text(model.indexTokenIsSet
                         ? "A token is already saved. Leave the token blank to keep it."
                         : "The token stays on this iPhone. It is not written into the catalog.")
                }
                Section {
                    Text(model.setupVideoURL?.path ?? model.setupFolderStatus ?? "Not chosen")
                        .font(.callout)
                        .foregroundStyle(model.setupVideoURL == nil ? .secondary : .primary)
                        .textSelection(.enabled)
                    Button("Choose Video Folder") { model.beginPick(.videos) }
                } header: {
                    Text("Videos On This iPhone")
                } footer: {
                    Text("Choose a folder only when the video files are on this iPhone. Playback from the share uses the address stored with the library.")
                }
            }
            .navigationTitle("YouTube DL Viewer")
            .onAppear {
                if serverURLDraft.isEmpty {
                    serverURLDraft = model.indexServerURL
                }
            }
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
                    Text("This server has more than one library. Choose which catalog should record watch progress.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Section("Libraries") {
                    ForEach(model.identityChoices ?? [], id: \.database) { entry in
                        Button {
                            Task { await model.chooseLibrary(entry) }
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
            }
            .navigationTitle("Which Library?")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
