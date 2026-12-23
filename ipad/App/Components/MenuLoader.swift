// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Lazy menu trigger helper (`qml/components/MenuLoader.qml`) and
/// `View.onMenuRequest` modifier (`contract.md` §6: 0.4 s long press or
/// secondary click opening `StyledMenu` at the pointer/finger).
private struct MenuRequestModifier: ViewModifier {
    @Environment(UiState.self) private var ui

    let entries: () -> [MenuEntry]
    @State private var frameInRoot: CGRect = .zero
    @State private var lastTouchInRoot: CGPoint?

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { frameInRoot = proxy.frame(in: UiState.space) }
                        .onChange(of: proxy.frame(in: UiState.space)) { _, rect in frameInRoot = rect }
                }
            )
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.4)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: UiState.space))
                    .onChanged { value in
                        if case .second(true, let drag?) = value {
                            lastTouchInRoot = drag.location
                        }
                    }
                    .onEnded { value in
                        let point: CGPoint
                        if case .second(true, let drag?) = value {
                            point = drag.location
                        } else if let recorded = lastTouchInRoot {
                            point = recorded
                        } else {
                            point = CGPoint(x: frameInRoot.midX, y: frameInRoot.midY)
                        }
                        lastTouchInRoot = nil
                        ui.popup(entries(), at: CGRect(origin: point, size: .zero))
                    }
            )
    }
}

extension View {
    /// Opens a `StyledMenu` on long press (0.4 s) at the touch point (`contract.md` §6).
    func onMenuRequest(_ entries: @escaping () -> [MenuEntry]) -> some View {
        modifier(MenuRequestModifier(entries: entries))
    }
}
