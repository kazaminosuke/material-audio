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

// The same note for a provider's silent cue and a gap inferred from timings.
// The line owns opacity, scale and the active highlight in both views.
Text {
    text: "♪"
    font.family: Appearance.fontFamily
    font.weight: Font.Bold
    Accessible.role: Accessible.StaticText
    Accessible.name: qsTr("Instrumental")
}
