import SwiftUI
import YouTubeDLViewerCore

/// The comments saved for one YouTube video. The Mac app fetches them, and the index server keeps them.
struct CommentsSection: View {
    var model: LibraryModel
    var youtubeID: String
    @State private var state = Loading.waiting

    private enum Loading {
        case waiting
        case notFetched
        case failed(String)
        case loaded([SavedComment])
    }

    private struct Request: Equatable {
        var youtubeID: String
        var connection: ObjectIdentifier?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Comments")
                .font(.headline)
            switch state {
            case .waiting:
                ProgressView()
            case .notFetched:
                note("Comments haven't been fetched yet. The Mac app fetches them.")
            case .failed(let message):
                note(message)
            case .loaded(let comments) where comments.isEmpty:
                note("No comments.")
            case .loaded(let comments):
                ForEach(comments) { comment in
                    CommentRow(comment: comment)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: Request(youtubeID: youtubeID, connection: model.connectionID)) {
            await load()
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func load() async {
        state = .waiting
        let loaded: Loading
        do {
            loaded = try await model.savedComments(youtubeID: youtubeID).map { .loaded($0) } ?? .notFetched
        } catch {
            loaded = .failed(error.localizedDescription)
        }
        guard !Task.isCancelled else { return }
        state = loaded
    }
}

private struct CommentRow: View {
    var comment: SavedComment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(comment.author.isEmpty ? "Someone" : comment.author)
                .font(.callout.weight(.semibold))
            Text(comment.text)
                .textSelection(.enabled)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(meta)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var meta: String {
        let likes = comment.likeCount == 1 ? "1 like" : "\(Format.decimal(Int64(comment.likeCount))) likes"
        guard let published = comment.publishedAt else { return likes }
        let day = Date(timeIntervalSince1970: published).formatted(date: .abbreviated, time: .omitted)
        return "\(likes) · \(day)"
    }
}
