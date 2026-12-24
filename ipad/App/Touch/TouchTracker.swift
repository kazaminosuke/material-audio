// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Where the finger is, for the ripples, and whether what it did is already
/// spoken for: a press that opened a menu or moved something must not also
/// press the button it began on.
///
/// It only watches. A `DragGesture(minimumDistance: 0)` on a button would tell
/// the same, but from iOS 18 on that gesture keeps the list under it from
/// scrolling, and the app could then be scrolled at its edges only.
@MainActor
final class TouchTracker {
    static let shared = TouchTracker()

    /// In the window, which the app fills: SwiftUI's `.global`.
    fileprivate(set) var location: CGPoint = .zero
    fileprivate(set) var start: CGPoint = .zero
    fileprivate(set) var touching = false
    private(set) var consumed = false
    private var release: Task<Void, Never>?
    /// Where `UiState.space` begins in the window.
    var root: CGPoint = .zero

    /// In `UiState.space`, for menus.
    var locationInRoot: CGPoint { CGPoint(x: location.x - root.x, y: location.y - root.y) }

    /// How far the finger is from where it went down.
    var travel: CGFloat { hypot(location.x - start.x, location.y - start.y) }

    /// The rest of this touch belongs to something else than the button under it.
    func consume() {
        consumed = true
        if !touching { releaseSoon() }
    }

    /// Runs a button's action, unless the touch was consumed, and consumes it:
    /// a button in a row that is one itself must not press both.
    func press(_ action: () -> Void) {
        guard !consumed else { return }
        consume()
        action()
    }

    fileprivate func began(at point: CGPoint) {
        release?.cancel()
        release = nil
        consumed = false
        touching = true
        start = point
        location = point
    }

    fileprivate func ended() {
        touching = false
        if consumed { releaseSoon() }
    }

    /// The button hears of the finger's end in the same turn or the next; after
    /// that a press may come without a touch, as from VoiceOver or a keyboard.
    private func releaseSoon() {
        release?.cancel()
        release = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.consumed = false
        }
    }
}

private final class TouchTrackingRecognizer: UIGestureRecognizer {
    private weak var tracked: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let touch = touches.first else { return }
        tracked = touch
        TouchTracker.shared.began(at: touch.location(in: view))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let tracked, touches.contains(tracked) else { return }
        TouchTracker.shared.location = tracked.location(in: view)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(touches) }

    private func finish(_ touches: Set<UITouch>) {
        guard let tracked, touches.contains(tracked) else { return }
        self.tracked = nil
        TouchTracker.shared.ended()
        state = .failed
    }

    override func reset() {
        super.reset()
        if tracked != nil {
            tracked = nil
            TouchTracker.shared.ended()
        }
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}

/// A view of no size of its own that puts a recognizer on the window, for as
/// long as it is in one.
class WindowRecognizerView: UIView {
    private var installed: UIGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func makeRecognizer() -> UIGestureRecognizer? { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        uninstall()
        guard let window, let recognizer = makeRecognizer() else { return }
        window.addGestureRecognizer(recognizer)
        installed = recognizer
    }

    func uninstall() {
        if let installed { installed.view?.removeGestureRecognizer(installed) }
        installed = nil
    }
}

private final class TouchTrackingView: WindowRecognizerView {
    override func makeRecognizer() -> UIGestureRecognizer? {
        let recognizer = TouchTrackingRecognizer(target: nil, action: nil)
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        return recognizer
    }
}

private struct TouchTracking: UIViewRepresentable {
    func makeUIView(context: Context) -> TouchTrackingView { TouchTrackingView() }
    func updateUIView(_ view: TouchTrackingView, context: Context) {}
    static func dismantleUIView(_ view: TouchTrackingView, coordinator: ()) { view.uninstall() }
}

extension View {
    /// Once, at the root of the window.
    func tracksTouches() -> some View { background(TouchTracking()) }
}

extension UIView {
    /// The scroll view this stands in, if it can scroll at all.
    var enclosingScrollView: UIScrollView? {
        var next = superview
        while let view = next {
            if let scroll = view as? UIScrollView { return scroll }
            next = view.superview
        }
        return nil
    }
}
