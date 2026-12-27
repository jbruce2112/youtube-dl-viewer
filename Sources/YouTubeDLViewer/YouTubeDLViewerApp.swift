import SwiftUI
import YouTubeDLViewerCore

@main
struct YouTubeDLViewerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView(model: LibraryModel.shared)
        }
        .defaultSize(width: 1440, height: 760)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            LibraryCommands(model: LibraryModel.shared)
        }

        Window("Library Status", id: LibraryStatusView.windowID) {
            LibraryStatusView(model: LibraryModel.shared)
        }
        .defaultSize(width: 760, height: 820)
        .defaultLaunchBehavior(.suppressed)

        Window("Duplicates", id: DuplicatesView.windowID) {
            DuplicatesView(model: LibraryModel.shared)
        }
        .defaultSize(width: 1100, height: 760)
        .defaultLaunchBehavior(.suppressed)

        Settings {
            SettingsView(model: LibraryModel.shared)
        }
    }
}

struct LibraryCommands: Commands {
    var model: LibraryModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(model.isScanning ? "Scanning…" : "Rescan Archive") {
                model.rescan()
            }
            .keyboardShortcut("r")
            .disabled(model.folderURL == nil || model.isScanning)

            Button("Library Status") {
                openWindow(id: LibraryStatusView.windowID)
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(model.folderURL == nil)

            Button("Review Duplicates") {
                openWindow(id: DuplicatesView.windowID)
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(model.folderURL == nil)

            Divider()

            Button("Play") {
                model.playSelected()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.selection.isEmpty)

            Button("Reveal in Finder") {
                model.revealSelected()
            }
            .disabled(model.selection.isEmpty)
        }
    }
}

struct SettingsView: View {
    var model: LibraryModel
    @AppStorage(Players.preferredKey) private var preferredPlayerID = "system"
    @State private var serverURLDraft = ""
    @State private var serverTokenDraft = ""

    var body: some View {
        Form {
            Picker("Play with", selection: $preferredPlayerID) {
                ForEach(Players.options()) { player in
                    Text(player.title).tag(player.id)
                }
            }
            Button("Choose Another App…") {
                model.chooseDefaultApp()
            }
            Text("Play streams the video from the index server. Open in External Player uses the app chosen here when the file is on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Toggle("Include subfolders", isOn: Binding(
                get: { model.includeSubfolders ?? true },
                set: { model.setIncludeSubfolders($0) }
            ))
            .disabled(model.includeSubfolders == nil)
            Text("Kept on the index server for every app. Applies from the next rescan.")
                .font(.callout)
                .foregroundStyle(.secondary)

            LabeledContent("Archive") {
                Text(model.folderURL?.lastPathComponent ?? "Not chosen")
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Text("The archive folder is set on the index server. Play asks that server for the video.")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField("Index server", text: $serverURLDraft)
                .textFieldStyle(.roundedBorder)
            SecureField("Access token", text: $serverTokenDraft)
                .textFieldStyle(.roundedBorder)
            Button("Save Index Server") {
                model.saveIndexServer(url: serverURLDraft, token: serverTokenDraft)
                serverTokenDraft = ""
            }
            .disabled(serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Text(serverHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 560)
        .onAppear {
            if serverURLDraft.isEmpty {
                serverURLDraft = model.indexServerURL
            }
        }
    }

    private var serverHelp: String {
        var text = "This Mac asks the index server for the catalog, the video, watch progress, and subjects. Tags and comments are still downloaded here and sent to the server. The token stays in this app's settings."
        if model.indexTokenIsSet {
            text += " A token is already saved. Leave the token field blank to keep it."
        }
        text += " The xAI API key stays on the index server."
        return text
    }
}
