import SwiftUI
import UIKit

/// Has the focus over the video and reports what the remote does.
///
/// SwiftUI's `onMoveCommand` can't tell a click on the edge of the remote from a swipe over it, so brushing the remote
/// would skip.
struct RemoteInput: UIViewRepresentable {
    enum Event {
        /// A finger is on the remote, or a key without a job was pressed.
        case touch
        case playPause
        /// -1 for back, 1 for forward.
        case skip(Int)
        /// Parts of the remote's width, and widths per second.
        case swipe(distance: Double, speed: Double)
    }

    var handle: (Event) -> Void

    func makeUIView(context: Context) -> RemoteInputView { RemoteInputView(handle: handle) }
    func updateUIView(_ view: RemoteInputView, context: Context) { view.handle = handle }
}

final class RemoteInputView: UIView {
    var handle: (RemoteInput.Event) -> Void
    private var held: Task<Void, Never>?

    init(handle: @escaping (RemoteInput.Event) -> Void) {
        self.handle = handle
        super.init(frame: .zero)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        addGestureRecognizer(pan)
        isAccessibilityElement = true
        accessibilityLabel = "Video"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var canBecomeFocused: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { letGo() }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var others = presses
        for press in presses {
            switch press.type {
            case .select, .playPause: handle(.playPause)
            case .leftArrow: hold(-1)
            case .rightArrow: hold(1)
            case .upArrow, .downArrow: handle(.touch)
            default: continue
            }
            others.remove(press)
        }
        // Back belongs to the screen.
        if !others.isEmpty { super.pressesBegan(others, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = release(presses)
        if !others.isEmpty { super.pressesEnded(others, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let others = release(presses)
        if !others.isEmpty { super.pressesCancelled(others, with: event) }
    }

    /// The presses that this view did not handle.
    private func release(_ presses: Set<UIPress>) -> Set<UIPress> {
        if presses.contains(where: { $0.type == .leftArrow || $0.type == .rightArrow }) { letGo() }
        return presses.filter {
            switch $0.type {
            case .select, .playPause, .leftArrow, .rightArrow, .upArrow, .downArrow: false
            default: true
            }
        }
    }

    private func hold(_ direction: Int) {
        letGo()
        handle(.skip(direction))
        held = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            while !Task.isCancelled {
                self?.handle(.skip(direction))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private func letGo() {
        held?.cancel()
        held = nil
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        guard bounds.width > 0 else { return }
        switch pan.state {
        case .began:
            handle(.touch)
        case .changed:
            let move = pan.translation(in: self), velocity = pan.velocity(in: self)
            pan.setTranslation(.zero, in: self)
            // Up and down don't move the video.
            guard abs(velocity.x) > abs(velocity.y) else { return }
            handle(.swipe(distance: move.x / bounds.width, speed: abs(velocity.x) / bounds.width))
        default:
            break
        }
    }
}
