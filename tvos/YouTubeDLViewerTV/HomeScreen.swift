import SwiftUI
import YouTubeDLViewerCore

/// Rows of videos to pick from: the ones someone is in the middle of, then the newest, favorites, and recently played.
struct HomeScreen: View {
    var model: LibraryModel
    var open: (Route) -> Void
    @State private var shelves: [Shelf] = []

    private struct Shelf: Identifiable {
        var title: String
        var rows: [VideoListRow]
        var playsAtOnce = false
        var id: String { title }
    }

    private static let length = 20

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 56) {
                if model.isOffline {
                    Label("The index server isn't answering. This is the list from last time.", systemImage: "wifi.slash")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                ForEach(shelves) { shelf in
                    VStack(alignment: .leading, spacing: 24) {
                        Text(shelf.title)
                            .font(.title3.weight(.semibold))
                        row(shelf)
                    }
                    .focusSection()
                }
            }
        }
        .scrollClipDisabled()
        .overlay {
            if shelves.isEmpty {
                ContentUnavailableView(
                    "No Videos Yet",
                    systemImage: "film",
                    description: Text("Videos show up here once the index server finds them.")
                )
            }
        }
        .onChange(of: model.allVideosRevision, initial: true) { _, _ in
            shelves = Self.shelves(model.allVideos)
        }
    }

    private func row(_ shelf: Shelf) -> some View {
        ScrollView(.horizontal) {
            // Not lazy: a lazy row takes its height from the first card, and cuts the thumbnails of longer titles.
            HStack(alignment: .top, spacing: 48) {
                ForEach(shelf.rows) { row in
                    VideoCard(model: model, row: row, playsAtOnce: shelf.playsAtOnce, open: open)
                        .containerRelativeFrame(.horizontal, count: 4, spacing: 48)
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    private static func shelves(_ videos: [VideoListRow]) -> [Shelf] {
        func first(_ rows: [VideoListRow], by key: (VideoListRow) -> Double) -> [VideoListRow] {
            // This runs every few seconds while a video plays, so it moves small keys around instead of whole rows.
            // In steps, because the compiler gives up on one long expression.
            var order: [(key: Double, id: Int64, index: Int)] = rows.indices.map { (key(rows[$0]), rows[$0].id, $0) }
            order.sort { $0.key == $1.key ? $0.id < $1.id : $0.key > $1.key }
            return order.prefix(length).map { rows[$0.index] }
        }
        return [
            Shelf(
                title: "Continue Watching",
                rows: first(videos.filter { $0.watchStatus == .inProgress }, by: \.viewedSort),
                playsAtOnce: true
            ),
            Shelf(title: "Newest", rows: first(videos, by: \.dateSort)),
            Shelf(title: "Favorites", rows: first(videos.filter(\.isFavorite), by: \.dateSort)),
            Shelf(title: "Recently Played", rows: first(videos.filter { $0.viewedSort > 0 }, by: \.viewedSort)),
        ].filter { !$0.rows.isEmpty }
    }
}
