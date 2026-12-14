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

// a springy settle with a little overshoot: a press that squishes and a
// release that springs back, a card that lifts. material 3 expressive's
// fast spatial spring (stiffness 800, damping ratio 0.6) as SpringAnimation
// steps it: about 10% past and settled in some 220 ms. SpringAnimation adds
// `spring` times the distance to the velocity and takes `damping` of it off
// every 16 ms; the pair was fitted to the spring's own curve by stepping it
// the same way. reduced motion keeps the answer and drops the overshoot.
SpringAnimation {
    spring: 7.9
    damping: Appearance.reduceMotion ? 0.55 : 0.38
    epsilon: 0.002
}
