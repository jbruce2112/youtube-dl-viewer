import AppKit
import SwiftUI
import YouTubeDLViewerCore

struct DetailView: View {
    var model: LibraryModel

    var body: some View {
        if model.folderURL == nil {
            welcome
        } else if model.selection.count > 1 {
            multiSelect
        } else if let detail = model.detail {
            detailBody(detail)
        } else if model.selection.count == 1 {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.isScanning, model.libraryCount == 0 {
            ContentUnavailableView(
                "Scanning Archive",
                systemImage: "timer",
                description: Text("Select a video to see its metadata.")
            )
        } else {
            ContentUnavailableView(
                "No Video Selected",
                systemImage: "play.rectangle",
                description: Text("Select a video. Double-click it to play.")
            )
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("A local index for a big folder")
                .font(.title3.weight(.semibold))
            Text("Finder spends a long time drawing a folder full of videos. This app lists it when you ask, saves the index on this Mac, and opens that saved list the next time.")
            Text("Search covers filenames, titles, channels, descriptions, and tags. Play opens the file in VLC, or in whichever app you pick in Settings.")
            Text("Titles and descriptions come from the .info.json files yt-dlp writes next to each video (--write-info-json). A .description file is used when that's all you have.")
                .foregroundStyle(.secondary)
        }
        .font(.body)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var multiSelect: some View {
        ContentUnavailableView {
            Label("\(model.selection.count) Videos Selected", systemImage: "film.stack")
        } description: {
            Text("Play opens the whole selection.")
        } actions: {
            Button("Play") { model.playSelected() }
                .buttonStyle(.borderedProminent)
            Button("Reveal in Finder") { model.revealSelected() }
        }
    }

    private func detailBody(_ detail: VideoDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let thumbnail = model.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Text(detail.title)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)

                actionRow(detail)

                if !detail.hasInfoJSON {
                    Text("No .info.json beside this file. Filename search still works. yt-dlp writes titles, channels, and descriptions with --write-info-json.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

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
                    if detail.duration != nil {
                        LabeledRow(label: "Duration", value: Format.duration(detail.duration))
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

                if !detail.tags.isEmpty {
                    Text(detail.tags.joined(separator: "  ·  "))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !detail.videoDescription.isEmpty {
                    Text("Description")
                        .font(.headline)
                    Text(detail.videoDescription)
                        .textSelection(.enabled)
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    LabeledRow(label: "File", value: detail.filename)
                    LabeledRow(label: "Size", value: "\(detail.ext.uppercased()) · \(Format.bytes(detail.fileSize))")
                    LabeledRow(label: "Modified", value: Format.fileTimestamp(detail.fileModified))
                    if !detail.relativeDirectory.isEmpty {
                        LabeledRow(label: "Folder", value: detail.relativeDirectory)
                    }
                    LabeledRow(label: "Path", value: detail.path)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actionRow(_ detail: VideoDetail) -> some View {
        HStack(spacing: 8) {
            Button {
                model.playSelected()
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)

            Button {
                model.revealSelected()
            } label: {
                Label("Finder", systemImage: "folder")
            }

            if let raw = detail.webpageURL, let url = URL(string: raw) {
                Button {
                    model.openYouTube(url)
                } label: {
                    Label(sourceButtonTitle(url), systemImage: "arrow.up.right.square")
                }
                Button("Copy Link") {
                    model.copy(raw)
                }
            }
        }
    }

    private func channelLine(_ detail: VideoDetail) -> String {
        if !detail.channel.isEmpty { return detail.channel }
        return detail.uploader
    }

    private func sourceButtonTitle(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        if host.contains("youtube") || host.contains("youtu.be") {
            return "YouTube"
        }
        return "Source"
    }
}

private struct LabeledRow: View {
    var label: String
    var value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.body)
    }
}
