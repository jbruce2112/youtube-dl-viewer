import SwiftUI

/// The index server's address and token. It opens by itself until the app has a library to show.
struct ServerScreen: View {
    var model: LibraryModel
    @State private var url = ""
    @State private var token = ""

    var body: some View {
        Form {
            Section {
                TextField("http://server:8765", text: $url)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .accessibilityIdentifier("server-address")
                    // The field draws its own shape.
                    .listRowBackground(Color.clear)
                SecureField("Access token", text: $token)
                    .textContentType(.password)
                    .accessibilityIdentifier("server-token")
                    .listRowBackground(Color.clear)
                Button("Connect") {
                    model.saveIndexServer(url: url, token: token)
                    token = ""
                }
                .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } header: {
                Text("Index Server")
            } footer: {
                Text(model.indexTokenIsSet
                     ? "A token is already saved. Leave it blank to keep it."
                     : "Your iPhone can type here: open the keyboard notification that appears on it.")
            }
            Section {
                // Without an address the status only says to add one, which is what this screen is for.
                if !model.indexServerURL.isEmpty, let status = model.statusBanner {
                    Text(status)
                        .foregroundStyle(.secondary)
                }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    LabeledContent("Version", value: version)
                }
            }
        }
        .navigationTitle("YouTube DL Viewer")
        .onAppear {
            if url.isEmpty { url = model.indexServerURL }
        }
    }
}
