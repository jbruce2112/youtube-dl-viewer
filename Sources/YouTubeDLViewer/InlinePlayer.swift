import SwiftUI
import SwiftVLC
import YouTubeDLViewerCore

/// libVLC playback inside this window. Watch position is read from the player,
/// so it does not depend on controlling the separate VLC app.
@MainActor
@Observable
final class InlineViewer {
    /// libVLC tries an AV1 hardware decoder before the software ones. That probe opens a
    /// video output and leaves its picture pool empty, and the next decoder crashes.
    /// dav1d and aom run first, then ffmpeg. Opus is named because this ffmpeg has no
    /// Opus decoder, and YouTube audio is Opus. Nothing after that is probed.
    /// Clock synchro is off so a jump in the file's timestamps does not stall the picture.
    private static let engine: VLCInstance = {
        let arguments = VLCInstance.defaultArguments + [
            "--codec=dav1d,aom,ffmpeg,opus,none",
            "--clock-synchro=0",
        ]
        return (try? VLCInstance(
            arguments: arguments,
            applicationName: "YouTube DL Viewer",
            httpUserAgent: "YouTubeDLViewer"
        )) ?? .shared
    }()

    let player = Player(instance: InlineViewer.engine)
    private(set) var path: String?
    var onSample: ((String, WatchProgress) async -> Void)?
    /// Asks for the same video again from this position, after its stream broke off.
    var onContinue: ((String, TimeInterval) -> Void)?

    private var pendingURL: URL?
    /// True once the single video view is in a window at a real size. Playback started
    /// earlier makes libVLC drop the video decoder and keep only audio.
    private var surfaceReady = false
    private var playbackGeneration = 0
    private var pendingResume: TimeInterval?
    private var didSeek = false
    /// Where the skips so far lead, until the player gets there.
    private var skipTarget: TimeInterval?
    private var skipTask: Task<Void, Never>?
    private var markedEnded = false
    private var reportedFailure = false
    /// The last place that was playing. The player's own clock can go back to zero once it stops.
    private var lastPosition: TimeInterval = 0
    private var lastLength: TimeInterval?
    /// True after the stream broke off before the end, such as when the server restarts.
    private var interrupted = false
    /// Readings in a row that said the player stopped without reaching the end. Reset by `play`.
    private var stoppedReadings = 0
    private var hasPlayed = false
    private var lastRecord = Date.distantPast
    private var loop: Task<Void, Never>?
    var playbackError: String?

    var isActive: Bool { path != nil }

    /// Where the clock and slider are.
    var shownPosition: TimeInterval { skipTarget ?? Self.seconds(player.currentTime) }

    /// `progressPath` is the path stored for this video. The media URL can be the server stream.
    func play(url: URL, resume: TimeInterval?, progressPath: String? = nil) throws {
        capturePosition()
        forgetSkips()
        loop?.cancel()
        loop = nil
        playbackGeneration += 1
        path = progressPath ?? url.path
        pendingURL = url
        let resume = resume.flatMap { $0 >= WatchRules.minimumProgress ? $0 : nil }
        pendingResume = resume
        didSeek = resume == nil
        markedEnded = false
        reportedFailure = false
        lastPosition = resume ?? 0
        lastLength = nil
        interrupted = false
        stoppedReadings = 0
        hasPlayed = false
        playbackError = nil
        lastRecord = .distantPast
        guard surfaceReady else { return }
        do {
            try commitPendingPlayback()
        } catch {
            path = nil
            pendingURL = nil
            pendingResume = nil
            player.stop()
            throw error
        }
    }

