import Foundation
import Observation
import SwiftVLC
import YouTubeDLViewerCore

/// libVLC playback of a video the index server streams. Watch position is sampled from this player and stored by video id.
@MainActor
@Observable
final class LibraryPlayer {
    /// videotoolbox takes H.264, HEVC, AV1 and VP9 in hardware. dav1d plays AV1 in software where the device has no
    /// hardware for it, and avcodec takes the rest. avcodec can't decode AV1, so dav1d has to stay ahead of it.
    /// AV1 and VP9 in hardware need our SwiftVLC fork. Its libVLC has VLC's newer AV1 support, and a fix for VP9 files
    /// that don't state their profile.
    private static let engine: VLCInstance = {
        let arguments = VLCInstance.defaultArguments + [
            "--codec=videotoolbox,dav1d,avcodec",
            // A late read would otherwise slow the picture down to match the clock.
            "--clock-synchro=0",
        ]
        return (try? VLCInstance(
            arguments: arguments,
            applicationName: "YouTube DL Viewer",
            httpUserAgent: "YouTubeDLViewer"
        )) ?? .shared
    }()

    let player: Player
    let stage: VideoStage
    private(set) var videoID: Int64?
    /// The file's path in the index. The stream's address does not say what kind of file it is.
    private(set) var path: String?
    /// True from Play until the picture is at the right place. The thumbnail covers the start of the file until then.
    private(set) var isPreparing = false
    var onSample: ((Int64, WatchProgress) async -> Void)?
    /// Asks for the same video again from this position, after its stream broke off.
    var onContinue: ((Int64, TimeInterval) -> Void)?
    var onPlaybackError: ((String) -> Void)?
    var playbackError: String?

    /// How long a resume may take before the video shows wherever it is.
    private static let resumeLimit: TimeInterval = 10

    private var pendingURL: URL?
    private var generation = 0
    private var pendingResume: TimeInterval?
    private var resumeDeadline = Date.distantFuture
    /// Where the skips so far lead, until the player gets there.
    private var skipTarget: TimeInterval?
    private var skipTask: Task<Void, Never>?
    private var markedEnded = false
    /// True once the video played to its end and the server has it as watched.
    private(set) var hasFinished = false
    private var reportedFailure = false
    /// The last place that was playing. The player's own clock can go back to zero once it stops.
    private var lastPosition: TimeInterval = 0
    private var lastLength: TimeInterval?
    /// True after the stream broke off before the end, such as when the server restarts.
    private var interrupted = false
    /// Readings in a row that said the player stopped without reaching the end.
    private var stoppedReadings = 0
    private var hasPlayed = false
    private var lastRecord = Date.distantPast
    private var loop: Task<Void, Never>?

    var isActive: Bool { videoID != nil }
    var hasEnded: Bool { player.didReachEnd }
    var floating: FloatingPicture { stage.floating }

    init() {
        player = Player(instance: Self.engine)
        stage = VideoStage(player: player)
        stage.onReady = { [weak self] in self?.stageReady() }
        floating.onClose = { [weak self] in self?.pause() }
    }

    /// Where the clock and slider are. A stream that broke off keeps its place, although the player itself reads zero.
    var shownPosition: TimeInterval {
        interrupted ? lastPosition : skipTarget ?? Self.seconds(player.currentTime)
    }
    var shownLength: TimeInterval? { interrupted ? lastLength : player.duration.map(Self.seconds) }

    func play(videoID: Int64, url: URL, path: String, resume: TimeInterval?) {
        capturePosition()
        loop?.cancel()
        loop = nil
        forgetSkips()
        generation += 1
        self.videoID = videoID
        self.path = path
        pendingURL = url
        pendingResume = resume.flatMap { $0 >= WatchRules.minimumProgress ? $0 : nil }
        resumeDeadline = .distantFuture
        isPreparing = true
        markedEnded = false
        hasFinished = false
        reportedFailure = false
        lastPosition = pendingResume ?? 0
        lastLength = nil
        interrupted = false
        stoppedReadings = 0
        hasPlayed = false
        playbackError = nil
        lastRecord = .distantPast
        // libVLC can drop the picture and keep only sound when it starts without a view on screen.
        if stage.isReady {
            commitPendingPlayback()
            return
        }
        let generation = generation
        Task {
            // The view reports in long before this. Without one, sound is better than nothing.
            try? await Task.sleep(for: .seconds(1))
            guard generation == self.generation else { return }
            commitPendingPlayback()
        }
    }

    private func stageReady() {
        guard pendingURL != nil else { return }
        let generation = generation
        Task {
            // Not during the layout pass that reported it.
            guard generation == self.generation else { return }
            commitPendingPlayback()
        }
    }

    private func commitPendingPlayback() {
        guard let url = pendingURL else { return }
        pendingURL = nil
        do {
            let media = try Media(url: url)
            media.addOption(NetworkPlayback.networkCachingOption)
            if let path, let demux = NetworkPlayback.httpDemuxOption(filePath: path) {
                media.addOption(demux)
            }
            try player.play(media)
            startLoop()
        } catch {
            fail()
        }
    }

    private func fail() {
        reportedFailure = true
        isPreparing = false
        let message = "This video couldn't be played."
        playbackError = message
        onPlaybackError?(message)
    }

    func stop() {
        capturePosition()
        tearDown()
    }

    /// Drops the picture without writing progress. Callers that already saved the playhead use this before closing the index.
    func tearDown() {
        loop?.cancel()
        loop = nil
        forgetSkips()
        generation += 1
        floating.stop()
        player.stop()
        videoID = nil
        path = nil
        pendingURL = nil
        pendingResume = nil
        isPreparing = false
        interrupted = false
        playbackError = nil
    }

