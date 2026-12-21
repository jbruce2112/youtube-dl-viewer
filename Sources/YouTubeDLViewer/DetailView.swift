import AppKit
import SwiftUI
import YouTubeDLViewerCore

/// Saved height of the in-app video. The detail column stays usable underneath.
private enum PlayerChrome {
    static let heightKey = "inlinePlayerHeight"
    static let defaultHeight: Double = 360
    static let minHeight: CGFloat = 180
    static let minDetail: CGFloat = 120
    static let handleHeight: CGFloat = 14

    static func maxHeight(in available: CGFloat) -> CGFloat {
        max(minHeight, available - minDetail - handleHeight)
    }

    static func clamped(_ saved: Double, maxHeight: CGFloat) -> CGFloat {
        min(max(CGFloat(saved), minHeight), maxHeight)
    }
}

struct DetailView: View {
    var model: LibraryModel
    var onPlayerFrame: (CGRect) -> Void = { _ in }
    @AppStorage(PlayerChrome.heightKey) private var savedHeight = PlayerChrome.defaultHeight

    var body: some View {
        if model.folderURL == nil {
            welcome
        } else if model.viewer.isActive {
            // One VideoView for the whole playback. Replacing it leaves a black
            // picture: libVLC keeps drawing into the view that was removed.
            GeometryReader { geo in
                let maxHeight = PlayerChrome.maxHeight(in: geo.size.height)
                let height = PlayerChrome.clamped(savedHeight, maxHeight: maxHeight)
                let fullScreen = model.videoFullScreen
                VStack(spacing: 0) {
                    // The picture is drawn by one player view owned by the window.
                    // This slot only reserves its place in the detail column.
                    Color.clear
                        .frame(maxWidth: .infinity)
                        .frame(height: fullScreen ? nil : height)
                        .frame(maxHeight: fullScreen ? .infinity : nil)
                        .background(PlayerSlotReporter(onFrame: onPlayerFrame))
                        .allowsHitTesting(false)
                    if !fullScreen {
                        PlayerResizeHandle(height: $savedHeight, displayed: height, maxHeight: maxHeight)
                        selectionBody
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(fullScreen ? Color.black : Color.clear)
            }
        } else {
            selectionBody
        }
    }

    @ViewBuilder
    private var selectionBody: some View {
        if model.selection.count > 1 {
            multiSelect
        } else if let detail = model.detail {
            detailBody(detail)
        } else if model.selection.count == 1 {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.viewer.isActive {
            ContentUnavailableView(
                "Playing",
                systemImage: "play.rectangle",
                description: Text("Select another video to read its details. This one keeps playing.")
            )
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
                description: Text("Select a video. Double-click it to play it here.")
            )
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("A local index for a big folder")
                .font(.title3.weight(.semibold))
            Text("Finder spends a long time drawing a folder full of videos. This app lists it when you ask, saves the index on this Mac, and opens that saved list the next time.")
            Text("Search covers filenames, titles, channels, descriptions, and tags. Play shows the video in this window and resumes where you stopped. Open in External Player still sends the file to VLC or another app.")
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
            Text("Play starts the first selected video in this window.")
        } actions: {
            Button("Play") { model.playSelected() }
                .buttonStyle(.borderedProminent)
            Button("Reveal in Finder") { model.revealSelected() }
        }
    }

    private func detailBody(_ detail: VideoDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.viewer.isActive, let thumbnail = model.thumbnail {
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

                if showsSavedProgress(detail), let fraction = detail.progressFraction {
                    ProgressView(value: fraction)
                        .help(progressText(detail))
                }
                Text(progressText(detail))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                actionRow(detail)

                if !detail.hasInfoJSON {
                    Text("No .info.json beside this file. Channel, date, duration, and description are read from the file header. yt-dlp writes a richer sidecar with --write-info-json.")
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.playSelected()
                } label: {
                    Label(detail.resumePosition > 0 ? "Resume" : "Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)

                if detail.resumePosition > 0 {
                    Button("Play from Start") { model.playSelected(fromStart: true) }
                }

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
                }
            }
            HStack(spacing: 8) {
                if detail.watchStatus == .watched {
                    Button("Mark as Unwatched") { model.mark([detail.id], watched: false) }
                } else {
                    Button("Mark as Watched") { model.mark([detail.id], watched: true) }
                }
                Button {
                    model.setFavorite([detail.id], isFavorite: !detail.isFavorite)
                } label: {
                    Label(detail.isFavorite ? "Favorited" : "Favorite", systemImage: detail.isFavorite ? "heart.fill" : "heart")
                }
                if let raw = detail.webpageURL {
                    Button("Copy Link") { model.copy(raw) }
                }
            }
        }
    }

    /// The player scrubber already shows position while this video is on screen.
    private func showsSavedProgress(_ detail: VideoDetail) -> Bool {
        guard detail.watchStatus != .unwatched, detail.progressFraction != nil else { return false }
        return !(model.viewer.isActive && model.viewer.path == detail.path)
    }

    private func progressText(_ detail: VideoDetail) -> String {
        switch detail.watchStatus {
        case .unwatched:
            return "Unwatched"
        case .watched:
            return "Watched"
        case .inProgress:
            if let duration = detail.duration, duration > 0 {
                return "In progress · \(Format.duration(detail.watchPosition)) of \(Format.duration(duration))"
            }
            return "In progress · \(Format.duration(detail.watchPosition))"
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

private struct PlayerResizeHandle: View {
    @Binding var height: Double
    var displayed: CGFloat
    var maxHeight: CGFloat
    @State private var dragOrigin: CGFloat?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
            Capsule()
                .fill(Color.secondary.opacity(0.55))
                .frame(width: 36, height: 4)
        }
        .frame(height: PlayerChrome.handleHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .pointerStyle(.rowResize)
        .help("Drag to resize the video. Double-click to reset.")
        .accessibilityLabel("Resize video")
        .accessibilityValue("\(Int(displayed.rounded())) points")
        .accessibilityAdjustableAction { direction in
            let step = 40.0
            switch direction {
            case .increment:
                height = min(height + step, Double(maxHeight))
            case .decrement:
                height = max(height - step, Double(PlayerChrome.minHeight))
            @unknown default:
                break
            }
        }
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragOrigin == nil {
                        dragOrigin = displayed
                    }
                    let proposed = (dragOrigin ?? displayed) + value.translation.height
                    height = Double(min(max(proposed, PlayerChrome.minHeight), maxHeight))
                }
                .onEnded { _ in
                    dragOrigin = nil
                }
        )
        .onTapGesture(count: 2) {
            height = PlayerChrome.defaultHeight
        }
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

/// Reports the player slot in window coordinates so one video view can sit on it.
private struct PlayerSlotReporter: NSViewRepresentable {
    var onFrame: (CGRect) -> Void

    func makeNSView(context: Context) -> PlayerSlotReporterView {
        PlayerSlotReporterView()
    }

    func updateNSView(_ view: PlayerSlotReporterView, context: Context) {
        view.onFrame = onFrame
        view.publish()
    }
}

private final class PlayerSlotReporterView: NSView {
    var onFrame: (CGRect) -> Void = { _ in }
    private var last = CGRect.null

    override func layout() {
        super.layout()
        publish()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        publish()
    }

    func publish() {
        guard window != nil else { return }
        let rect = convert(bounds, to: nil)
        guard rect.width > 1, rect.height > 1 else { return }
        guard !nearly(last, rect) else { return }
        last = rect
        let callback = onFrame
        DispatchQueue.main.async {
            callback(rect)
        }
    }

    private func nearly(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 0.5
            && abs(lhs.minY - rhs.minY) < 0.5
            && abs(lhs.width - rhs.width) < 0.5
            && abs(lhs.height - rhs.height) < 0.5
    }
}
