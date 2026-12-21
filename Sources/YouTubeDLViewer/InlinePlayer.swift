import SwiftUI
import SwiftVLC
import YouTubeDLViewerCore

/// libVLC playback inside this window. Watch position is read from the player,
/// so it does not depend on controlling the separate VLC app.
@MainActor
@Observable
final class InlineViewer {
    let player = Player()
    private(set) var path: String?
    var onSample: ((String, WatchProgress) async -> Void)?

    private var pendingResume: TimeInterval?
    private var didSeek = false
    private var markedEnded = false
    private var reportedFailure = false
    private var lastRecord = Date.distantPast
    private var loop: Task<Void, Never>?
    var playbackError: String?

    var isActive: Bool { path != nil }

    func play(url: URL, resume: TimeInterval?) throws {
        capturePosition()
        loop?.cancel()
        loop = nil
        path = url.path
        let resume = resume.flatMap { $0 >= WatchRules.minimumProgress ? $0 : nil }
        pendingResume = resume
        didSeek = resume == nil
        markedEnded = false
        reportedFailure = false
        playbackError = nil
        lastRecord = .distantPast
        do {
            try player.play(url: url)
        } catch {
            path = nil
            pendingResume = nil
            player.stop()
            throw error
        }
        startLoop()
    }

    func stop() {
        capturePosition()
        loop?.cancel()
        loop = nil
        player.stop()
        path = nil
        pendingResume = nil
    }

    /// The position that `stop()` would save. Callers that must finish the write before closing the index use this.
    func currentSample() -> (String, WatchProgress)? {
        guard let path else { return nil }
        let position = Self.seconds(player.currentTime)
        let length = player.duration.map(Self.seconds)
        guard let progress = WatchRules.record(position: position, duration: length) else { return nil }
        return (path, progress)
    }

    private func capturePosition() {
        guard let playing = path else { return }
        let position = Self.seconds(player.currentTime)
        let length = player.duration.map(Self.seconds)
        guard let progress = WatchRules.record(position: position, duration: length) else { return }
        let callback = onSample
        Task { await callback?(playing, progress) }
    }

    func togglePaused() {
        player.togglePlayPause()
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        try? player.seek(to: .seconds(seconds))
    }

    func skip(by seconds: TimeInterval) {
        guard seconds.isFinite, seconds != 0 else { return }
        let position = Self.seconds(player.currentTime)
        guard position.isFinite else { return }
        var target = position + seconds
        if target < 0 { target = 0 }
        if let length = player.duration.map(Self.seconds), length.isFinite, length > 0 {
            target = min(target, length)
        }
        seek(to: target)
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                await self?.tick()
            }
        }
    }

    private func tick() async {
        guard let path else { return }
        let canSeek = player.state == .playing || player.state == .paused
        if !didSeek, let resume = pendingResume, canSeek {
            didSeek = true
            try? player.seek(to: .seconds(resume))
        }
        if player.state == .error, !reportedFailure {
            reportedFailure = true
            playbackError = "This video couldn't be played."
        }
        if player.didReachEnd, !markedEnded {
            markedEnded = true
            await onSample?(path, WatchRules.markWatched())
            return
        }
        guard Date().timeIntervalSince(lastRecord) >= 2 else { return }
        lastRecord = Date()
        let position = Self.seconds(player.currentTime)
        let length = player.duration.map(Self.seconds)
        guard let progress = WatchRules.record(position: position, duration: length) else { return }
        await onSample?(path, progress)
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}

struct InlinePlayerPane: View {
    var viewer: InlineViewer
    @State private var scrub: Double = 0
    @State private var scrubbing = false

    var body: some View {
        VStack(spacing: 8) {
            VideoView(viewer.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
            controls
            if let playbackError = viewer.playbackError {
                Text(playbackError)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var controls: some View {
        let length = viewer.player.duration.map(InlineViewer.seconds) ?? 0
        let position = InlineViewer.seconds(viewer.player.currentTime)
        return HStack(spacing: 10) {
            Button {
                viewer.skip(by: -10)
            } label: {
                Image(systemName: "gobackward.10")
            }
            .buttonStyle(.borderless)
            .help("Back 10 seconds")

            Button {
                viewer.togglePaused()
            } label: {
                Image(systemName: viewer.player.isPlaybackRequestedActive ? "pause.fill" : "play.fill")
            }
            .buttonStyle(.borderless)
            .help(viewer.player.isPlaybackRequestedActive ? "Pause" : "Play")

            Button {
                viewer.skip(by: 10)
            } label: {
                Image(systemName: "goforward.10")
            }
            .buttonStyle(.borderless)
            .help("Forward 10 seconds")

            Text(Format.duration(scrubbing ? scrub : position))
                .font(.caption.monospacedDigit())
                .frame(width: 52, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { scrubbing ? scrub : position },
                    set: { scrub = $0 }
                ),
                in: 0...max(length, 1)
            ) { editing in
                scrubbing = editing
                if !editing {
                    viewer.seek(to: scrub)
                }
            }
            .disabled(length <= 0)

            Text(Format.duration(length > 0 ? length : nil))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)

            Button {
                viewer.stop()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Close the player")
        }
        .padding(.horizontal, 8)
    }
}
