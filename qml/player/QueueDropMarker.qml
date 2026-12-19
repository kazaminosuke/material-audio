/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// Both queue layouts use the same insertion slots. Keep the original song
// occurrence: the index of a reused delegate can change during the drag.
Rectangle {
    required property ListView view
    // mapToItem(view, ...) already accounts for contentY and overscroll.
    parent: view
    property int from: -1
    property song fromSong
    property int to: -1

    x: view.leftMargin
    width: view.width - view.leftMargin - view.rightMargin
    height: 2
    radius: 1
    visible: from >= 0 && to >= 0
    z: 10

    function startDrag(row: Item, index: int, moving: song) {
        from = index
        fromSong = moving
        to = index
        y = row.mapToItem(view, 0, 0).y
    }

    function finishDrag() {
        if (from < 0) return
        const slot = to
        const moving = fromSong
        // The queue can change under a drag (a song ends, one is queued):
        // the slots are measured on the rows as they are now, so the moving
        // song's row must be too, not the one it started from.
        const source = Player.upNext.indexOfInstance(moving.instanceId)
        from = -1
        to = -1
        if (source < 0) return
        // Either side of the original row is a no-op. Removing that row
        // shifts all later insertion slots back by one.
        if (slot >= 0 && slot !== source && slot !== source + 1) {
            Player.moveQueuedSongTo(moving, slot > source ? slot - 1 : slot)
        }
    }

    function updateDrag(row: Item, position: point) {
        const count = Player.upNext.count
        if (count <= 0) return
        const pointer = row.mapToItem(view.contentItem, position.x, position.y)
        let target = view.indexAt(view.contentItem.width / 2, pointer.y)
        if (target < 0) {
            const first = view.itemAtIndex(0)
            const last = view.itemAtIndex(count - 1)
            if (first && pointer.y < first.y) {
                target = 0
            } else if (last && pointer.y > last.y + last.height) {
                target = count - 1
            } else {
                // In a gap or over an unloaded row, keep the previous slot.
                return
            }
        }
        const item = view.itemAtIndex(target)
        if (!item) return
        const pastHalf = pointer.y - item.y > item.height / 2
        to = pastHalf ? target + 1 : target
        y = item.mapToItem(view, 0, pastHalf ? item.height : 0).y
    }
}
