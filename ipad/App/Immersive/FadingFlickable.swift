// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A scrolling panel with nothing behind it to be cut against: what runs past
/// the top or the bottom fades out smoothly (qml/immersive/FadingFlickable.qml).
struct FadingFlickable<Content: View>: View {
    @Environment(\.stillness) private var still

    var fade: CGFloat
    @ViewBuilder var content: () -> Content

    @State private var viewportHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0

    init(fade: CGFloat = 36, @ViewBuilder content: @escaping () -> Content) {
        self.fade = fade
        self.content = content
    }

    private var overflows: Bool { contentHeight > viewportHeight + 0.5 && viewportHeight > 0 }
    private var topFraction: CGFloat {
        guard overflows, !still.performance else { return 0 }
        return min(fade, max(0, scrollOffset)) / max(1, viewportHeight)
    }
    private var bottomFraction: CGFloat {
        guard overflows, !still.performance else { return 0 }
        return min(fade, max(0, contentHeight - viewportHeight - scrollOffset)) / max(1, viewportHeight)
    }

    var body: some View {
        GeometryReader { outer in
            ScrollView(.vertical) {
                content()
                    .background(
                        GeometryReader { inner in
                            Color.clear
                                .preference(
                                    key: FadingFlickableMetricsKey.self,
                                    value: FadingFlickableMetrics(
                                        offset: -inner.frame(in: .named("fadingFlickable")).minY,
                                        height: inner.size.height
                                    )
                                )
                        }
                    )
                .overscrollStretch()
            }
            .coordinateSpace(name: "fadingFlickable")
            .onPreferenceChange(FadingFlickableMetricsKey.self) { metrics in
                scrollOffset = metrics.offset
                contentHeight = metrics.height
            }
            .onAppear { viewportHeight = outer.size.height }
            .onChange(of: outer.size.height) { _, h in viewportHeight = h }
            .mask {
                if topFraction > 0.001 || bottomFraction > 0.001 {
                    let topStop = min(0.45, max(0, topFraction))
                    let bottomStop = max(0.55, min(1, 1 - bottomFraction))
                    LinearGradient(
                        stops: [
                            .init(color: topStop > 0 ? .clear : .black, location: 0),
                            .init(color: .black, location: topStop),
                            .init(color: .black, location: bottomStop),
                            .init(color: bottomFraction > 0 ? .clear : .black, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    Color.black
                }
            }
        }
    }
}

private struct FadingFlickableMetrics: Equatable {
    var offset: CGFloat = 0
    var height: CGFloat = 0
}

private struct FadingFlickableMetricsKey: PreferenceKey {
    static let defaultValue = FadingFlickableMetrics()
    static func reduce(value: inout FadingFlickableMetrics, nextValue: () -> FadingFlickableMetrics) {
        value = nextValue()
    }
}
