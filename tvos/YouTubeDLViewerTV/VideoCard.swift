import SwiftUI
import YouTubeDLViewerCore

/// A video in a grid or a row. Click opens its page, and Play/Pause plays it right away.
struct VideoCard: View {
    var model: LibraryModel
    var row: VideoListRow
    /// Click plays it instead, for videos someone is in the middle of.
    var playsAtOnce = false
    var open: (Route) -> Void

    var body: some View {
        Button {
            if playsAtOnce { play() } else { open(.video(row.id)) }
        } label: {
            VideoThumbnail(model: model, videoID: row.id, path: row.thumbnailPath, width: 420)
                .wide()
                .overlay { marks }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .hoverEffect(.highlight)
            Text(row.title)
                .font(.callout.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.borderless)
        .onPlayPauseCommand { play() }
        .contextMenu { actions }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(row.title)
        .accessibilityHint(subtitle)
    }

    private func play() {
        model.play(id: row.id, fromStart: false)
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
        Button(row.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill") { play() }
        if playsAtOnce {
            Button("More About This Video", systemImage: "info.circle") { open(.video(row.id)) }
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

struct VideoGrid: View {
    var model: LibraryModel
    var rows: [VideoListRow]
    var open: (Route) -> Void

    private static let across = 4
    private static let spacing: CGFloat = 48
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top), count: across)

    var body: some View {
        // The focus only moves straight down, so it would stay above the empty end of a short last row. As a section of
        // its own, that row takes the focus from anywhere above it.
        let short = rows.suffix(rows.count % Self.across)
        VStack(spacing: 56) {
            if rows.count >= Self.across {
                LazyVGrid(columns: Self.columns, spacing: 56) {
                    ForEach(rows.dropLast(short.count)) { row in
                        VideoCard(model: model, row: row, open: open)
                    }
                }
                .focusSection()
            }
            if !short.isEmpty {
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(short) { row in
                        VideoCard(model: model, row: row, open: open)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(short.count..<Self.across, id: \.self) { _ in
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: 0)
                    }
                }
                .focusSection()
            }
        }
        .focusSection()
    }
}
