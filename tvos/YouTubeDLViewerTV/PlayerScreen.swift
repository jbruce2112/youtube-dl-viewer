import SwiftUI
import YouTubeDLViewerCore

/// The video on the whole screen. The remote works on the video itself: click or Play/Pause pauses, left and right
/// skip 10 seconds, and Back returns to the library. The title and the clock show after each press.
struct PlayerScreen: View {
    var model: LibraryModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var isFocused: Bool
    @State private var showsInfo = true
    /// Counts the presses. Each one starts the wait over.
    @State private var presses = 0

    private static let hideDelay: Duration = .seconds(3)

    private struct HideTimer: Equatable {
        var keepsInfo: Bool
        var presses: Int
    }

    private var player: LibraryPlayer { model.player }
    private var isPlaying: Bool { player.player.isPlaybackRequestedActive }

    /// The clock stays while there is a reason to look at it.
    private var keepsInfo: Bool {
        !isPlaying || player.isPreparing || player.playbackError != nil || voiceOver
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VideoSlot(stage: player.stage)
                .overlay { cover }
                .accessibilityHidden(true)
            if showsInfo {
                info
                    .transition(.opacity)
            }
        }
        .background(.black)
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear { isFocused = true }
        .onTapGesture { press { player.togglePaused() } }
        .onPlayPauseCommand { press { player.togglePaused() } }
        .onMoveCommand { direction in
            switch direction {
            case .left: press { player.skip(by: -10) }
            case .right: press { player.skip(by: 10) }
            default: press {}
            }
        }
        .onExitCommand { close() }
        .onChange(of: player.hasFinished) { _, finished in
            if finished { close() }
        }
        .onChange(of: keepsInfo) { _, keeps in
            if keeps { setInfo(shown: true) }
        }
        // Otherwise the screen saver starts over the video.
        .onChange(of: isPlaying, initial: true) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task(id: HideTimer(keepsInfo: keepsInfo, presses: presses)) {
            guard !keepsInfo else { return }
            try? await Task.sleep(for: Self.hideDelay)
            guard !Task.isCancelled else { return }
            setInfo(shown: false)
        }
    }

    /// The thumbnail covers the start of the file until the picture is at the right place.
    @ViewBuilder
    private var cover: some View {
        if player.isPreparing, let id = player.videoID {
            VideoThumbnail(model: model, videoID: id, path: model.thumbnailPath(videoID: id), width: 1920)
                .overlay { ProgressView().tint(.white) }
                .clipped()
        }
    }

    private var info: some View {
        let position = player.shownPosition
        let length = player.shownLength ?? 0
        return VStack(alignment: .leading, spacing: 16) {
            Text(model.playingTitle ?? "")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
            if let error = player.playbackError {
                Text(error)
                    .font(.callout)
            } else {
                HStack(spacing: 24) {
                    Image(systemName: isPlaying ? "play.fill" : "pause.fill")
                        .accessibilityLabel(isPlaying ? "Playing" : "Paused")
                    ProgressView(value: length > 0 ? min(max(position / length, 0), 1) : 0)
                        .tint(.white)
                    Text("\(Format.duration(position)) / \(Format.duration(length > 0 ? length : nil))")
                        .font(.callout.monospacedDigit())
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 90)
        .padding(.top, 140)
        .padding(.bottom, 70)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Keeps the text readable on a bright picture.
        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom))
    }

    private func press(_ action: () -> Void) {
        presses += 1
        setInfo(shown: true)
        action()
    }

    private func close() {
        // Already shown here, so it doesn't come up again over the library.
        if player.playbackError != nil { model.errorMessage = nil }
        model.stopPlayback()
    }

    private func setInfo(shown: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) { showsInfo = shown }
    }
}
