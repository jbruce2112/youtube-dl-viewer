import SwiftUI
import YouTubeDLViewerCore

@main
struct YouTubeDLViewerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView(model: LibraryModel.shared)
        }
        .defaultSize(width: 1180, height: 760)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            LibraryCommands(model: LibraryModel.shared)
        }

        Settings {
            SettingsView(model: LibraryModel.shared)
        }
    }
}

struct LibraryCommands: Commands {
    var model: LibraryModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Choose Archive Folder…") {
                model.chooseFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Button(model.isScanning ? "Scanning…" : "Rescan Archive") {
                model.rescan()
            }
            .keyboardShortcut("r")
            .disabled(model.folderURL == nil || model.isScanning)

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
    @AppStorage("includeSubfolders") private var includeSubfolders = true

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
            Text("Play shows the video in this window. Open in External Player uses the app chosen here.")
                .font(.callout)
                .foregroundStyle(.secondary)

            Toggle("Include subfolders", isOn: $includeSubfolders)
            Text("Applies the next time you rescan.")
                .font(.callout)
                .foregroundStyle(.secondary)

            LabeledContent("Archive") {
                Text(model.folderURL?.path ?? "Not chosen")
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Button("Choose Archive Folder…") {
                model.chooseFolder()
            }
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 560)
    }
}
