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
    @State private var apiKeyDraft = ""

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

            LabeledContent("App Data") {
                Text(model.appDataURL.path)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            HStack {
                Button("Choose App Data Folder…") {
                    model.chooseAppDataFolder()
                }
                .disabled(model.isScanning)
                Button("Show in Finder") {
                    model.revealAppData()
                }
            }
            if !model.appDataIsDefault {
                Button("Use the Folder on This Mac") {
                    model.useDefaultAppDataFolder()
                }
                .disabled(model.isScanning)
            }
            Text("The video index and watch state are stored here. A shared drive lets a Mac, iPhone, iPad, and Apple TV on your network use the same progress. An index already in the folder you choose is kept. This Mac's index is copied only when that folder does not have one yet.")
                .font(.callout)
                .foregroundStyle(.secondary)

            SecureField("xAI API key", text: $apiKeyDraft)
            HStack {
                Button("Save Key") {
                    model.saveAPIKey(apiKeyDraft)
                    apiKeyDraft = ""
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if model.apiKeyIsSet {
                    Button("Remove Key") {
                        model.removeAPIKey()
                        apiKeyDraft = ""
                    }
                }
            }
            Text(apiKeyHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .padding(20)
        .frame(width: 560)
    }

    private var apiKeyHelp: String {
        var text = "Collections ask the xAI API to name a subject for each video. The request includes the title and the YouTube tags, and a video is sent again only when those change. The key stays on this Mac. It is not copied into the shared app data folder."
        if model.apiKeyFromEnvironment {
            text += " This launch is using the XAI_API_KEY environment variable. A key saved here is what the Dock uses."
        } else if model.apiKeyIsSet {
            text += " A key is saved on this Mac."
        }
        return text
    }
}
