// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// A view in the content of a scroll view that has something to say to it.
class InScrollView: UIView {
    private(set) weak var scroll: UIScrollView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let next = window == nil ? nil : enclosingScrollView
        guard next !== scroll else { return }
        if let scroll { leave(scroll) }
        scroll = next
        if let next { join(next) }
    }

    func uninstall() {
        if let scroll { leave(scroll) }
        scroll = nil
    }

    func join(_ scroll: UIScrollView) {}
    func leave(_ scroll: UIScrollView) {}
}

// MARK: - Hold, then drag

enum HoldDragEvent {
    case began(CGPoint)
    case moved(CGPoint)
    case ended
}

private final class HoldDragView: InScrollView, UIGestureRecognizerDelegate {
    var begins: (CGPoint) -> Bool = { _ in false }
    var onEvent: (HoldDragEvent) -> Void = { _ in }
    private lazy var hold: UILongPressGestureRecognizer = {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.24
        hold.allowableMovement = 8
        hold.delegate = self
        return hold
    }()

    var after: TimeInterval = 0.24 { didSet { hold.minimumPressDuration = after } }

    override func join(_ scroll: UIScrollView) { scroll.addGestureRecognizer(hold) }
    override func leave(_ scroll: UIScrollView) { scroll.removeGestureRecognizer(hold) }

    @objc private func held() {
        switch hold.state {
        case .began:
            TouchTracker.shared.consume()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onEvent(.began(hold.location(in: self)))
        case .changed: onEvent(.moved(hold.location(in: self)))
        case .ended, .cancelled, .failed: onEvent(.ended)
        default: break
        }
    }

    /// Not with the list's scrolling; a button under the finger is told by
    /// `TouchTracker` that this was no press.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(other.view is UIScrollView)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        let point = hold.location(in: self)
        return !TouchTracker.shared.consumed && bounds.contains(point) && begins(point)
    }
}

private struct HoldDrag: UIViewRepresentable {
    let after: TimeInterval
    let begins: (CGPoint) -> Bool
    let onEvent: (HoldDragEvent) -> Void

    func makeUIView(context: Context) -> HoldDragView { HoldDragView() }

    func updateUIView(_ view: HoldDragView, context: Context) {
        if view.after != after { view.after = after }
        view.begins = begins
        view.onEvent = onEvent
    }

    static func dismantleUIView(_ view: HoldDragView, coordinator: ()) { view.uninstall() }
}

// MARK: - The finger that scrolls

private final class ScrollDragView: InScrollView {
    var onDrag: () -> Void = {}

    override func join(_ scroll: UIScrollView) { scroll.panGestureRecognizer.addTarget(self, action: #selector(panned)) }
    override func leave(_ scroll: UIScrollView) { scroll.panGestureRecognizer.removeTarget(self, action: #selector(panned)) }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began || pan.state == .changed { onDrag() }
    }
}

private struct ScrollDrag: UIViewRepresentable {
    let onDrag: () -> Void

    func makeUIView(context: Context) -> ScrollDragView { ScrollDragView() }
    func updateUIView(_ view: ScrollDragView, context: Context) { view.onDrag = onDrag }
    static func dismantleUIView(_ view: ScrollDragView, coordinator: ()) { view.uninstall() }
}

extension View {
    /// On the content of a scroll view: a finger that rests at a point `begins`
    /// accepts takes hold of what is there, and the list stands still until it
    /// is gone. The points are in this view.
    func onHoldDrag(after: TimeInterval = 0.24, begins: @escaping (CGPoint) -> Bool = { _ in true },
                    _ onEvent: @escaping (HoldDragEvent) -> Void) -> some View {
        background(HoldDrag(after: after, begins: begins, onEvent: onEvent))
    }

    /// On something in a scroll view that is no button: held, it opens this menu.
    func menuOnHold(_ ui: UiState, _ entries: @escaping () -> [MenuEntry]) -> some View {
        onHoldDrag(after: 0.45) { event in
            if case .began = event {
                ui.popup(entries(), at: CGRect(origin: TouchTracker.shared.locationInRoot, size: .zero))
            }
        }
    }

    /// On the content of a scroll view: a finger scrolls it.
    func onScrollDrag(_ action: @escaping () -> Void) -> some View {
        background(ScrollDrag(onDrag: action))
    }
}
