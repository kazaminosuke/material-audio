// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Playing Next in the immersive player with edge fade, manual queue bar and
/// drag reordering (qml/immersive/ImmersiveQueue.qml).
struct ImmersiveQueue: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    @State private var dragState = QueueDragState()
    @GestureState private var reordering = false

    init() {}

    private let settleDuration: Double = 0.42
    private let stepMs: Int = 30
    private let staggerDepth: Int = 12

    var body: some View {
        ZStack {
            if !app.player.hasSong && app.player.upNext.isEmpty {
                EmptyState(
                    symbol: "queue_music",
                    title: tr("Queue Empty"),
                    description: UiState.catchphrase
                )
                .padding(.top, 80)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.pageReveal(still))
            } else {
                ScrollView(.vertical) {
                    ZStack(alignment: .top) {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if app.player.hasSong || app.player.manualQueueCount > 0 {
                                VStack(spacing: 0) {
                                    if app.player.hasSong, let current = app.player.current {
                                        ImmersiveQueueRow(track: current, current: true)
                                    }

                                    ManualQueueBar()
                                }
                                // only the current song is set apart from the first row
                                .padding(.bottom, app.player.hasSong ? 0 : -10)
                            }

                            ForEach(Array(app.player.upNext.enumerated()), id: \.element.id) { index, entry in
                                let manual = app.player.isManuallyQueued(entry.id)
                                ZStack(alignment: .leading) {
                                    ImmersiveQueueRow(track: entry.track, entry: entry, current: false) {
                                        app.player.playFromQueue(entry.id)
                                    }
                                    if manual {
                                        RoundedRectangle(cornerRadius: 1.5, style: .circular)
                                            .fill(colors.primary)
                                            .frame(width: 3, height: 70 * 0.56)
                                    }
                                }
                                .opacity(dragState.fromIndex == index ? 0.55 : 1.0)
                                .accessibilityHint(manual ? tr("Added by you") : "")
                                .background(
                                    GeometryReader { rowGeo in
                                        Color.clear.preference(
                                            key: QueueRowFramePreferenceKey.self,
                                            value: [index: rowGeo.frame(in: .named("immersiveQueue"))]
                                        )
                                    }
                                )
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.22)
                                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("immersiveQueue")))
                                        .updating($reordering) { value, state, _ in
                                            if case .second(true, _) = value {
                                                state = true
                                            }
                                        }
                                        .onChanged { value in
                                            guard app.player.upNext.count > 1 else { return }
                                            guard case let .second(true, drag) = value else { return }
                                            if dragState.fromIndex < 0 {
                                                dragState.startDrag(index: index, entryID: entry.id)
                                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            }
                                            if let drag {
                                                dragState.updateDrag(
                                                    pointerY: drag.location.y,
                                                    count: app.player.upNext.count
                                                )
                                            }
                                        }
                                        .onEnded { _ in
                                            dragState.finishDrag(player: app.player)
                                        }
                                )
                                .transition(
                                    still.performance
                                        ? .identity
                                        : .asymmetric(
                                            insertion: .opacity.animation(.easeOut(duration: settleDuration).delay(
                                                Double(min(max(index, 0), staggerDepth) * stepMs) / 1000.0
                                            )),
                                            removal: .opacity.animation(.easeOut(duration: 0.18))
                                        )
                                )
                            }
                        }

                        QueueDropMarker(state: dragState, color: colors.primary)
                    }
                    .coordinateSpace(name: "immersiveQueue")
                    .padding(.top, 30)
                    .padding(.bottom, 30)
                    .padding(.horizontal, 8)
                }
                .scrollDisabled(dragState.active)
                .overscrollStretch()
                .onPreferenceChange(QueueRowFramePreferenceKey.self) { frames in
                    dragState.rowFrames = frames
                }
                .onChange(of: reordering) { _, active in
                    if !active && dragState.active {
                        dragState.finishDrag(player: app.player)
                    }
                }
                .onDisappear {
                    dragState.finishDrag(player: app.player)
                }
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.08),
                            .init(color: .black, location: 0.92),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .animation(still.performance ? nil : Motion.expressiveDefaultSpatial(settleDuration), value: app.player.upNext.map(\.id))
                .transition(.pageReveal(still))
            }
        }
        .animation(still.performance ? nil : Motion.fast, value: app.player.hasSong || !app.player.upNext.isEmpty)
    }
}