    func checkpoint() {
        capturePosition()
    }

    func currentSample() -> (Int64, WatchProgress)? {
        // Until the resume lands, the player reads the start of the file and the saved place is still right.
        guard let videoID, pendingURL == nil, pendingResume == nil else { return nil }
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
        return (videoID, progress)
    }

    private func capturePosition() {
        guard let (playing, progress) = currentSample() else { return }
        let callback = onSample
        Task { await callback?(playing, progress) }
    }

    /// Closing the small window leaves the video where it was, ready to go on in the app.
    private func pause() {
        if player.isPlaybackRequestedActive { player.pause() }
        checkpoint()
    }

    func togglePaused() {
        // A video that broke off or did not open needs a new address.
        if interrupted || reportedFailure, let videoID {
            onContinue?(videoID, lastPosition)
            return
        }
        player.togglePlayPause()
    }

    func seek(to seconds: TimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        forgetSkips()
        if interrupted, let videoID {
            onContinue?(videoID, seconds)
            return
        }
        if pendingResume != nil {
            // The resume has not landed yet, so it goes to the new place instead.
            pendingResume = seconds
            lastPosition = seconds
            return
        }
        lastPosition = seconds
        try? player.seek(to: .seconds(seconds))
    }

    func skip(by seconds: TimeInterval) {
        guard seconds.isFinite, seconds != 0 else { return }
        let waiting = interrupted || pendingResume != nil
        var target = (waiting ? lastPosition : shownPosition) + seconds
        if target < 0 { target = 0 }
        if let length = player.duration.map(Self.seconds), length.isFinite, length > 0 {
            target = min(target, length)
        }
        jump(to: target)
    }

    /// Like `seek(to:)`, but the clock shows the new place at once instead of when the player gets there.
    func jump(to seconds: TimeInterval) {
        guard seconds.isFinite, seconds >= 0 else { return }
        if interrupted || pendingResume != nil {
            seek(to: seconds)
            return
        }
        skipTarget = seconds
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
                // Looking often while the video opens makes the resume jump right away instead of after half a second.
                let preparing = self?.isPreparing ?? false
                try? await Task.sleep(for: .milliseconds(preparing ? 50 : 500))
                guard !Task.isCancelled else { return }
                await self?.tick()
            }
        }
    }

    /// Jumps to the saved place once the player can. The picture stays covered until it gets there.
    private func resumeIfReady() async {
        guard let target = pendingResume else {
            isPreparing = false
            return
        }
        if resumeDeadline == .distantFuture { resumeDeadline = Date().addingTimeInterval(Self.resumeLimit) }
        let generation = generation
        if player.isSeekable, player.duration != nil {
            let outcome = try? await player.requestSeek(to: .seconds(target)).outcome
            guard generation == self.generation else { return }
            // A seek during the wait asked for another place, which the next pass goes to.
            if pendingResume != target { return }
            if outcome == .settled || outcome == .inaccurate {
                pendingResume = nil
                isPreparing = false
                return
            }
        }
        if Date() >= resumeDeadline {
            pendingResume = nil
            isPreparing = false
        }
    }

    private func tick() async {
        guard let videoID else { return }
        let generation = generation
        if interrupted {
            // Play in the small window starts the old address over from zero. It goes on from the saved place instead.
            if player.state == .opening || player.state == .buffering || player.state == .playing {
                player.stop()
                onContinue?(videoID, lastPosition)
            }
            return
        }
        if player.state == .playing || player.state == .paused {
            hasPlayed = true
            if isPreparing { await resumeIfReady() }
            guard generation == self.generation, !Task.isCancelled else { return }
            if !isPreparing {
                let position = Self.seconds(player.currentTime)
                if position > 0 { lastPosition = position }
                if let length = player.duration.map(Self.seconds) { lastLength = length }
            }
        }
        // The error state can come and go between two looks. A video that never started keeps its reason.
        if player.state == .error || (player.failure != nil && !hasPlayed), !reportedFailure {
            if lastPosition >= WatchRules.minimumProgress, lastLength != nil {
                reportedFailure = true
                await noteInterruption(videoID)
            } else {
                fail()
            }
        }
        if player.didReachEnd {
            guard !markedEnded else { return }
            markedEnded = true
            if WatchRules.reachedEnd(position: lastPosition, duration: lastLength) {
                await onSample?(videoID, WatchRules.markWatched())
                if generation == self.generation { hasFinished = true }
            } else {
                await noteInterruption(videoID)
            }
            return
        }
        markedEnded = false
        // When the server goes away, libVLC plays what it has buffered and then stops without an error or an end.
        // The second reading rules out the moment between two videos. `stop()` ends this loop, so it is not seen here.
        stoppedReadings = player.state == .stopped && hasPlayed ? stoppedReadings + 1 : 0
        if stoppedReadings >= 2, !interrupted {
            await noteInterruption(videoID)
        }
        guard !interrupted, stoppedReadings == 0, generation == self.generation else { return }
        guard Date().timeIntervalSince(lastRecord) >= 2 else { return }
        lastRecord = Date()
        guard let (_, progress) = currentSample() else { return }
        await onSample?(videoID, progress)
    }

    /// Playing it again needs a new address, because a restarted server does not know the old one.
    private func noteInterruption(_ videoID: Int64) async {
        interrupted = true
        forgetSkips()
        isPreparing = false
        pendingResume = nil
        playbackError = "Playback stopped before the end. Press Play to continue from here."
        guard let progress = WatchRules.record(position: lastPosition, duration: lastLength) else { return }
        await onSample?(videoID, progress)
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
