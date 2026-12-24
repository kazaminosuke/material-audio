// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Tracks an in-progress queue row reorder drag using live entry IDs so queue
/// mutations during a drag never mis-target a shifted index
/// (qml/player/QueueDropMarker.qml).
@MainActor
@Observable
final class QueueDragState {
    var fromIndex: Int = -1
    var fromEntryID: Int? = nil
    var toSlot: Int = -1
    var markerY: CGFloat = 0
    @ObservationIgnored var rowFrames: [Int: CGRect] = [:]

    var active: Bool { fromIndex >= 0 && toSlot >= 0 }

    func startDrag(index: Int, entryID: Int) {
        fromIndex = index
        fromEntryID = entryID
        toSlot = index
        if let frame = rowFrames[index] {
            markerY = frame.minY
        }
    }

    func updateDrag(pointerY: CGFloat, count: Int) {
        guard count > 0, fromIndex >= 0 else { return }
        var target = -1
        for i in 0 ..< count {
            if let rect = rowFrames[i], pointerY >= rect.minY, pointerY <= rect.maxY {
                target = i
                break
            }
        }
        if target < 0 {
            if let first = rowFrames[0], pointerY < first.minY {
                target = 0
            } else if let last = rowFrames[count - 1], pointerY > last.maxY {
                target = count - 1
            } else {
                return
            }
        }
        guard let item = rowFrames[target] else { return }
        let pastHalf = pointerY - item.minY > item.height / 2
        toSlot = pastHalf ? target + 1 : target
        markerY = pastHalf ? item.maxY : item.minY
    }

    func row(at point: CGPoint) -> Int? {
        rowFrames.first { point.y >= $0.value.minY && point.y <= $0.value.maxY }?.key
    }

    /// A finger that rested on a row, and where it goes with it.
    func held(_ event: HoldDragEvent, player: Player) {
        switch event {
        case let .began(point):
            guard player.upNext.count > 1, let index = row(at: point), player.upNext.indices.contains(index) else { return }
            startDrag(index: index, entryID: player.upNext[index].id)
        case let .moved(point):
            updateDrag(pointerY: point.y, count: player.upNext.count)
        case .ended:
            finishDrag(player: player)
        }
    }

    func finishDrag(player: Player) {
        guard fromIndex >= 0 else { return }
        let slot = toSlot
        let movingID = fromEntryID
        fromIndex = -1
        fromEntryID = nil
        toSlot = -1
        guard let movingID,
              let source = player.upNext.firstIndex(where: { $0.id == movingID }) else { return }
        if slot >= 0 && slot != source && slot != source + 1 {
            let destination = slot > source ? slot - 1 : slot
            if player.canMoveQueued(movingID, to: destination) {
                player.moveQueued(movingID, to: destination)
            }
        }
    }
}

struct QueueRowFramePreferenceKey: PreferenceKey {
    static let defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The insertion slot marker line drawn over the queue list while dragging a
/// row (qml/player/QueueDropMarker.qml).
struct QueueDropMarker: View {
    @Environment(\.scheme) private var colors

    var state: QueueDragState
    var color: Color?

    init(state: QueueDragState, color: Color? = nil) {
        self.state = state
        self.color = color
    }

    var body: some View {
        if state.active {
            RoundedRectangle(cornerRadius: 1, style: .circular)
                .fill(color ?? colors.primary)
                .frame(height: 2)
                .offset(y: state.markerY - 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .zIndex(10)
        }
    }
}
