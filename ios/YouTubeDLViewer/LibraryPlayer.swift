import Foundation
import Observation
import SwiftVLC
import YouTubeDLViewerCore

/// libVLC playback. Watch position is sampled from this player and stored by video id.
@MainActor
@Observable
final class LibraryPlayer {
    /// avcodec's VideoToolbox path. The separate videotoolbox module drops AV1 and a lot of Matroska back to software.
    private static let engine: VLCInstance = {
        let arguments = VLCInstance.defaultArguments + [
            "--codec=avcodec",
            "--avcodec-hw=videotoolbox",
            // A late read would otherwise slow the picture down to match the clock.
            "--clock-synchro=0",
        ]
        return (try? VLCInstance(
            arguments: arguments,
            applicationName: "YouTube DL Viewer",
            httpUserAgent: "YouTubeDLViewer"
        )) ?? .shared
    }()

    let player = Player(instance: LibraryPlayer.engine)
    private(set) var path: String?
    var onSample: ((String, WatchProgress) async -> Void)?
    var onPlaybackError: ((String) -> Void)?
    var playbackError: String?

    private var pendingResume: TimeInterval?
    private var didSeek = false
    private var markedEnded = false
    private var reportedFailure = false
    private var networkPlayback = false
    private var shareNeedsLogin = false
    private var lastRecord = Date.distantPast
    private var loop: Task<Void, Never>?

    var isActive: Bool { path != nil }
    var playsFromShare: Bool { networkPlayback }

    /// `progressPath` is the path stored in the index. An `smb://` address only has the path on the share, so watch progress uses `progressPath` when it is set.
    func play(
        url: URL,
        resume: TimeInterval?,
        progressPath: String? = nil,
        smbUser: String? = nil,
        smbPassword: String? = nil
    ) throws {
        capturePosition()
        loop?.cancel()
        loop = nil
        path = progressPath ?? url.path
        let resume = resume.flatMap { $0 >= WatchRules.minimumProgress ? $0 : nil }
        pendingResume = resume
        didSeek = resume == nil
        markedEnded = false
        reportedFailure = false
        networkPlayback = url.scheme?.lowercased() == "smb"
        let user = smbUser?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = smbPassword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        shareNeedsLogin = networkPlayback && user.isEmpty && password.isEmpty
        playbackError = nil
        lastRecord = .distantPast
        do {
            if networkPlayback {
                let media = try Media(url: url)
                let credentials = NetworkPlayback.credentialOptions(
                    username: smbUser ?? "",
                    password: smbPassword ?? ""
                )
                for option in credentials {
                    media.addOption(option)
                }
                media.addOption(NetworkPlayback.shareCachingOption)
                media.addOption(NetworkPlayback.sharePrefetchOption)
                try player.play(media)
            } else {
                try player.play(url: url)
            }
        } catch {
            path = nil
            pendingResume = nil
            networkPlayback = false
            shareNeedsLogin = false
            player.stop()
            throw error
        }
        startLoop()
    }

    func stop() {
        capturePosition()
        tearDown()
    }

    /// Drops the picture without writing progress. Callers that already saved the playhead use this before closing the index.
    func tearDown() {
        loop?.cancel()
        loop = nil
        player.stop()
        path = nil
        pendingResume = nil
        networkPlayback = false
        shareNeedsLogin = false
        playbackError = nil
    }

    func checkpoint() {
        capturePosition()
    }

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
            let message = networkPlayback
                ? (shareNeedsLogin
                    ? "This video couldn't be played from the share. Add the username and password in Settings."
                    : "This video couldn't be played from the share.")
                : "This video couldn't be played."
            playbackError = message
            onPlaybackError?(message)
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
