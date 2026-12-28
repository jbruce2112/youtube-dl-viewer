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
        model.playingTitle ?? "Playing"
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
    var onExpand: () -> Void
    @State private var scrub = Scrub()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 0) {
                transportButton("gobackward.10", "Back 10 seconds") { player.skip(by: -10) }
                transportButton(
                    player.player.isPlaybackRequestedActive ? "pause.fill" : "play.fill",
                    player.player.isPlaybackRequestedActive ? "Pause" : "Play"
                ) { player.togglePaused() }
                transportButton("goforward.10", "Forward 10 seconds") { player.skip(by: 10) }
                Spacer(minLength: 8)
                Text("\(scrub.positionLabel(player)) / \(scrub.lengthLabel(player))")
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
                transportButton("arrow.up.left.and.arrow.down.right", "Full screen", action: onExpand)
                transportButton("xmark", "Close the player", action: onClose)
            }
            PlaybackSlider(player: player, scrub: $scrub)
            if let playbackError = player.playbackError {
                Text(playbackError)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
    }

    private func transportButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // All of these and a long time have to fit across a small iPhone.
            Image(systemName: symbol)
                .frame(width: 40, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Where a finger holds the slider. The video goes there once it lets go.
struct Scrub {
    var value: TimeInterval = 0
    var isActive = false

    @MainActor
    func positionLabel(_ player: LibraryPlayer) -> String {
        Format.duration(isActive ? value : player.shownPosition)
    }

    @MainActor
    func lengthLabel(_ player: LibraryPlayer) -> String {
        let length = player.shownLength ?? 0
        return Format.duration(length > 0 ? length : nil)
    }
}

struct PlaybackSlider: View {
    var player: LibraryPlayer
    @Binding var scrub: Scrub

    var body: some View {
        let length = player.shownLength ?? 0
        let position = player.shownPosition
        Slider(
            value: Binding(
                get: { scrub.isActive ? scrub.value : position },
                set: { scrub.value = $0 }
            ),
            in: 0...max(length, 1)
        ) { editing in
            scrub.isActive = editing
            if !editing { player.seek(to: scrub.value) }
        }
        .disabled(length <= 0)
        .accessibilityLabel("Playback position")
    }
}

/// Only the video, as large as the screen allows. The controls lie over it and hide by themselves while it plays.
struct FullPlayer: View {
    var model: LibraryModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showsControls = true
    @State private var scrub = Scrub()
    /// Counts the taps on the controls. Each one starts the wait over.
    @State private var uses = 0

    private static let hideDelay: Duration = .seconds(3)

    private struct HideTimer: Equatable {
        var showsControls: Bool
        var keepsControls: Bool
        var uses: Int
    }

    private var player: LibraryPlayer { model.player }

    /// The controls don't hide by themselves while there is a reason to look at them.
    private var keepsControls: Bool {
        !player.player.isPlaybackRequestedActive || player.hasEnded || player.isPreparing || player.playbackError != nil
            || player.floating.isActive || scrub.isActive || voiceOver
    }

    var body: some View {
        ZStack {
            PlayerSurface(model: model)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { toggleControls() }
                .accessibilityElement()
                .accessibilityLabel(showsControls ? "Hide controls" : "Show controls")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { toggleControls() }
            if showsControls {
                controls
                    .transition(.opacity)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onChange(of: keepsControls) { _, keeps in
            if keeps { setControls(shown: true) }
        }
        .task(id: HideTimer(showsControls: showsControls, keepsControls: keepsControls, uses: uses)) {
            guard showsControls, !keepsControls else { return }
            try? await Task.sleep(for: Self.hideDelay)
            guard !Task.isCancelled else { return }
            setControls(shown: false)
        }
    }

    private var controls: some View {
        ZStack {
            // Keeps white controls readable on a bright picture. Taps go through it.
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            middleButtons
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // In the middle of the video, not of the part of the screen that is clear of the camera.
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topButtons
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .foregroundStyle(.white)
    }

    private var topButtons: some View {
        HStack(spacing: 12) {
            roundButton("chevron.down", "Leave full screen") { model.playerExpanded = false }
            Spacer(minLength: 0)
            if player.floating.isPossible || player.floating.isActive {
                roundButton(
                    player.floating.isActive ? "pip.exit" : "pip.enter",
                    player.floating.isActive ? "Leave picture in picture" : "Picture in picture"
                ) { player.floating.toggle() }
            }
            roundButton("xmark", "Close the player") { model.stopPlayback() }
        }
    }

    private var middleButtons: some View {
        let isPlaying = player.player.isPlaybackRequestedActive
        return HStack(spacing: 32) {
            roundButton("gobackward.10", "Back 10 seconds", size: 56) { player.skip(by: -10) }
            roundButton(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play", size: 72) {
                player.togglePaused()
            }
            roundButton("goforward.10", "Forward 10 seconds", size: 56) { player.skip(by: 10) }
        }
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let playbackError = player.playbackError {
                Text(playbackError)
                    .font(.callout)
            }
            HStack(spacing: 12) {
                Text(scrub.positionLabel(player))
                PlaybackSlider(player: player, scrub: $scrub)
                    .tint(.white)
                    // The system's own track is too dark to see on black.
                    .background { Capsule().fill(.white.opacity(0.35)).frame(height: 6) }
                Text(scrub.lengthLabel(player))
            }
            .font(.caption.monospacedDigit())
        }
    }

    private func roundButton(
        _ symbol: String, _ label: String, size: CGFloat = 44, action: @escaping () -> Void
    ) -> some View {
        Button {
            uses += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.clear.interactive(), in: .circle)
        .accessibilityLabel(label)
    }

    private func toggleControls() {
        setControls(shown: !showsControls)
    }

    private func setControls(shown: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) { showsControls = shown }
    }
}
