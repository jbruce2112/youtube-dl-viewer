import SwiftUI
import YouTubeDLViewerCore

struct SettingsScreen: View {
    @Bindable var model: LibraryModel
    @AppStorage("includeSubfolders") private var includeSubfolders = true
    @State private var apiKeyDraft = ""
    @State private var smbRootDraft = ""
    @State private var smbUserDraft = ""
    @State private var smbPasswordDraft = ""
    @State private var loadedSMBDrafts = false
    @State private var serverBrowser = SMBServerBrowser()

    var body: some View {
        Form {
            Section {
                LabeledContent("Videos") {
                    Text(model.mediaRoot?.path ?? "Not chosen")
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.trailing)
                }
                Button("Choose Video Folder") { model.beginPick(.videos) }
                Toggle("Include subfolders", isOn: $includeSubfolders)
                if model.isScanning {
                    Text(model.statusLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Stop Scan") { model.stopScan() }
                } else {
                    Button("Rescan") { model.rescan() }
                        .disabled(model.mediaRoot == nil)
                }
            } header: {
                Text("Archive")
            } footer: {
                Text("Rescan reads filenames and file headers. It does not play the videos or delete files. Include subfolders applies the next time you rescan.")
            }

            Section {
                if let folder = playbackFolder {
                    LabeledContent("Folder") {
                        Text(folder)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.trailing)
                    }
                }
                if playbackChoices.isEmpty {
                    TextField("smb://server/share/folder", text: $smbRootDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } else {
                    ForEach(playbackChoices) { folder in
                        Button {
                            smbRootDraft = folder.url
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.server)
                                    if playbackFolder == nil || folder.folder != playbackFolder {
                                        Text(folder.folder)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if selectedPlaybackURL == folder.url {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                TextField("Username", text: $smbUserDraft)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $smbPasswordDraft)
                    .textContentType(.password)
                if model.smbPasswordIsSet {
                    Text("A password is saved on this iPhone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if model.smbPlaybackApplies {
                    Text("Videos in this folder play from the share.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if model.playbackArchiveRoot() != nil {
                    Text("Videos play from the server recorded for this archive. Save a username and password if the share asks for one.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if !model.smbArchiveRoot.isEmpty, model.indexRoot != nil {
                    Text("This address is saved for another folder. Save it again to use it here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Button("Save Playback") {
                    guard model.saveSMBPlayback(root: smbRootDraft, username: smbUserDraft, password: smbPasswordDraft) else {
                        return
                    }
                    smbPasswordDraft = ""
                    smbRootDraft = model.smbArchiveRoot
                    smbUserDraft = model.smbUsername
                }
                .disabled(
                    model.indexRoot == nil
                        || smbRootDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                if !model.smbArchiveRoot.isEmpty {
                    Button("Clear Playback", role: .destructive) {
                        model.clearSMBPlayback()
                        smbRootDraft = ""
                        smbUserDraft = ""
                        smbPasswordDraft = ""
                    }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text(playbackFooter)
            }

            if model.sharedArchivePath != nil || !model.catalogMatches.isEmpty {
                Section {
                    if let shared = model.sharedArchivePath {
                        Text("Watch progress is stored in the shared index for \(shared).")
                            .font(.callout)
                        Button("Use a Separate Index on This iPhone") {
                            Task { await model.useIdentity(.local) }
                        }
                        .disabled(model.isScanning)
                    } else {
                        Text("This iPhone keeps its own index for this folder.")
                            .font(.callout)
                        ForEach(model.catalogMatches, id: \.archivePath) { entry in
                            Button("Use the Shared Index") {
                                Task { await model.useIdentity(.shared(entry.archivePath)) }
                            }
                            .disabled(model.isScanning)
                            Text(entry.archivePath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Index")
                } footer: {
                    Text("A separate index does not change the shared one. Videos grouped on the Mac stay in the shared index.")
                }
            }

            Section {
                LabeledContent("App Data") {
                    Text(model.appDataURL.path)
                        .lineLimit(3)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.trailing)
                }
                Button("Choose App Data Folder") { model.beginPick(.appData) }
                    .disabled(model.isScanning)
                if !model.appDataIsDefault {
                    Button("Use the Folder on This iPhone") {
                        Task { await model.useDeviceAppData() }
                    }
                    .disabled(model.isScanning)
                }
            } header: {
                Text("Shared Index")
            } footer: {
                Text("The video index and watch state are stored here. Choose the same folder the Mac uses. An index already in that folder is kept. This iPhone's index is copied only when that folder does not have one yet.")
            }

            Section {
                if model.apiKeyFromEnvironment {
                    Text("Using the key from the environment.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                SecureField("xAI API key", text: $apiKeyDraft)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save Key") {
                    model.saveAPIKey(apiKeyDraft)
                    apiKeyDraft = ""
                }
                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if model.apiKeyIsSet {
                    Button("Remove Key", role: .destructive) {
                        model.removeAPIKey()
                        apiKeyDraft = ""
                    }
                }
                if let note = model.groupingNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if model.apiKeyIsSet {
                    if model.groupingRunning {
                        Button("Stop Grouping") { model.stopGroupingSubjects() }
                    } else {
                        Button("Group Subjects") { model.groupSubjectsNow() }
                            .disabled(model.mediaRoot == nil || model.isScanning)
                    }
                }
            } header: {
                Text("Subjects")
            } footer: {
                Text("The key stays on this iPhone. Requests send the title and YouTube tags. The key is not written into the shared index. YouTube tags are downloaded on the Mac. This iPhone groups videos from the tags already stored in the index.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            model.refreshSuggestedPlayback()
            serverBrowser.start()
            guard !loadedSMBDrafts else { return }
            loadedSMBDrafts = true
            if model.smbArchiveRoot.isEmpty, let suggested = model.suggestedPlaybackFolder {
                smbRootDraft = suggested.url
            } else {
                smbRootDraft = model.smbArchiveRoot
            }
            smbUserDraft = model.smbUsername
        }
        .onDisappear {
            serverBrowser.stop()
        }
    }

    private var playbackFolder: String? {
        model.suggestedPlaybackFolder?.folder
    }

    private var playbackChoices: [NetworkFolder] {
        let saved = NetworkFolder.parse(model.smbArchiveRoot) ?? NetworkFolder.parse(smbRootDraft)
        return NetworkFolder.choices(
            archive: model.suggestedPlaybackFolder,
            discoveredServers: serverBrowser.names,
            saved: saved
        )
    }

    private var selectedPlaybackURL: String? {
        NetworkFolder.parse(smbRootDraft)?.url
    }

    private var playbackFooter: String {
        var text = playbackChoices.isEmpty
            ? "Open this archive on the Mac once. The phone then plays from that server. Add a username and password if the share asks for one. The password stays on this iPhone."
            : "Videos play from this server. A saved username and password are used when the share asks for them. The password stays on this iPhone."
        if model.smbPasswordIsSet {
            text += " Leave the password blank to keep the one already saved."
        }
        return text
    }
}
