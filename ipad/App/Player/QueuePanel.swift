// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// Playing Next in the side panel: the current song, then what follows, with
/// total remaining time, manual queue bar, and drag reordering
/// (qml/player/QueuePanel.qml).
struct QueuePanel: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors

    @State private var dragState = QueueDragState()
    @GestureState private var reordering = false

    init() {}

    private var upNextTotalMs: Int {
        app.player.upNext.reduce(0) { $0 + max(0, $1.track.durationMs) }
    }

    private var remainingMs: Int {
        let currentLength = app.player.durationMs > 0
            ? app.player.durationMs
            : (app.player.current?.durationMs ?? 0)
        let currentLeft = app.player.hasSong ? max(0, currentLength - app.player.positionMs) : 0
        return upNextTotalMs + currentLeft
    }

    private var remainingMinutes: Int {
        Int(ceil(Double(remainingMs) / 60000.0))
    }

    private var queueSummary: String {
        guard !app.player.upNext.isEmpty else { return "" }
        var parts = [
            Format.songCount(app.player.upNext.count),
            Format.totalDuration(remainingMinutes * 60000)
        ]
        if app.player.playing && remainingMinutes > 0 {
            let end = Date().addingTimeInterval(Double(remainingMinutes) * 60.0)
            let formatter = DateFormatter()
            formatter.locale = Strings.locale
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            parts.append(tr("ends at %1", formatter.string(from: end)))
        }
        return Format.joined(parts, "  ·  ")
    }

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 0) {
                StyledText(
                    tr("Queue"),
                    size: Appearance.fontSize.normal,
                    weight: .semibold,
                    color: colors.onSurfaceVariant,
                    lines: 1
                )
                .padding(.leading, 18)
                .padding(.top, 16)
                .padding(.bottom, 10)

                ScrollView(.vertical) {
                    ZStack(alignment: .top) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            // Header: Now Playing + Up Next + ManualQueueBar
                            VStack(alignment: .leading, spacing: 8) {
                                if app.player.hasSong, let current = app.player.current {
                                    StyledText(
                                        tr("Now Playing"),
                                        size: Appearance.fontSize.smaller,
                                        weight: .bold,
                                        color: colors.onSurfaceVariant,
                                        lines: 1
                                    )
                                    .padding(.leading, 6)

                                    QueueRow(track: current, current: true)
                                }

                                if !app.player.upNext.isEmpty {
                                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                                        StyledText(
                                            tr("Up Next"),
                                            size: Appearance.fontSize.smaller,
                                            weight: .bold,
                                            color: colors.onSurfaceVariant,
                                            lines: 1
                                        )
                                        .padding(.leading, 6)
                                        .padding(.top, 8)
                                        .padding(.bottom, 2)

                                        Spacer(minLength: 12)

                                        StyledText(
                                            queueSummary,
                                            size: Appearance.fontSize.smaller,
                                            color: colors.onSurfaceVariant,
                                            lines: 1
                                        )
                                        .padding(.trailing, 6)
                                    }
                                }

                                ManualQueueBar()
                            }
                            // the PC's list has no gap between its header and the first row
                            .padding(.bottom, -2)

                            ForEach(Array(app.player.upNext.enumerated()), id: \.element.id) { index, entry in
                                let manual = app.player.isManuallyQueued(entry.id)
                                ZStack(alignment: .leading) {
                                    QueueRow(track: entry.track, entry: entry, current: false) {
                                        app.player.playFromQueue(entry.id)
                                    }
                                    if manual {
                                        RoundedRectangle(cornerRadius: 1.5, style: .circular)
                                            .fill(colors.primary)
                                            .frame(width: 3, height: 54 * 0.56)
                                    }
                                }
                                .opacity(dragState.fromIndex == index ? 0.55 : 1.0)
                                .accessibilityHint(manual ? tr("Added by you") : "")
                                .background(
                                    GeometryReader { rowGeo in
                                        Color.clear.preference(
                                            key: QueueRowFramePreferenceKey.self,
                                            value: [index: rowGeo.frame(in: .named("queueList"))]
                                        )
                                    }
                                )
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.22)
                                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("queueList")))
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
                            }
                        }

                        QueueDropMarker(state: dragState, color: colors.primary)
                    }
                    .coordinateSpace(name: "queueList")
                    .padding(.horizontal, 12)
                    .padding(.bottom, 20)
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
            }

            if app.player.upNext.isEmpty {
                EmptyState(
                    symbol: "queue_music",
                    title: tr("Queue Empty"),
                    description: UiState.catchphrase
                )
                .padding(.horizontal, 16)
                .offset(y: 40)
            }
        }
    }
}
