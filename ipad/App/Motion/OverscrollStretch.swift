// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Material overscroll (`qml/motion/OverscrollStretch.qml`): pulled past its
/// end, a list keeps its place and stretches from that edge. The scroll view
/// goes on with its own bounce, which tells how far it is pulled and lets go of
/// it on its own time; what it shows is only drawn elsewhere.
enum OverscrollStretch {
    static let most: CGFloat = 0.07

    /// How far the finger has gone past the end, of a bounce that has come
    /// `shown` points: a scroll view lets its content follow less and less.
    static func pull(shown: CGFloat, extent: CGFloat) -> CGFloat {
        guard shown > 0, extent > 0 else { return 0 }
        let share = min(shown / extent, 0.95)
        return extent / 0.55 * (1 / (1 - share) - 1)
    }

    static func amount(pull: CGFloat) -> CGFloat {
        pull > 0 ? most * pull / (pull + 95) : 0
    }

    /// `past` is negative before the start and positive after the end. What is
    /// drawn goes back by the bounce and is stretched about the edge; a layer
    /// turns its sublayers about its own middle.
    static func transform(past: CGFloat, extent: CGFloat, horizontal: Bool) -> CATransform3D {
        guard past != 0, extent > 0 else { return CATransform3DIdentity }
        let scale = 1 + amount(pull: pull(shown: abs(past), extent: extent))
        let shift = (past < 0 ? 1 : -1) * extent / 2 * (scale - 1) + scale * past
        return CATransform3DConcat(
            CATransform3DMakeScale(horizontal ? scale : 1, horizontal ? 1 : scale, 1),
            CATransform3DMakeTranslation(horizontal ? shift : 0, horizontal ? 0 : shift, 0)
        )
    }

    @MainActor
    static func past(_ scroll: UIScrollView, horizontal: Bool) -> CGFloat {
        let inset = scroll.adjustedContentInset
        let offset = horizontal ? scroll.contentOffset.x : scroll.contentOffset.y
        let start = horizontal ? -inset.left : -inset.top
        let end = horizontal
            ? scroll.contentSize.width + inset.right - scroll.bounds.width
            : scroll.contentSize.height + inset.bottom - scroll.bounds.height
        if offset < start { return offset - start }
        return max(0, offset - max(start, end))
    }
}

final class OverscrollStretchView: InScrollView {
    var horizontal = false
    var enabled = true { didSet { if enabled != oldValue { stretch() } } }
    private var watch: NSKeyValueObservation?
    private var stretched = false

    override func join(_ scroll: UIScrollView) {
        watch = scroll.observe(\.contentOffset) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.stretch() }
        }
    }

    override func leave(_ scroll: UIScrollView) {
        watch = nil
        scroll.layer.sublayerTransform = CATransform3DIdentity
        stretched = false
    }

    private func stretch() {
        guard let scroll else { return }
        let past = enabled ? OverscrollStretch.past(scroll, horizontal: horizontal) : 0
        guard past != 0 || stretched else { return }
        stretched = past != 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scroll.layer.sublayerTransform = OverscrollStretch.transform(
            past: past, extent: horizontal ? scroll.bounds.width : scroll.bounds.height, horizontal: horizontal
        )
        CATransaction.commit()
    }
}

private struct OverscrollStretcher: UIViewRepresentable {
    @Environment(\.stillness) private var still
    let horizontal: Bool

    func makeUIView(context: Context) -> OverscrollStretchView { OverscrollStretchView() }

    func updateUIView(_ view: OverscrollStretchView, context: Context) {
        view.horizontal = horizontal
        view.enabled = !still.reduceMotion && !still.performance
    }

    static func dismantleUIView(_ view: OverscrollStretchView, coordinator: ()) { view.uninstall() }
}

extension View {
    /// On the content of a scroll view.
    func overscrollStretch(horizontal: Bool = false) -> some View {
        background(OverscrollStretcher(horizontal: horizontal))
    }
}
