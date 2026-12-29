import SwiftUI
import YouTubeDLViewerCore

struct CollectionsScreen: View {
    var model: LibraryModel
    var open: (Route) -> Void

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 40), count: 3)

    var body: some View {
        ScrollView {
            if model.collections.isEmpty {
                ContentUnavailableView(
                    "No Collections Yet",
                    systemImage: "rectangle.stack",
                    description: Text("Subjects shared by at least three videos show up here.")
                )
                .padding(.top, 160)
            } else {
                LazyVGrid(columns: Self.columns, spacing: 40) {
                    ForEach(model.collections) { collection in
                        Button {
                            open(.collection(tag: collection.tag, name: collection.name))
                        } label: {
                            HStack {
                                Text(collection.name)
                                    .lineLimit(1)
                                Spacer(minLength: 16)
                                Text(Format.decimal(Int64(collection.count)))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .accessibilityLabel(collection.name)
                    }
                }
            }
        }
        .scrollClipDisabled()
    }
}

struct CollectionScreen: View {
    var model: LibraryModel
    var tag: String
    var name: String
    var open: (Route) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                Text(name)
                    .font(.title2.weight(.bold))
                FoundVideos(model: model, collection: tag, emptyText: "Nothing in This Collection", open: open)
            }
        }
        .scrollClipDisabled()
    }
}
