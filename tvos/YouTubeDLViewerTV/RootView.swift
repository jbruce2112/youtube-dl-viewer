import SwiftUI
import YouTubeDLViewerCore

struct RootView: View {
    @Bindable var model: LibraryModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if !model.didStart {
                ProgressView("Opening Library")
            } else if model.identityChoices != nil {
                LibraryPicker(model: model)
            } else if !model.indexReady {
                NavigationStack {
                    ServerScreen(model: model)
                }
            } else {
                NavigationStack {
                    LibraryScreen(model: model)
                }
            }
        }
        .fullScreenCover(isPresented: isPlaying) {
            PlayerScreen(model: model)
        }
        .alert("Couldn't Complete That", isPresented: showsError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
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

    private var isPlaying: Binding<Bool> {
        Binding(
            get: { model.playingVideoID != nil },
            set: { if !$0 { model.stopPlayback() } }
        )
    }

    /// The player shows its own errors, and an alert can't open from under it.
    private var showsError: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil && model.playingVideoID == nil },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }
}

private struct LibraryPicker: View {
    var model: LibraryModel

    var body: some View {
        NavigationStack {
            List {
                Section("This server has more than one library.") {
                    ForEach(model.identityChoices ?? [], id: \.database) { entry in
                        Button {
                            Task { await model.chooseLibrary(entry) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.archivePath)
                                Text(entry.database)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Which Library?")
        }
    }
}
