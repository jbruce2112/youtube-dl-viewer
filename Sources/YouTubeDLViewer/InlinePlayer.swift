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
    var fullScreen = false
    var onFullScreen: () -> Void
    @State private var scrub: Double = 0
    @State private var scrubbing = false
    @State private var hovering = false

    /// On the picture while paused, and while the pointer is over it during playback.
    private var showsControls: Bool {
        scrubbing || hovering || viewer.playbackError != nil || !viewer.player.isPlaybackRequestedActive
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VideoView(viewer.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { onFullScreen() }
                }
            VStack(alignment: .leading, spacing: 6) {
                if let playbackError = viewer.playbackError {
                    Text(playbackError)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 10)
                }
                controls
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 10)
                    .padding(.bottom, fullScreen ? 16 : 10)
            }
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls)
            .accessibilityHidden(!showsControls)
            .animation(.easeOut(duration: 0.18), value: showsControls)
        }
        .onContinuousHover { phase in
            hovering = switch phase {
            case .active: true
            default: false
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
            .help(viewer.player.isPlaybackRequestedActive ? "Pause (Space)" : "Play (Space)")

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
            .tint(.white)
            .disabled(length <= 0)

            Text(Format.duration(length > 0 ? length : nil))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 52, alignment: .leading)

            Button(action: onFullScreen) {
                Image(systemName: fullScreen
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(.borderless)
            .help(fullScreen ? "Leave full screen" : "Full screen")
            .accessibilityLabel(fullScreen ? "Leave full screen" : "Full screen")
        }
        .foregroundStyle(.white)
    }
}

/// One player for the whole time a video is open. Full screen moves this view
/// over the window. A second VideoView stays black because libVLC keeps drawing
/// into the view that was removed.
struct PlayerWindowHost: NSViewRepresentable {
    var viewer: InlineViewer
    var fullScreen: Bool
    var windowFrame: CGRect
    var onFullScreen: () -> Void

    func makeNSView(context: Context) -> PlayerWindowHostView {
        PlayerWindowHostView()
    }

    func updateNSView(_ view: PlayerWindowHostView, context: Context) {
        view.fullScreen = fullScreen
        view.slotInWindow = windowFrame
        view.install(PlayerHostRoot(
            viewer: viewer,
            fullScreen: fullScreen,
            onFullScreen: onFullScreen
        ))
    }

    static func dismantleNSView(_ nsView: PlayerWindowHostView, coordinator: ()) {
        nsView.removePlayer()
    }
}

private struct PlayerHostRoot: View {
    var viewer: InlineViewer
    var fullScreen: Bool
    var onFullScreen: () -> Void

    var body: some View {
        InlinePlayerPane(
            viewer: viewer,
            fullScreen: fullScreen,
            onFullScreen: onFullScreen
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(fullScreen ? Color.black : Color.clear)
    }
}

/// Space pauses or plays the video in this window. A text field keeps the key, so search still accepts spaces.
struct PlaybackSpaceMonitor: NSViewRepresentable {
    var model: LibraryModel

    func makeNSView(context: Context) -> PlaybackSpaceMonitorView {
        let view = PlaybackSpaceMonitorView()
        view.model = model
        return view
    }

    func updateNSView(_ view: PlaybackSpaceMonitorView, context: Context) {
        view.model = model
    }
}

final class PlaybackSpaceMonitorView: NSView {
    var model: LibraryModel?
    private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard monitor == nil, window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window else { return event }
            guard event.charactersIgnoringModifiers == " " else { return event }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags.isEmpty else { return event }
            if self.isTyping(event.window?.firstResponder) { return event }
            let isRepeat = event.isARepeat
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard self.model?.viewer.isActive == true else { return false }
                if !isRepeat {
                    self.model?.viewer.togglePaused()
                }
                return true
            }
            return consumed ? nil : event
        }
    }

    isolated deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func isTyping(_ responder: NSResponder?) -> Bool {
        responder is NSText || responder is NSTextField
    }
}

final class PlayerWindowHostView: NSView {
    private var hosting: NSHostingView<PlayerHostRoot>?
    var fullScreen = false
    var slotInWindow = CGRect.zero
    private var resizeObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        sync()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
            self.resizeObserver = nil
        }
        if let window {
            resizeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sync()
                }
            }
        }
        sync()
    }

    fileprivate func install(_ root: PlayerHostRoot) {
        if let hosting {
            hosting.rootView = root
        } else {
            let created = NSHostingView(rootView: root)
            created.translatesAutoresizingMaskIntoConstraints = true
            created.autoresizingMask = []
            created.sizingOptions = []
            hosting = created
        }
        sync()
    }

    func sync() {
        guard let hosting else { return }
        let hostWindow = window
            ?? NSApp.keyWindow
            ?? NSApp.mainWindow
            ?? NSApp.windows.first { $0.canBecomeMain }
        guard let content = hostWindow?.contentView, let frameView = content.superview else { return }
        if hosting.superview !== frameView {
            frameView.addSubview(hosting, positioned: .above, relativeTo: content)
        }
        let targetInWindow: CGRect
        if fullScreen {
            targetInWindow = content.convert(content.bounds, to: nil)
        } else {
            targetInWindow = slotInWindow
        }
        guard targetInWindow.width > 1, targetInWindow.height > 1 else {
            hosting.isHidden = true
            return
        }
        hosting.isHidden = false
        hosting.frame = frameView.convert(targetInWindow, from: nil)
    }

    func removePlayer() {
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
            self.resizeObserver = nil
        }
        hosting?.removeFromSuperview()
        hosting = nil
    }
}
