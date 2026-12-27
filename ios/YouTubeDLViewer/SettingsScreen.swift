import SwiftUI
import YouTubeDLViewerCore

struct SettingsScreen: View {
    @Bindable var model: LibraryModel
    @State private var serverURLDraft = ""
    @State private var serverTokenDraft = ""

    var body: some View {
        Form {
            Section {
                Toggle("Include subfolders", isOn: Binding(
                    get: { model.includeSubfolders ?? true },
                    set: { model.setIncludeSubfolders($0) }
                ))
                .disabled(model.includeSubfolders == nil)
                if model.isScanning {
                    Text(model.statusLine)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Stop Scan") { model.stopScan() }
                } else {
                    Button("Rescan") { model.rescan() }
                        .disabled(!model.indexConnected)
                }
            } header: {
                Text("Archive")
            } footer: {
                Text("Rescan reads filenames and file headers. It does not play the videos or delete files. Include subfolders is kept on the index server for every app and applies from the next rescan.")
            }

            Section {
                TextField("http://server:8765", text: $serverURLDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("Access token", text: $serverTokenDraft)
                    .textContentType(.password)
                Button("Save Index Server") {
                    model.saveIndexServer(url: serverURLDraft, token: serverTokenDraft)
                    serverTokenDraft = ""
                }
                .disabled(serverURLDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if model.catalogMatches.count > 1 {
                    ForEach(model.catalogMatches, id: \.database) { entry in
                        Button(entry.archivePath) {
                            Task { await model.chooseLibrary(entry) }
                        }
                        .disabled(model.isScanning)
                    }
                } else if let shared = model.sharedArchivePath {
                    Text(shared)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Index Server")
            } footer: {
                Text(model.indexTokenIsSet
                     ? "A token is already saved. Leave the token blank to keep it. The xAI API key stays on the index server."
                     : "The token stays on this iPhone. The xAI API key stays on the index server.")
            }

            Section {
                if let note = model.groupingNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if model.groupingRunning {
                    Button("Stop Grouping") { model.stopGroupingSubjects() }
                } else if model.serverKeyConfigured {
                    Button("Group Subjects") { model.groupSubjectsNow() }
                        .disabled(!model.indexConnected || model.isScanning)
                }
            } header: {
                Text("Subjects")
            } footer: {
                Text("Grouping runs on the index server. YouTube tags are still downloaded on the Mac.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if serverURLDraft.isEmpty {
                serverURLDraft = model.indexServerURL
            }
        }
    }
}
