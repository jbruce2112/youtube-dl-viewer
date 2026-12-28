import SwiftUI
import UIKit
import YouTubeDLViewerCore

struct DetailScreen: View {
    @Bindable var model: LibraryModel
    var videoID: Int64
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var sizeClass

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
                .frame(minHeight: 320)
            } else if let problem = model.detailProblem {
                ContentUnavailableView {
                    Label("Couldn't Open This Video", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(problem)
                } actions: {
                    Button("Try Again") { Task { await model.loadDetail(id: videoID) } }
                }
                .frame(minHeight: 320)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 240)
            }
        }
        .navigationTitle(model.detail?.id == videoID ? model.detail?.title ?? "Video" : "Video")
        .navigationBarTitleDisplayMode(.inline)
        .background(Color(uiColor: .systemBackground))
        .task(id: videoID) {
            await model.loadDetail(id: videoID)
        }
    }

    private func content(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            player(detail)
            Text(detail.title)
                .font(.title2.weight(.semibold))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if detail.watchStatus != .unwatched, detail.progressFraction != nil,
               !(model.player.isActive && model.playingVideoID == detail.id),
               let fraction = detail.progressFraction {
                ProgressView(value: fraction)
            }
            Text(progressText(detail))
                .font(.callout)
                .foregroundStyle(.secondary)

            actions(detail)

            if !detail.hasInfoJSON {
                Text("No .info.json beside this file. Channel, date, duration, and description are read from the file header. yt-dlp writes a richer sidecar with --write-info-json.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            facts(detail)

            let capsules = detail.tagCapsules(in: model.collections)
            if !capsules.isEmpty {
                TagRow(capsules: capsules) { tag in
                    model.openCollection(tag)
                    // On a phone this page covers the list.
                    if sizeClass == .compact { model.selectedID = nil }
                }
            }

            if !detail.videoDescription.isEmpty {
                Text("Description")
                    .font(.headline)
                Text(shownDescription(detail))
                    .textSelection(.enabled)
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let youtubeID = detail.videoID?.trimmingCharacters(in: .whitespacesAndNewlines), !youtubeID.isEmpty {
                CommentsSection(model: model, youtubeID: youtubeID)
            }

            fileFacts(detail)
        }
        .padding(20)
        .frame(maxWidth: 860, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func player(_ detail: VideoDetail) -> some View {
        if model.playingVideoID == detail.id, model.player.isActive, !model.playerExpanded {
            VStack(spacing: 8) {
                PlayerSurface(model: model)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                PlayerControls(
                    player: model.player,
                    onClose: { model.stopPlayback() },
                    onExpand: { model.playerExpanded = true }
                )
            }
        } else {
            ZStack {
                VideoThumbnail(model: model, videoID: detail.id, path: detail.thumbnailPath, width: 860)
                    .wide()
                if model.playingVideoID == detail.id, model.playerExpanded {
                    Text("Playing full screen")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func actions(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.playingVideoID != detail.id || !model.player.isActive {
                Button {
                    model.play(id: detail.id, fromStart: false)
                } label: {
                    Label(detail.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            ViewThatFits(in: .horizontal) {
                actionRow(detail)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    actionButtons(detail)
                }
            }
        }
    }

    private func actionRow(_ detail: VideoDetail) -> some View {
        HStack(spacing: 8) {
            actionButtons(detail)
        }
    }

    @ViewBuilder
    private func actionButtons(_ detail: VideoDetail) -> some View {
        if let raw = detail.webpageURL, let url = URL(string: raw) {
            Button {
                openURL(url)
            } label: {
                Label(sourceTitle(url), systemImage: "safari")
            }
            .buttonStyle(.bordered)
            ShareLink(item: url, preview: SharePreview(detail.title)) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            Button("Copy Link") {
                UIPasteboard.general.string = raw
            }
            .buttonStyle(.bordered)
        }
        Button(detail.watchStatus == .watched ? "Mark Unwatched" : "Mark Watched") {
            model.mark(ids: [detail.id], watched: detail.watchStatus != .watched)
        }
        .buttonStyle(.bordered)
        Button {
            model.setFavorite(ids: [detail.id], isFavorite: !detail.isFavorite)
        } label: {
            Label(detail.isFavorite ? "Favorited" : "Favorite", systemImage: detail.isFavorite ? "heart.fill" : "heart")
        }
        .buttonStyle(.bordered)
        // Last, because it appears while the video plays and must not move the buttons before it.
        if detail.resumePosition > 0 {
            Button("Play from Start") { model.play(id: detail.id, fromStart: true) }
                .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private func facts(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !channelLine(detail).isEmpty {
                LabeledRow(label: "Channel", value: channelLine(detail))
            }
            if !detail.uploader.isEmpty, detail.uploader != detail.channel, !detail.channel.isEmpty {
                LabeledRow(label: "Uploader", value: detail.uploader)
            }
            if let published = Format.isoDay(from: detail.uploadDate ?? "") {
                LabeledRow(label: "Published", value: published)
            }
            if let downloaded = detail.downloadedLabel {
                LabeledRow(label: "Downloaded", value: downloaded)
            }
            if detail.duration != nil {
                LabeledRow(label: "Duration", value: Format.duration(detail.duration))
            }
            LabeledRow(label: "Size", value: "\(detail.ext.uppercased()) · \(Format.bytes(detail.fileSize))")
            if let resolution = detail.resolutionLabel {
                LabeledRow(label: "Resolution", value: resolution)
            }
            if let codec = detail.codecLabel {
                LabeledRow(label: "Codec", value: codec)
            }
            if let views = detail.viewCount {
                LabeledRow(label: "Views", value: Format.decimal(views))
            }
            if !detail.playlist.isEmpty {
                LabeledRow(label: "Playlist", value: detail.playlist)
            }
            if let extractor = detail.extractor, !extractor.isEmpty {
                LabeledRow(label: "Source", value: extractor)
            }
            if let videoID = detail.videoID {
                LabeledRow(label: "Video ID", value: videoID)
            }
        }
    }

    @ViewBuilder
    private func fileFacts(_ detail: VideoDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            LabeledRow(label: "File", value: detail.filename)
            LabeledRow(label: "Modified", value: Format.fileTimestamp(detail.fileModified))
            if !detail.relativeDirectory.isEmpty {
                LabeledRow(label: "Folder", value: detail.relativeDirectory)
            }
            LabeledRow(label: "Path on server", value: detail.path)
        }
    }

    private func progressText(_ detail: VideoDetail) -> String {
        switch detail.watchStatus {
        case .unwatched:
            "Unwatched"
        case .watched:
            "Watched"
        case .inProgress:
            if let duration = detail.duration, duration > 0 {
                "In progress · \(Format.duration(detail.watchPosition)) of \(Format.duration(duration))"
            } else {
                "In progress · \(Format.duration(detail.watchPosition))"
            }
        }
    }

    private func channelLine(_ detail: VideoDetail) -> String {
        if !detail.channel.isEmpty { return detail.channel }
        return detail.uploader
    }

    private func sourceTitle(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtube") || host.contains("youtu.be") { return "YouTube" }
        return "Source"
    }

    private func shownDescription(_ detail: VideoDetail) -> String {
        let text = detail.videoDescription
        let cap = 12_000
        guard text.count > cap else { return text }
        let end = text.index(text.startIndex, offsetBy: cap)
        return String(text[..<end]) + "\n\nThe rest of the description is in the sidecar file."
    }
}

private struct LabeledRow: View {
    var label: String
    var value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
    }
}
