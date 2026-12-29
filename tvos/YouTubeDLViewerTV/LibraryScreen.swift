import SwiftUI
import YouTubeDLViewerCore

struct LibraryScreen: View {
    var model: LibraryModel

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 48, alignment: .top), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                header
                if model.presentation == .videos {
                    LazyVGrid(columns: Self.columns, spacing: 56) {
                        ForEach(model.rows) { row in
                            VideoCard(model: model, row: row)
                        }
                    }
                    .focusSection()
                } else {
                    placeholder
                        .frame(maxWidth: .infinity)
                        .padding(.top, 160)
                }
            }
        }
        // Cards grow past their edges while they have the focus.
        .scrollClipDisabled()
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.folderTitle)
                    .font(.title2.weight(.bold))
                Text(model.statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            NavigationLink {
                ServerScreen(model: model)
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
        .focusSection()
    }

    @ViewBuilder
    private var placeholder: some View {
        switch model.presentation {
        case .scanning:
            ContentUnavailableView("Scanning Archive", systemImage: "timer", description: Text(model.statusLine))
        case .serverAway:
            ContentUnavailableView(
                "Server Is Away", systemImage: "wifi.slash", description: Text("The index server isn't answering.")
            )
        default:
            ContentUnavailableView(
                "No Videos Yet",
                systemImage: "film",
                description: Text("Videos show up here once the index server finds them.")
            )
        }
    }
}

private struct VideoCard: View {
    var model: LibraryModel
    var row: VideoListRow

    var body: some View {
        Button {
            model.play(id: row.id, fromStart: false)
        } label: {
            VideoThumbnail(model: model, videoID: row.id, path: row.thumbnailPath, width: 420)
                .wide()
                .overlay { marks }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .hoverEffect(.highlight)
            Text(row.title)
                .font(.callout.weight(.semibold))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .contextMenu { actions }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(row.title)
        .accessibilityHint(subtitle)
    }

    private var subtitle: String {
        let channel = row.channel.isEmpty ? row.filename : row.channel
        return row.dateLabel.isEmpty ? channel : "\(channel) · \(row.dateLabel)"
    }

    private var marks: some View {
        VStack {
            HStack {
                if row.isFavorite {
                    Image(systemName: "heart.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.red, .white)
                }
                Spacer()
                if row.watchStatus == .watched {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
            }
            Spacer()
            HStack(spacing: 12) {
                if let fraction = row.progressFraction, row.watchStatus == .inProgress {
                    ProgressView(value: fraction)
                        .tint(.white)
                }
                Spacer(minLength: 0)
                if row.durationSort > 0 {
                    Text(row.durationLabel)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.62), in: Capsule())
                }
            }
        }
        .padding(14)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private var actions: some View {
        Button(row.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill") {
            model.play(id: row.id, fromStart: false)
        }
        if row.resumePosition > 0 {
            Button("Play from Start", systemImage: "gobackward") { model.play(id: row.id, fromStart: true) }
        }
        Button(row.watchStatus == .watched ? "Mark as Unwatched" : "Mark as Watched", systemImage: "checkmark") {
            model.mark(ids: [row.id], watched: row.watchStatus != .watched)
        }
        Button(row.isFavorite ? "Unfavorite" : "Favorite", systemImage: row.isFavorite ? "heart.slash" : "heart") {
            model.setFavorite(ids: [row.id], isFavorite: !row.isFavorite)
        }
    }
}
