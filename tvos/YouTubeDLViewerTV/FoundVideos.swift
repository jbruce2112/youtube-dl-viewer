import SwiftUI
import YouTubeDLViewerCore

/// The videos of a search or a collection. They keep up with the library while they are on screen.
struct FoundVideos: View {
    var model: LibraryModel
    var text = ""
    var collection: String?
    var emptyText: String
    var open: (Route) -> Void
    @State private var state = Loading.waiting

    private enum Loading {
        case waiting
        case failed(String)
        case loaded([VideoListRow])
    }

    private struct Request: Equatable {
        var text: String
        var collection: String?
        var revision: IndexRevision?
        var connection: ObjectIdentifier?
        var isPlaying: Bool
    }

    var body: some View {
        Group {
            switch state {
            case .waiting:
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 160)
            case .failed(let message):
                ContentUnavailableView(
                    "Server Is Away", systemImage: "wifi.slash", description: Text(message)
                )
                .padding(.top, 160)
            case .loaded(let rows) where rows.isEmpty:
                ContentUnavailableView(emptyText, systemImage: "film")
                    .padding(.top, 160)
            case .loaded(let rows):
                VideoGrid(model: model, rows: rows, open: open)
            }
        }
        .task(id: request) { await load() }
    }

    private var request: Request {
        Request(
            text: text, collection: collection, revision: model.allVideosRevision, connection: model.connectionID,
            isPlaying: model.playingVideoID != nil
        )
    }

    private func load() async {
        // The library changes every few seconds while a video plays, and nobody sees this then.
        guard model.playingVideoID == nil else { return }
        // Waits for the next letter.
        if !text.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        guard !Task.isCancelled else { return }
        let loaded: Loading
        do {
            loaded = .loaded(try await model.findVideos(matching: text, collection: collection).sorted {
                $0.dateSort == $1.dateSort ? $0.id < $1.id : $0.dateSort > $1.dateSort
            })
        } catch {
            loaded = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled else { return }
        state = loaded
    }
}
