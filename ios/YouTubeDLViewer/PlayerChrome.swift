import SwiftUI
import YouTubeDLViewerCore

struct BottomChrome: View {
    @Bindable var model: LibraryModel

    var body: some View {
        VStack(spacing: 0) {
            if model.isScanning {
                scanBar
            }
            if model.groupingRunning && !model.isScanning {
                groupingBar
            }
            if model.showsMiniPlayer {
                MiniPlayer(model: model)
            }
        }
        .background(.bar)
    }

    private var scanBar: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(model.statusLine)
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Stop") { model.stopScan() }
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var groupingBar: some View {
        HStack(spacing: 12) {
            ProgressView(value: Double(model.groupingCompleted), total: Double(max(model.groupingTotal, 1)))
                .frame(maxWidth: 120)
            Text(model.groupingDetail ?? "Grouping · \(model.groupingCompleted) of \(model.groupingTotal)")
                .font(.caption)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("Pause") { model.pauseGroupingSubjects() }
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct MiniPlayer: View {
    var model: LibraryModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.selectedID = model.playingVideoID
            } label: {
                HStack(spacing: 10) {
                    PlayerSurface(model: model)
                        .frame(width: 96, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(miniStatus)
                            .font(.caption)
                            .foregroundStyle(model.player.playbackError == nil ? Color.secondary : Color.red)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show the video that's playing")

            Button { model.player.togglePaused() } label: {
                Image(systemName: model.player.player.isPlaybackRequestedActive ? "pause.fill" : "play.fill")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(model.player.player.isPlaybackRequestedActive ? "Pause" : "Play")

            Button { model.stopPlayback() } label: {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close the player")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var miniStatus: String {
        if let playbackError = model.player.playbackError { return playbackError }
        return model.player.player.isPlaybackRequestedActive ? "Playing" : "Paused"
    }

    private var title: String {
        if let id = model.playingVideoID, let row = model.rows.first(where: { $0.id == id }) {
            return row.title
        }
        if let detail = model.detail, detail.id == model.playingVideoID {
            return detail.title
        }
        return "Playing"
    }
}

struct PlayerSurface: View {
    var model: LibraryModel

    var body: some View {
        VideoSlot(stage: model.player.stage)
            .background(.black)
            .overlay {
                if model.player.isPreparing, let id = model.player.videoID {
                    VideoThumbnail(model: model, videoID: id, path: model.thumbnailPath(videoID: id), width: 860)
                        .overlay { ProgressView().tint(.white) }
                        .clipped()
                }
            }
    }
}

struct PlayerControls: View {
    var player: LibraryPlayer
    var onClose: () -> Void
    var onExpand: (() -> Void)?
    @State private var scrub: Double = 0
    @State private var scrubbing = false

    var body: some View {
        let length = player.shownLength ?? 0
        let position = player.shownPosition
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                transportButton("gobackward.10", "Back 10 seconds") { player.skip(by: -10) }
                transportButton(
                    player.player.isPlaybackRequestedActive ? "pause.fill" : "play.fill",
                    player.player.isPlaybackRequestedActive ? "Pause" : "Play"
                ) { player.togglePaused() }
                transportButton("goforward.10", "Forward 10 seconds") { player.skip(by: 10) }
                Spacer(minLength: 8)
                Text("\(Format.duration(scrubbing ? scrub : position)) / \(Format.duration(length > 0 ? length : nil))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                transportButton(
                    player.floating.isActive ? "pip.exit" : "pip.enter",
                    player.floating.isActive ? "Leave picture in picture" : "Picture in picture"
                ) { player.floating.toggle() }
                    .disabled(!player.floating.isPossible && !player.floating.isActive)
                    .opacity(player.floating.isPossible || player.floating.isActive ? 1 : 0.35)
                if let onExpand {
                    transportButton("arrow.up.left.and.arrow.down.right", "Full screen", action: onExpand)
                }
                transportButton("xmark", "Close the player", action: onClose)
            }
            Slider(
                value: Binding(
                    get: { scrubbing ? scrub : position },
                    set: { scrub = $0 }
                ),
                in: 0...max(length, 1)
            ) { editing in
                scrubbing = editing
                if !editing { player.seek(to: scrub) }
            }
            .disabled(length <= 0)
            .accessibilityLabel("Playback position")
            if let playbackError = player.playbackError {
                Text(playbackError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }

    private func transportButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // Six of these and a long time have to fit across a small iPhone.
            Image(systemName: symbol)
                .frame(width: 40, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct FullPlayer: View {
    @Bindable var model: LibraryModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 12) {
                PlayerSurface(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                PlayerControls(player: model.player, onClose: { model.stopPlayback() }, onExpand: nil)
                    .padding(.horizontal, 8)
            }
            .padding(.bottom, 8)
        }
        .foregroundStyle(.white)
        .overlay(alignment: .topLeading) {
            Button {
                model.playerExpanded = false
            } label: {
                Image(systemName: "chevron.down")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Leave full screen")
            .padding(8)
        }
        .persistentSystemOverlays(.hidden)
    }
}
