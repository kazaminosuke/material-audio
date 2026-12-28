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

// The mark of an intro, interlude or outro, for a provider's silent cue and a
// gap inferred from timings alike: a ♪, or by choice in the settings three
// dots. The dots fill one after the other with a subtle breathing pulse while
// active, and stand still when inactive or with reduced motion.
Item {
    id: root

    property int startTimeMs: 0
    property int endTimeMs: 0
    property bool active: false
    property bool suspended: false
    property bool inViewport: true
    property real textSize: 22
    property color color: Appearance.colors.onSurface

    readonly property bool dots: Settings.lyricsRestDots
    readonly property int dotCount: 3
    readonly property real dotSize: Math.max(6, Math.round(textSize * 0.34))
    readonly property real dotSpacing: Math.max(4, Math.round(dotSize * 0.75))
    readonly property bool animated: dots && active && Player.lyricsSynchronized && !suspended
                                     && !Appearance.reduceMotion && !Appearance.performanceMode
    readonly property real staticPlayhead: animated && !clock.running
                                           ? Player.livePositionMs - Player.lyricsOffsetMs : 0
    property real sampledPlayhead: 0
    readonly property real playhead: animated ? (clock.running ? sampledPlayhead : staticPlayhead) : 0
    readonly property real durationMs: Math.max(1, endTimeMs - startTimeMs)
    readonly property real elapsedMs: playhead - startTimeMs
    readonly property real remainingMs: endTimeMs - playhead
    readonly property real progress: Math.max(0, Math.min(1, elapsedMs / durationMs))
    readonly property real exitFactor: {
        if (!animated || durationMs <= 900 || remainingMs >= 450) return 1
        const t = Math.max(0, Math.min(1, remainingMs / 450))
        return t * t * (3 - 2 * t)
    }

    implicitWidth: dots ? dotsRow.implicitWidth : note.implicitWidth
    implicitHeight: dots ? Math.max(dotSize, Math.round(textSize * 1.15)) : note.implicitHeight

    Accessible.role: Accessible.StaticText
    Accessible.name: qsTr("Instrumental")

    function dotFill(index: int): real {
        const start = index / 3.0
        const end = (index + 1) / 3.0
        const raw = Math.max(0, Math.min(1, (progress - start) / (end - start)))
        return raw * raw * (3 - 2 * raw)
    }

    function dotRawFill(index: int): real {
        const start = index / 3.0
        const end = (index + 1) / 3.0
        return Math.max(0, Math.min(1, (progress - start) / (end - start)))
    }

    function dotOpacity(index: int): real {
        if (!animated) return active ? 0.72 : 0.55
        const base = 0.28 + 0.72 * dotFill(index)
        return base * exitFactor
    }

    function dotScale(index: int): real {
        if (!animated) return 1
        const raw = dotRawFill(index)
        const fill = dotFill(index)
        const breath = Player.playing ? 0.5 + 0.5 * Math.sin(elapsedMs * 0.0035 - index * 0.85) : 0.5
        const swell = Math.sin(Math.PI * raw)
        const base = raw <= 0 ? 0.86 + 0.04 * breath
                   : raw >= 1 ? 1.0 + 0.04 * (breath - 0.5)
                   : 0.86 + 0.14 * fill + 0.10 * swell + 0.03 * (breath - 0.5)
        return base * (0.82 + 0.18 * exitFactor)
    }

    AmbientClock {
        id: clock
        readonly property bool running: root.animated && Player.playing && root.visible && root.inViewport
        fast: true
        speed: running ? 1 : 0
        onRunningChanged: sample()
        onValueChanged: sample()
        Component.onCompleted: sample()

        function sample(): void {
            if (running) {
                root.sampledPlayhead = Player.lyricPlayheadMs()
            }
        }
    }

    component Dot: Rectangle {
        required property int dotIndex

        objectName: "lyricRestDot"
        width: root.dotSize
        height: root.dotSize
        radius: width / 2
        color: root.color
        opacity: root.dotOpacity(dotIndex)
        scale: root.dotScale(dotIndex)
    }

    // the line owns its brightness, size and the highlight
    Text {
        id: note
        objectName: "lyricRestNote"
        visible: !root.dots
        text: "♪"
        color: root.color
        font.family: Appearance.fontFamily
        font.pixelSize: root.textSize
        font.weight: Font.Bold
        Accessible.ignored: true
    }

    Loader {
        id: dotsRow
        anchors.verticalCenter: parent.verticalCenter
        active: root.dots
        sourceComponent: Row {
            spacing: root.dotSpacing

            Dot { dotIndex: 0 }
            Dot { dotIndex: 1 }
            Dot { dotIndex: 2 }
        }
    }
}
