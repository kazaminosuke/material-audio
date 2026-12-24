// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// What a finger does on a `TouchPad`; the points are in the pad.
enum TouchPadEvent {
    /// it is down or gone, for how the control looks
    case pressed(Bool, CGPoint)
    /// down and up again in one place
    case tapped(CGPoint)
    /// the control has it now, and nothing scrolls until it is gone
    case began(CGPoint)
    case moved(CGPoint)
    case ended(CGPoint)
    case cancelled
}

/// The touch area of a slider, a seek bar or a segmented control. It lies over
/// the control and takes a finger that moves along the control or rests on it.
/// One that moves across it is left to the list the control stands in.
struct TouchPad: UIViewRepresentable {
    var axis: Axis = .horizontal
    /// Outside a scroll view, takes the finger as soon as it is down.
    var immediate = false
    /// Where a finger takes hold at once in whichever way it moves, as the cap
    /// of a fader that runs the way the list scrolls.
    var grabs: (CGPoint) -> Bool = { _ in false }
    let onEvent: (TouchPadEvent) -> Void

    func makeUIView(context: Context) -> TouchPadView { TouchPadView() }

    func updateUIView(_ view: TouchPadView, context: Context) {
        view.slide.axis = axis
        view.slide.immediate = immediate
        view.slide.grabs = grabs
        view.slide.onPress = { onEvent(.pressed($0, $1)) }
        view.onEvent = onEvent
        view.isUserInteractionEnabled = context.environment.isEnabled
    }
}

final class TouchPadView: UIView, UIGestureRecognizerDelegate {
    let slide = SlideRecognizer()
    var onEvent: (TouchPadEvent) -> Void = { _ in }

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        // what lies under it says what it is
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        slide.addTarget(self, action: #selector(slid))
        slide.delegate = self
        addGestureRecognizer(slide)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func slid() {
        let point = slide.location(in: self)
        switch slide.state {
        case .began:
            TouchTracker.shared.consume()
            onEvent(.began(point))
        case .changed: onEvent(.moved(point))
        case .ended:
            if slide.tapped {
                TouchTracker.shared.press { onEvent(.tapped(point)) }
            } else {
                onEvent(.ended(point))
            }
        case .cancelled: onEvent(.cancelled)
        default: break
        }
    }

    /// Only a list's own scrolling and this exclude each other.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(other.view is UIScrollView)
    }
}

/// Recognizes a tap, a drag along its axis, or a finger that rests and then
/// moves any way it likes.
final class SlideRecognizer: UIGestureRecognizer {
    var axis = Axis.horizontal
    var immediate = false
    var grabs: (CGPoint) -> Bool = { _ in false }
    var onPress: (Bool, CGPoint) -> Void = { _, _ in }
    private(set) var tapped = false

    /// A finger that means to scroll moves on before this.
    static let rest: TimeInterval = 0.16
    private static let slop: CGFloat = 6
    private static let grabSlop: CGFloat = 3

    private var start: CGPoint = .zero
    private var finger: UITouch?
    private var resting: Timer?
    private var grabbed = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let touch = touches.first else {
            for touch in touches { ignore(touch, for: event) }
            return
        }
        for other in touches where other !== touch { ignore(other, for: event) }
        finger = touch
        tapped = false
        start = touch.location(in: view)
        grabbed = grabs(start)
        onPress(true, start)
        if immediate, view?.enclosingScrollView == nil {
            state = .began
            return
        }
        let timer = Timer(timeInterval: Self.rest, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state == .possible, self.finger != nil else { return }
                self.state = .began
            }
        }
        // `.common`, to run while something else is being tracked
        RunLoop.main.add(timer, forMode: .common)
        resting = timer
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        guard state == .possible else {
            state = .changed
            return
        }
        let now = finger.location(in: view)
        let dx = abs(now.x - start.x), dy = abs(now.y - start.y)
        let along = axis == .horizontal ? dx : dy
        let across = axis == .horizontal ? dy : dx
        if grabbed {
            if along >= Self.grabSlop, along >= across { state = .began }
        } else if axis == .horizontal || view?.enclosingScrollView == nil {
            if along >= Self.slop, along > across { state = .began }
        }
        if state == .possible, hypot(dx, dy) >= Self.slop + 2 { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        tapped = state == .possible
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        state = state == .possible ? .failed : .cancelled
    }

    override func reset() {
        super.reset()
        resting?.invalidate()
        resting = nil
        if finger != nil { onPress(false, start) }
        finger = nil
        grabbed = false
    }
}
