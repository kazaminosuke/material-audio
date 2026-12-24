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

import QtQuick
import Swiftify

// counts a dialog among the open ones (UiState.openDialogs) while it shows,
// and stops when it is let go while still open.
QtObject {
    id: root

    required property bool shown
    property bool counted: false

    onShownChanged: count(shown)
    Component.onCompleted: count(shown)
    Component.onDestruction: count(false)

    function count(on: bool) {
        if (on !== counted) {
            counted = on
            UiState.openDialogs += on ? 1 : -1
        }
    }
}
