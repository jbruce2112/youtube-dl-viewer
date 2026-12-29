import SwiftUI
import YouTubeDLViewerCore

/// One video: play it, mark it, and read about it.
struct VideoScreen: View {
    var model: LibraryModel
    var videoID: Int64
    var open: (Route) -> Void

    var body: some View {
        ScrollView {
            if let detail = model.detail, detail.id == videoID {
                content(detail)
            } else if model.isOffline {
                ContentUnavailableView(
                    "Server Is Away",
                    systemImage: "wifi.slash",
                    description: Text("The index server isn't answering. This video opens by itself once it does.")
                )
                .padding(.top, 240)
            } else if let problem = model.detailProblem {
                ContentUnavailableView {
                    Label("Couldn't Open This Video", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(problem)
                } actions: {
                    Button("Try Again") { Task { await model.loadDetail(id: videoID) } }
                }
                .padding(.top, 240)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 320)
            }
        }
        .scrollClipDisabled()
        // The model reads the open video again when the library changes or the server comes back.
        .task(id: videoID) {
            model.selectedID = videoID
            await model.loadDetail(id: videoID)
        }
        .onDisappear {
            if model.selectedID == videoID { model.selectedID = nil }
        }
    }

    private func content(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 48) {
            HStack(alignment: .top, spacing: 64) {
                VStack(alignment: .leading, spacing: 20) {
                    Text(detail.title)
                        .font(.title2.weight(.bold))
                        .lineLimit(3)
                    Text(facts(detail))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    actions(detail)
                        .padding(.top, 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                VideoThumbnail(model: model, videoID: detail.id, path: detail.thumbnailPath, width: 720)
                    .wide()
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(alignment: .bottom) {
                        if detail.watchStatus == .inProgress, let fraction = detail.progressFraction {
                            ProgressView(value: fraction)
                                .tint(.white)
                                .padding(20)
                        }
                    }
                    .frame(width: 720)
            }
            let capsules = detail.tagCapsules(in: model.collections).filter { $0.collectionTag != nil }
            if !capsules.isEmpty {
                section("Collections") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 24) {
                            ForEach(capsules) { capsule in
                                Button(capsule.title) {
                                    if let tag = capsule.collectionTag { open(.collection(tag: tag, name: capsule.title)) }
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
            }
            if !detail.videoDescription.isEmpty {
                section("Description") {
                    ReadableText(paragraphs: ReadableText.split(detail.videoDescription))
                }
            }
            if let youtubeID = detail.videoID?.trimmingCharacters(in: .whitespacesAndNewlines), !youtubeID.isEmpty {
                section("Comments") {
                    CommentsList(model: model, youtubeID: youtubeID)
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func actions(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 24) {
                Button {
                    model.play(id: detail.id, fromStart: false)
                } label: {
                    Label(detail.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                if detail.resumePosition > 0 {
                    Button("Play from Start") { model.play(id: detail.id, fromStart: true) }
                }
            }
            HStack(spacing: 24) {
                Button {
                    model.setFavorite(ids: [detail.id], isFavorite: !detail.isFavorite)
                } label: {
                    Label(
                        detail.isFavorite ? "Favorited" : "Favorite",
                        systemImage: detail.isFavorite ? "heart.fill" : "heart"
                    )
                }
                Button(detail.watchStatus == .watched ? "Mark Unwatched" : "Mark Watched") {
                    model.mark(ids: [detail.id], watched: detail.watchStatus != .watched)
                }
            }
        }
    }

    private func facts(_ detail: VideoDetail) -> String {
        var parts = [detail.channel.isEmpty ? detail.uploader : detail.channel]
        parts.append(Format.isoDay(from: detail.uploadDate ?? "") ?? "")
        if detail.watchStatus == .inProgress {
            parts.append("\(Format.duration(detail.watchPosition)) of \(Format.duration(detail.duration))")
        } else if detail.duration != nil {
            parts.append(Format.duration(detail.duration))
        }
        if detail.watchStatus == .watched { parts.append("Watched") }
        parts.append(detail.resolutionLabel ?? "")
        parts.append(detail.codecLabel ?? "")
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// Text that is longer than the screen. The remote scrolls by moving the focus, so each part of the text can have it.
private struct ReadableText: View {
    var paragraphs: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                ReadableCard { Text(paragraph) }
            }
        }
    }

    /// Whole lines, in parts of up to about 500 letters.
    static func split(_ text: String) -> [String] {
        var parts: [String] = []
        for line in text.prefix(12_000).split(separator: "\n", omittingEmptySubsequences: true) {
            if let last = parts.last, last.count + line.count < 500 {
                parts[parts.count - 1] = last + "\n" + line
            } else {
                parts.append(String(line))
            }
        }
        return parts
    }
}

private struct ReadableCard<Content: View>: View {
    @ViewBuilder var content: Content
    @FocusState private var isFocused: Bool

    var body: some View {
        content
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(.white.opacity(isFocused ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            // The text lines up with its heading, and the highlight goes past it.
            .padding(.horizontal, -20)
    }
}

private struct CommentsList: View {
    var model: LibraryModel
    var youtubeID: String
    @State private var comments: [SavedComment] = []
    @State private var note: String?

    private struct Request: Equatable {
        var youtubeID: String
        var connection: ObjectIdentifier?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(comments) { comment in
                ReadableCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(comment.author.isEmpty ? "Someone" : comment.author)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(comment.text)
                            .lineLimit(12)
                    }
                }
            }
        }
        .task(id: Request(youtubeID: youtubeID, connection: model.connectionID)) {
            do {
                let saved = try await model.savedComments(youtubeID: youtubeID)
                guard !Task.isCancelled else { return }
                comments = saved ?? []
                note = saved == nil ? "Comments haven't been fetched yet." : comments.isEmpty ? "No comments." : nil
            } catch {
                guard !Task.isCancelled else { return }
                note = error.localizedDescription
            }
        }
    }
}
