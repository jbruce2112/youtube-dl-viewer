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
        } else if model.viewer.isActive, model.pictureInPicture {
            VStack(spacing: 0) {
                pictureInPictureBar
                selectionBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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

    private var pictureInPictureBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "pip")
            Text("Playing in a picture-in-picture window")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Back in Window") { model.leavePictureInPicture() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var selectionBody: some View {
        if let archived = model.archivedComment {
            archivedBody(archived)
        } else if model.selection.count > 1 {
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
            Text("An index for a big folder")
                .font(.title3.weight(.semibold))
            Text("Finder spends a long time drawing a folder full of videos. This app asks the index server for the catalog and opens the last saved list when that server is out of reach.")
            Text("Search covers filenames, titles, channels, descriptions, and tags. Play streams the video from the index server and resumes where you stopped.")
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

                if !tagCapsules(detail).isEmpty {
                    WrappingHStack(spacing: 6, lineSpacing: 6) {
                        ForEach(tagCapsules(detail)) { capsule in
                            if let tag = capsule.collectionTag {
                                Button {
                                    model.favoritesOnly = false
                                    model.recentOnly = false
                                    model.collectionTag = tag
                                } label: {
                                    Text(capsule.title)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("Show the \(capsule.title) collection")
                            } else {
                                Text(capsule.title)
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.fill.tertiary, in: Capsule())
                            }
                        }
                    }
                }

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

                if !detail.videoDescription.isEmpty {
                    Text("Description")
                        .font(.headline)
                    Text(detail.videoDescription)
                        .textSelection(.enabled)
                        .lineSpacing(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                commentsSection(youtubeID: detail.videoID)

                Text(detail.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(detail.path)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    LabeledRow(label: "File", value: detail.filename)
                    LabeledRow(label: "Modified", value: Format.fileTimestamp(detail.fileModified))
                    if !detail.relativeDirectory.isEmpty {
                        LabeledRow(label: "Folder", value: detail.relativeDirectory)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func archivedBody(_ entry: CommentArchiveEntry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(entry.title)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !entry.channel.isEmpty {
                    LabeledRow(label: "Channel", value: entry.channel)
                }
                Text("This file is no longer in the archive. The comments saved earlier are still here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = URL(string: entry.webpageURL), !entry.webpageURL.isEmpty {
                    Button {
                        model.openYouTube(url)
                    } label: {
                        Label(sourceButtonTitle(url), systemImage: "arrow.up.right.square")
                    }
                }
                commentsSection(youtubeID: entry.id)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func commentsSection(youtubeID: String?) -> some View {
        let id = youtubeID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !id.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Comments")
                    .font(.headline)
                if model.commentFetchCurrentID == id, !model.detailCommentsFetched {
                    Text("Fetching comments…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if model.detailCommentsFetched, model.detailComments.isEmpty {
                    Text("No comments.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if model.detailCommentsFetched {
                    ForEach(model.detailComments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(comment.author.isEmpty ? "Someone" : comment.author)
                                    .font(.callout.weight(.semibold))
                                Spacer(minLength: 8)
                                Text(commentMeta(comment))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Text(comment.text)
                                .textSelection(.enabled)
                                .lineSpacing(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Text("Comments haven't been fetched yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func commentMeta(_ comment: SavedComment) -> String {
        let likes = comment.likeCount == 1 ? "1 like" : "\(Format.decimal(Int64(comment.likeCount))) likes"
        guard let published = comment.publishedAt else { return likes }
        let day = Date(timeIntervalSince1970: published).formatted(date: .abbreviated, time: .omitted)
        return "\(likes) · \(day)"
    }

    private func actionRow(_ detail: VideoDetail) -> some View {
        WrappingHStack(spacing: 8, lineSpacing: 8) {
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

    private func tagCapsules(_ detail: VideoDetail) -> [TagCapsule] {
        var seen = Set<String>()
        var capsules: [TagCapsule] = []
        for subject in detail.subjects {
            guard seen.insert(subject.tag).inserted else { continue }
            let listed = model.collections.contains { $0.tag == subject.tag }
            capsules.append(TagCapsule(
                id: subject.tag,
                title: subject.name,
                collectionTag: listed ? subject.tag : nil
            ))
        }
        for name in detail.tags {
            let key = TopicTags.normalize(name)?.key ?? name.lowercased()
            guard seen.insert(key).inserted else { continue }
            let match = model.collections.first {
                $0.tag == key || $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            capsules.append(TagCapsule(id: "tag-\(key)", title: name, collectionTag: match?.tag))
        }
        return capsules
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

private struct TagCapsule: Identifiable {
    var id: String
    var title: String
    /// Set when this name is a collection the sidebar lists.
    var collectionTag: String?
}

/// One row of buttons that wraps when the detail column is narrow.
private struct WrappingHStack: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width ?? .greatestFiniteMagnitude
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > limit {
                usedWidth = max(usedWidth, x - spacing)
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        usedWidth = max(usedWidth, max(0, x - spacing))
        let width = proposal.width ?? usedWidth
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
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
