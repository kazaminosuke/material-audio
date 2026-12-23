// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Lazy menu trigger helper (`qml/components/MenuLoader.qml`) and
/// `View.onMenuRequest` modifier (`contract.md` §6: 0.4 s long press or
/// secondary click opening `StyledMenu` at the pointer/finger).
private struct MenuRequestModifier: ViewModifier {
    @Environment(UiState.self) private var ui

    let entries: () -> [MenuEntry]
    @State private var frameInRoot: CGRect = .zero
    @State private var openedForCurrentPress = false
    @GestureState private var pressing = false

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
                    .updating($pressing) { value, state, _ in
                        if case .second(true, _) = value {
                            state = true
                        }
                    }
                    .onChanged { value in
                        guard !openedForCurrentPress, case .second(true, let drag) = value else { return }
                        openedForCurrentPress = true
                        let point = drag?.location ?? CGPoint(x: frameInRoot.midX, y: frameInRoot.midY)
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        ui.popup(entries(), at: CGRect(origin: point, size: .zero))
                    }
                    .onEnded { _ in
                        openedForCurrentPress = false
                    }
            )
            .onChange(of: pressing) { _, active in
                if !active { openedForCurrentPress = false }
            }
    }
}

extension View {
    /// Opens a `StyledMenu` on long press (0.4 s) at the touch point (`contract.md` §6).
    func onMenuRequest(_ entries: @escaping () -> [MenuEntry]) -> some View {
        modifier(MenuRequestModifier(entries: entries))
    }
}
