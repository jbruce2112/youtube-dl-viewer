import SwiftUI
import YouTubeDLViewerCore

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
        .sheet(isPresented: $model.showSettings) {
            NavigationStack {
                SettingsScreen(model: model)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { model.showSettings = false }
                        }
                    }
            }
            .modelAlerts(model, inFront: model.showSettings)
        }
        .modelAlerts(model, inFront: !coversLibrary)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.cameToFront()
            } else {
                model.checkpointPlayback()
            }
        }
        .task {
            await model.startup()
        }
        .watchesSoundOnly(of: model)
    }

    /// A sheet or the full-screen player is over the library.
    private var coversLibrary: Bool {
        model.showSettings || model.showCollections || model.showLibraryStatus || model.playerExpanded
    }
}

/// An alert can't open from a view that a sheet covers, so each sheet that can lead to one shows it itself.
private struct ModelAlerts: ViewModifier {
    @Bindable var model: LibraryModel
    var inFront: Bool

    func body(content: Content) -> some View {
        content
            .alert(
                "Couldn't Complete That",
                isPresented: Binding(
                    get: { inFront && model.errorMessage != nil },
                    set: { if !$0, inFront { model.errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .alert(
                "\(Format.decimal(Int64(model.missingVideos ?? 0))) Videos Are Missing",
                isPresented: Binding(
                    get: { inFront && model.missingVideos != nil },
                    set: { if !$0, inFront { model.missingVideos = nil } }
                ),
                presenting: model.missingVideos
            ) { count in
                Button("Keep Them", role: .cancel) {}
                Button("Remove from Library", role: .destructive) { model.rescan(confirmedRemovals: count) }
            } message: { _ in
                Text(
                    "Their files are not in the archive folder, so the library kept them. If a drive isn't mounted on "
                        + "the server, keep them, mount it, and rescan. Removing them also removes their watch progress "
                        + "and favorites."
                )
            }
    }
}

private extension View {
    func modelAlerts(_ model: LibraryModel, inFront: Bool) -> some View {
        modifier(ModelAlerts(model: model, inFront: inFront))
    }
}

struct PhoneShell: View {
    @Bindable var model: LibraryModel

    var body: some View {
        // Below the stack, not over it: the screens inside it don't see an inset from out here, and would go under it.
        VStack(spacing: 0) {
            NavigationStack {
                LibraryScreen(model: model, showsCollectionsButton: true)
                    .navigationDestination(item: $model.selectedID) { id in
                        DetailScreen(model: model, videoID: id)
                    }
            }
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
        VStack(spacing: 0) {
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
