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

// material 3 expressive's default spatial spring (stiffness 380, damping
// ratio 0.8) as SpringAnimation steps it: a shape morphing, a group opening,
// a cover flying to its page. a touch past and settled in some 300 ms; see
// Bounce for how the numbers map. reduced motion drops the overshoot.
SpringAnimation {
    spring: 4.0
    damping: Appearance.reduceMotion ? 0.42 : 0.35
    epsilon: 0.002
}
