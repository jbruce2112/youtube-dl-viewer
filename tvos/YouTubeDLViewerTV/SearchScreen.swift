import SwiftUI

struct SearchScreen: View {
    var model: LibraryModel
    var open: (Route) -> Void
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            if trimmed.isEmpty {
                ContentUnavailableView(
                    "Search the Library",
                    systemImage: "magnifyingglass",
                    description: Text("Titles, channels, descriptions, tags, and filenames.")
                )
                .padding(.top, 80)
            } else {
                FoundVideos(model: model, text: trimmed, emptyText: "No Matches", open: open)
            }
        }
        .scrollClipDisabled()
        .searchable(text: $text, prompt: "Titles, channels, or filenames")
    }
}
