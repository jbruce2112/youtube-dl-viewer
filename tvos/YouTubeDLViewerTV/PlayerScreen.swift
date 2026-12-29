import SwiftUI
import YouTubeDLViewerCore

/// The video on the whole screen, worked with the remote.
///
/// Click or Play/Pause pauses. Left and right skip 10 seconds, and go on skipping while held. While the video is
/// paused, a swipe looks for another place: click goes there, and Back stays. Otherwise Back returns to the library.
/// The title and the clock show after each press or touch.
struct PlayerScreen: View {
    var model: LibraryModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showsInfo = true
    /// The place a swipe has found. Nil while nobody is looking for one.
    @State private var scrub: TimeInterval?
    /// Counts the presses and touches. Each one starts the wait over.
    @State private var uses = 0

    private static let hideDelay: Duration = .seconds(3)

    private struct HideTimer: Equatable {
        var keepsInfo: Bool
        var uses: Int
    }

    private var player: LibraryPlayer { model.player }
    private var isPlaying: Bool { player.player.isPlaybackRequestedActive }

    /// The clock stays while there is a reason to look at it.
    private var keepsInfo: Bool {
        !isPlaying || scrub != nil || player.isPreparing || player.playbackError != nil || voiceOver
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
            RemoteInput(handle: handle)
        }
        .background(.black)
        .ignoresSafeArea()
        .onExitCommand {
            if scrub != nil { scrub = nil } else { close() }
        }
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
        .task(id: HideTimer(keepsInfo: keepsInfo, uses: uses)) {
            guard !keepsInfo else { return }
            try? await Task.sleep(for: Self.hideDelay)
            guard !Task.isCancelled else { return }
            setInfo(shown: false)
        }
    }

    private func handle(_ input: RemoteInput.Event) {
        uses += 1
        setInfo(shown: true)
        switch input {
        case .touch:
            break
        case .playPause:
            if let scrub {
                self.scrub = nil
                player.jump(to: scrub)
            }
            player.togglePaused()
        case .skip(let direction):
            let seconds = TimeInterval(direction * 10)
            if let scrub {
                self.scrub = clamped(scrub + seconds)
            } else {
                player.skip(by: seconds)
            }
        case .swipe(let distance, let speed):
            // Brushing the remote while the video plays only shows the clock.
            guard !isPlaying, player.playbackError == nil, let length = player.shownLength, length > 0 else { return }
            // A quick swipe across the remote covers a third of a long video. A slow one is for finding a moment.
            let reach = max(length / 3, 60) * min(max(speed, 0.1), 1)
            scrub = clamped((scrub ?? player.shownPosition) + distance * reach)
        }
    }

    private func clamped(_ seconds: TimeInterval) -> TimeInterval {
        min(max(seconds, 0), player.shownLength ?? .infinity)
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
        let position = scrub ?? player.shownPosition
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
                    Image(systemName: scrub != nil ? "arrow.left.and.right" : isPlaying ? "play.fill" : "pause.fill")
                        .accessibilityLabel(scrub != nil ? "Looking for a place" : isPlaying ? "Playing" : "Paused")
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

    private func close() {
        // Already shown here, so it doesn't come up again over the library.
        if player.playbackError != nil { model.errorMessage = nil }
        model.stopPlayback()
    }

    private func setInfo(shown: Bool) {
        withAnimation(.easeInOut(duration: 0.25)) { showsInfo = shown }
    }
}