    /// The window host calls this after the video view is on screen with a real frame.
    func noteSurfaceReady() {
        guard path != nil else { return }
        surfaceReady = true
        guard pendingURL != nil else { return }
        let generation = playbackGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.playbackGeneration == generation, self.path != nil else { return }
            do {
                try self.commitPendingPlayback()
            } catch {
                self.playbackError = "This video couldn't be played."
                self.player.stop()
            }
        }
    }

    func stop() {
        capturePosition()
        forgetSkips()
        loop?.cancel()
        loop = nil
        playbackGeneration += 1
        player.stop()
        path = nil
        pendingURL = nil
        pendingResume = nil
        surfaceReady = false
    }

    private func commitPendingPlayback() throws {
        guard let url = pendingURL else { return }
        pendingURL = nil
        let media = try Media(url: url)
        let scheme = url.scheme?.lowercased()
        if scheme == "http" || scheme == "https" {
            media.addOption(NetworkPlayback.networkCachingOption)
            if let path, let demux = NetworkPlayback.httpDemuxOption(filePath: path) {
                media.addOption(demux)
            }
        }
        try player.play(media)
        startLoop()
    }

    /// The position that `stop()` would save. Callers that must finish the write before closing the index use this.
    func currentSample() -> (String, WatchProgress)? {
        guard let path else { return nil }
        let position: TimeInterval
        let length: TimeInterval?
        if interrupted {
            position = lastPosition
            length = lastLength
        } else {
            // A finished video is already stored as watched.
            guard !player.didReachEnd else { return nil }
            // A stopped player reads zero.
            position = player.state == .stopped ? lastPosition : Self.seconds(player.currentTime)
            length = player.duration.map(Self.seconds)
        }
        guard let progress = WatchRules.record(position: position, duration: length) else { return nil }
        return (path, progress)
    }

    private func capturePosition() {
        guard let (playing, progress) = currentSample() else { return }
        let callback = onSample
        Task { await callback?(playing, progress) }
    }

    func togglePaused() {
        if interrupted, let path {
            onContinue?(path, lastPosition)
            return
        }
        player.togglePlayPause()
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        forgetSkips()
        if interrupted, let path {
            onContinue?(path, seconds)
            return
        }
        lastPosition = seconds
        guard didSeek else {
            // The resume has not happened yet, so it goes to the new place instead.
            pendingResume = seconds
            return
        }
        try? player.seek(to: .seconds(seconds))
    }

    func skip(by seconds: TimeInterval) {
        guard seconds.isFinite, seconds != 0 else { return }
        let waiting = interrupted || !didSeek
        var target = (waiting ? lastPosition : shownPosition) + seconds
        if target < 0 { target = 0 }
        if let length = player.duration.map(Self.seconds), length.isFinite, length > 0 {
            target = min(target, length)
        }
        if waiting {
            seek(to: target)
            return
        }
        skipTarget = target
        if skipTask == nil { skipTask = Task { [weak self] in await self?.goToSkipTarget() } }
    }

    /// Sends one seek at a time. The player's clock doesn't show a seek that is still on its way, and the player can drop
    /// one that waits behind another, so quick skips are added up here instead.
    private func goToSkipTarget() async {
        var timeouts = 0
        while let target = skipTarget, !Task.isCancelled {
            let outcome = try? await player.requestSeek(to: .seconds(target)).outcome
            guard !Task.isCancelled else { return }
            if skipTarget != target {
                timeouts = 0
                continue
            }
            if outcome == .timedOut, timeouts < 2 {
                timeouts += 1
                continue
            }
            skipTarget = nil
        }
        if !Task.isCancelled { skipTask = nil }
    }

    private func forgetSkips() {
        skipTask?.cancel()
        skipTask = nil
        skipTarget = nil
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
        if canSeek { hasPlayed = true }
        if canSeek, didSeek {
            let position = Self.seconds(player.currentTime)
            if position > 0 { lastPosition = position }
            if let length = player.duration.map(Self.seconds) { lastLength = length }
        }
        if player.state == .error, !reportedFailure {
            reportedFailure = true
            if lastPosition >= WatchRules.minimumProgress, lastLength != nil {
                await noteInterruption(path)
            } else {
                playbackError = "This video couldn't be played."
            }
        }
        if player.didReachEnd {
            guard !markedEnded else { return }
            markedEnded = true
            if WatchRules.reachedEnd(position: lastPosition, duration: lastLength) {
                await onSample?(path, WatchRules.markWatched())
            } else {
                await noteInterruption(path)
            }
            return
        }
        markedEnded = false
        // When the server goes away, libVLC plays what it has buffered and then stops without an error or an end.
        // The second reading rules out the moment between two videos. `stop()` ends this loop, so it is not seen here.
        stoppedReadings = player.state == .stopped && hasPlayed ? stoppedReadings + 1 : 0
        if stoppedReadings >= 2, !interrupted {
            await noteInterruption(path)
        }
        guard !interrupted, stoppedReadings == 0 else { return }
        guard Date().timeIntervalSince(lastRecord) >= 2 else { return }
        lastRecord = Date()
        let position = Self.seconds(player.currentTime)
        let length = player.duration.map(Self.seconds)
        guard let progress = WatchRules.record(position: position, duration: length) else { return }
        await onSample?(path, progress)
    }

    /// Playing it again needs a new address, because a restarted server does not know the old one.
    private func noteInterruption(_ path: String) async {
        interrupted = true
        playbackError = "Playback stopped before the end. Press Play to continue from here."
        guard let progress = WatchRules.record(position: lastPosition, duration: lastLength) else { return }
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
    var pictureInPicture = false
    var onFullScreen: () -> Void
    var onPictureInPicture: () -> Void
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
                    if pictureInPicture {
                        WindowDragArea(onDoubleClick: onPictureInPicture)
                    } else {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { onFullScreen() }
                    }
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
        .overlay(alignment: .topTrailing) {
            if pictureInPicture {
                Button(action: onPictureInPicture) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(.black.opacity(0.72), in: Circle())
                }
                .buttonStyle(.borderless)
                .padding(8)
                .help("Close picture in picture")
                .accessibilityLabel("Close picture in picture")
            }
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
        let position = viewer.shownPosition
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

            Button(action: onPictureInPicture) {
                Image(systemName: pictureInPicture ? "pip.exit" : "pip.enter")
            }
            .buttonStyle(.borderless)
            .help(pictureInPicture ? "Back in the window" : "Picture in picture")
            .accessibilityLabel(pictureInPicture ? "Back in the window" : "Picture in picture")

            if !pictureInPicture {
                Button(action: onFullScreen) {
                    Image(systemName: fullScreen
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderless)
                .help(fullScreen ? "Leave full screen" : "Full screen")
                .accessibilityLabel(fullScreen ? "Leave full screen" : "Full screen")
            }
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
    var pictureInPicture: Bool
    var windowFrame: CGRect
    var onFullScreen: () -> Void
    var onPictureInPicture: () -> Void

    func makeNSView(context: Context) -> PlayerWindowHostView {
        PlayerWindowHostView()
    }

    func updateNSView(_ view: PlayerWindowHostView, context: Context) {
        view.fullScreen = fullScreen
        view.pictureInPicture = pictureInPicture
        view.slotInWindow = windowFrame
        view.install(PlayerHostRoot(
            viewer: viewer,
            fullScreen: fullScreen,
            pictureInPicture: pictureInPicture,
            onFullScreen: onFullScreen,
            onPictureInPicture: onPictureInPicture
        ))
    }

    static func dismantleNSView(_ nsView: PlayerWindowHostView, coordinator: ()) {
        nsView.removePlayer()
    }
}

private struct PlayerHostRoot: View {
    var viewer: InlineViewer
    var fullScreen: Bool
    var pictureInPicture: Bool
    var onFullScreen: () -> Void
    var onPictureInPicture: () -> Void

    var body: some View {
        InlinePlayerPane(
            viewer: viewer,
            fullScreen: fullScreen,
            pictureInPicture: pictureInPicture,
            onFullScreen: onFullScreen,
            onPictureInPicture: onPictureInPicture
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
            let pictureWindow = event.window?.title == "Picture in Picture"
            guard event.window === self.window || pictureWindow else { return event }
            guard event.charactersIgnoringModifiers == " " else { return event }
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags.isEmpty else { return event }
            if !pictureWindow, self.isTyping(event.window?.firstResponder) { return event }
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

/// Drags the picture-in-picture window from the video. A double-click returns it to the library window.
struct WindowDragArea: NSViewRepresentable {
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> WindowDragAreaView {
        let view = WindowDragAreaView()
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ view: WindowDragAreaView, context: Context) {
        view.onDoubleClick = onDoubleClick
    }
}

final class WindowDragAreaView: NSView {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount >= 2 {
            onDoubleClick?()
            return
        }
        window?.performDrag(with: event)
    }
}

final class PlayerWindowHostView: NSView {
    private var hosting: NSHostingView<PlayerHostRoot>?
    var fullScreen = false
    var pictureInPicture = false
    var slotInWindow = CGRect.zero
    private var resizeObserver: NSObjectProtocol?
    private var panel: NSPanel?
    private var panelResizeObserver: NSObjectProtocol?
    private static let panelWidthKey = "pictureInPictureWidth"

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
        if pictureInPicture {
            placeInPanel(hosting)
            return
        }
        panel?.orderOut(nil)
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
        hosting.layoutSubtreeIfNeeded()
        let viewer = hosting.rootView.viewer
        MainActor.assumeIsolated {
            viewer.noteSurfaceReady()
        }
    }

    func removePlayer() {
        if let resizeObserver {
            NotificationCenter.default.removeObserver(resizeObserver)
            self.resizeObserver = nil
        }
        if let panelResizeObserver {
            NotificationCenter.default.removeObserver(panelResizeObserver)
            self.panelResizeObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
        hosting?.removeFromSuperview()
        hosting = nil
    }

    private func placeInPanel(_ hosting: NSHostingView<PlayerHostRoot>) {
        let panel = ensurePanel()
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        let maxSize = maximumPanelSize(on: panel.screen ?? window?.screen)
        if panel.maxSize != maxSize {
            panel.maxSize = maxSize
        }
        guard let content = panel.contentView else { return }
        if hosting.superview !== content {
            content.addSubview(hosting)
        }
        hosting.isHidden = false
        hosting.frame = content.bounds
        hosting.layoutSubtreeIfNeeded()
        let viewer = hosting.rootView.viewer
        MainActor.assumeIsolated {
            viewer.noteSurfaceReady()
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let screen = window?.screen ?? NSScreen.main
        let size = savedPanelSize(on: screen)
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(
            x: visible.maxX - size.width - 16,
            y: visible.minY + 16,
            width: size.width,
            height: size.height
        )
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.panel = panel
        panel.title = "Picture in Picture"
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // isFloatingPanel resets the level to .normal, which lets other windows cover this one.
        panel.isFloatingPanel = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.floatingWindow)) + 1)
        panel.becomesKeyOnlyIfNeeded = true
        panel.isExcludedFromWindowsMenu = true
        panel.tabbingMode = .disallowed
        panel.backgroundColor = .black
        panel.isOpaque = true
        panel.hasShadow = true
        panel.contentAspectRatio = NSSize(width: 16, height: 9)
        panel.minSize = NSSize(width: 320, height: 180)
        panel.maxSize = maximumPanelSize(on: screen)
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panelResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sync()
                self?.rememberPanelSize()
            }
        }
        return panel
    }

    /// Half the screen, which is as large as a browser picture-in-picture window gets.
    private func maximumPanelSize(on screen: NSScreen?) -> NSSize {
        let visible = screen?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        var width = floor(visible.width / 2)
        var height = floor(width * 9 / 16)
        if height > visible.height {
            height = floor(visible.height)
            width = floor(height * 16 / 9)
        }
        return NSSize(width: max(width, 320), height: max(height, 180))
    }

    private func savedPanelSize(on screen: NSScreen?) -> NSSize {
        let stored = UserDefaults.standard.double(forKey: Self.panelWidthKey)
        let limit = maximumPanelSize(on: screen).width
        let width = stored >= 320 && stored <= limit ? stored : 480
        return NSSize(width: width, height: width * 9 / 16)
    }

    private func rememberPanelSize() {
        guard let panel else { return }
        UserDefaults.standard.set(Double(panel.frame.width), forKey: Self.panelWidthKey)
    }
}
