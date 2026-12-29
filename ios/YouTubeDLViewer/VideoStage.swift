import Observation
import OSLog
import SwiftUI
import SwiftVLC

/// Owns the one view libVLC draws into, and moves it between the detail screen, the mini player, and full screen.
///
/// A separate `VideoView` for each screen loses the picture. SwiftUI takes the old one apart while the next video is
/// starting, libVLC is left without a view, and it goes on with the sound only.
///
/// The view lives as long as the player. While no screen shows it, it waits behind the app's own views, so libVLC
/// always has a view that is in the window.
@MainActor
final class VideoStage {
    #if os(tvOS)
    private typealias Picture = VideoView
    #else
    private typealias Picture = PiPVideoView
    #endif

    /// SwiftVLC's view can only be made by SwiftUI, which takes it apart when this hosting view changes windows.
    /// So this stays in one place behind the app, and only the view inside moves.
    private let maker: UIHostingController<Picture>
    let floating = FloatingPicture()
    private var picture: UIView?
    private var slots: [WeakSlot] = []
    /// Called when a screen shows the picture at a real size.
    var onReady: (() -> Void)?

    init(player: Player) {
        #if os(tvOS)
        maker = UIHostingController(rootView: VideoView(player))
        #else
        let floating = self.floating
        // Leaving the app while a video plays starts picture in picture, as other video apps do.
        maker = UIHostingController(rootView: PiPVideoView(
            player,
            controller: Binding(get: { floating.controller }, set: { floating.controller = $0 }),
            startsAutomaticallyFromInline: true,
            // Otherwise SwiftVLC pauses when the phone locks. The sound goes on instead, as it does with a plain VideoView.
            managesAudioSession: false
        ))
        #endif
        maker.safeAreaRegions = []
        maker.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        maker.view.isUserInteractionEnabled = false
        maker.view.accessibilityElementsHidden = true
    }

    /// True while a screen shows the picture at a real size.
    var isReady: Bool {
        guard let picture else { return false }
        return picture.superview is VideoSlotView && picture.window != nil && !picture.bounds.isEmpty
    }

    /// The screen that appeared last gets the picture.
    fileprivate func enter(_ slot: VideoSlotView) {
        slots.removeAll { $0.view == nil || $0.view === slot }
        slots.append(WeakSlot(view: slot))
        makePicture(in: slot.window)
        show(in: slot)
    }

    /// When the screen that has the picture goes away, another one takes over, or the picture waits behind the app.
    fileprivate func leave(_ slot: VideoSlotView) {
        slots.removeAll { $0.view == nil || $0.view === slot }
        guard let picture, picture.superview === slot else { return }
        if let next = slots.last?.view {
            show(in: next)
        } else if picture !== maker.view {
            #if os(tvOS)
            // The library has a clear background on the Apple TV, so the black picture would show through it.
            maker.view.alpha = 0
            #endif
            maker.view.addSubview(picture)
        }
    }

    fileprivate func layOut(in slot: VideoSlotView) {
        guard let picture, picture.superview === slot, !slot.bounds.isEmpty else { return }
        picture.frame = slot.bounds
        picture.layoutIfNeeded()
        if isReady { onReady?() }
    }

    private func show(in slot: VideoSlotView) {
        // Adding it to the new place moves it there without a moment outside the window.
        if let picture, picture.superview !== slot { slot.addSubview(picture) }
        layOut(in: slot)
    }

    private func makePicture(in window: UIWindow?) {
        guard picture == nil, let window else { return }
        // SwiftUI only makes the view once its hosting view is in a window.
        window.insertSubview(maker.view, at: 0)
        maker.view.layoutIfNeeded()
        if let made = Self.videoView(in: maker.view) {
            picture = made
        } else {
            // A later SwiftVLC or iOS may arrange its views differently. The whole hosting view still shows the video.
            Logger(subsystem: "local.youtubedl.viewer.ios", category: "video").error("SwiftVLC's view was not found")
            picture = maker.view
        }
        picture?.isUserInteractionEnabled = false
    }

    /// The outermost view that SwiftVLC made. The views around it are SwiftUI's.
    private static func videoView(in view: UIView) -> UIView? {
        if NSStringFromClass(type(of: view)).hasPrefix("SwiftVLC.") { return view }
        return view.subviews.lazy.compactMap(videoView(in:)).first
    }

    private struct WeakSlot {
        weak var view: VideoSlotView?
    }
}

#if os(tvOS)
/// SwiftVLC has no picture in picture on the Apple TV, so there is never a small window here.
@MainActor
final class FloatingPicture {
    var onRestore: (() async -> Bool)?
    var onClose: (() -> Void)?

    func stop() {}
}
#else
/// The iPhone's own picture in picture for the video on the stage. SwiftVLC turns it off in the simulator.
@MainActor
@Observable
final class FloatingPicture {
    /// SwiftVLC hands this over once it has made the video view.
    fileprivate(set) var controller: PiPController? {
        didSet {
            guard controller !== oldValue else { return }
            follow()
        }
    }
    /// Asks the app to show the video's screen again. It answers whether it could.
    @ObservationIgnored var onRestore: (() async -> Bool)?
    /// The X on the small window was tapped.
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var events: Task<Void, Never>?

    var isPossible: Bool { controller?.isPossible ?? false }
    var isActive: Bool { controller?.isActive ?? false }

    func toggle() { controller?.toggle() }

    func stop() {
        if isActive { controller?.stop() }
    }

    private func follow() {
        events?.cancel()
        events = nil
        guard let controller else { return }
        controller.onRestoreUserInterface = { [weak self] finish in
            Task { finish(await self?.onRestore?() ?? false) }
        }
        let stream = controller.pipEventEnvelopes
        events = Task { [weak self] in
            for await envelope in stream {
                switch envelope.event {
                case .didStop where envelope.stopCause == .userClosed:
                    self?.onClose?()
                case .didStop where envelope.stopCause == .unknown
                    && UIApplication.shared.applicationState == .background:
                    // SwiftVLC can't always tell that it was the X. Without this, the sound would go on with no window.
                    // The app closing the window and a new stream taking it over have causes of their own.
                    self?.onClose?()
                case .failedToStart(let error):
                    Logger(subsystem: "local.youtubedl.viewer.ios", category: "video")
                        .error("Picture in picture did not start: \(error.localizedDescription)")
                default:
                    break
                }
            }
        }
    }
}
#endif

/// A place on a screen that shows the picture.
struct VideoSlot: UIViewRepresentable {
    var stage: VideoStage

    func makeUIView(context: Context) -> VideoSlotView { VideoSlotView(stage: stage) }
    func updateUIView(_ view: VideoSlotView, context: Context) {}
}

final class VideoSlotView: UIView {
    private let stage: VideoStage

    init(stage: VideoStage) {
        self.stage = stage
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { stage.enter(self) } else { stage.leave(self) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        stage.layOut(in: self)
    }
}
