// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

enum SwipeEvent {
    case moved(CGSize)
    /// `flung` is where it would come to rest
    case ended(CGSize, flung: CGSize)
    case cancelled
}

private final class SwipeView: WindowRecognizerView, UIGestureRecognizerDelegate {
    var edges: Edge.Set = []
    var enabled: () -> Bool = { true }
    var onEvent: (SwipeEvent) -> Void = { _ in }

    override func makeRecognizer() -> UIGestureRecognizer? {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        return pan
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let by = pan.translation(in: window)
        let moved = CGSize(width: by.x, height: by.y)
        switch pan.state {
        case .began:
            TouchTracker.shared.consume()
            onEvent(.moved(moved))
        case .changed:
            onEvent(.moved(moved))
        case .ended:
            let speed = pan.velocity(in: window)
            onEvent(.ended(moved, flung: CGSize(width: by.x + speed.x * 0.15, height: by.y + speed.y * 0.15)))
        case .cancelled, .failed:
            onEvent(.cancelled)
        default: break
        }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard enabled(), bounds.contains(touch.location(in: self)) else { return false }
        // Lists scroll and sliders slide; what is swiped here is what lies beside them.
        var view = touch.view
        while let current = view {
            if let pad = current as? TouchPadView, !leaves(pad) { return false }
            if current is UIScrollView, enclosingScrollView !== current { return false }
            view = current.superview
        }
        return true
    }

    /// A slider lets a finger that moves across it go, which a swipe that way can take.
    private func leaves(_ pad: TouchPadView) -> Bool {
        guard !pad.slide.immediate || pad.enclosingScrollView != nil else { return false }
        return pad.slide.axis == .horizontal
            ? edges.isDisjoint(with: [.leading, .trailing])
            : edges.isDisjoint(with: [.top, .bottom])
    }

    /// A button under the finger is told by `TouchTracker` that this was no press.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(other.view is UIScrollView)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        // what has the finger by now, a slider or a menu, keeps it
        guard enabled(), !TouchTracker.shared.consumed, let pan = recognizer as? UIPanGestureRecognizer else { return false }
        let speed = pan.velocity(in: window)
        if abs(speed.x) > abs(speed.y) * 1.3 {
            return edges.contains(speed.x < 0 ? .leading : .trailing)
        }
        if abs(speed.y) > abs(speed.x) * 1.3 {
            return edges.contains(speed.y < 0 ? .top : .bottom)
        }
        return false
    }
}

private struct Swipe: UIViewRepresentable {
    let edges: Edge.Set
    let enabled: () -> Bool
    let onEvent: (SwipeEvent) -> Void

    func makeUIView(context: Context) -> SwipeView { SwipeView() }

    func updateUIView(_ view: SwipeView, context: Context) {
        view.edges = edges
        view.enabled = enabled
        view.onEvent = onEvent
    }

    static func dismantleUIView(_ view: SwipeView, coordinator: ()) { view.uninstall() }
}

extension View {
    /// Swipes towards `edges` that begin on this view, also on a button in it.
    /// A list or a slider in it keeps its own; what lies over it does not count,
    /// so `enabled` has to say when something does.
    func onSwipe(to edges: Edge.Set, enabled: @escaping () -> Bool = { true },
                 _ onEvent: @escaping (SwipeEvent) -> Void) -> some View {
        background(Swipe(edges: edges, enabled: enabled, onEvent: onEvent))
    }
}
