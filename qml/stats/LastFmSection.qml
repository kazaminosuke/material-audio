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

// what the person's Last.fm account has heard, here, on the iPad and anywhere
// else that scrobbles to it.
Column {
    id: root

    readonly property var stats: LastFm.stats
    readonly property bool loaded: stats.period !== undefined
    readonly property list<string> periods: ["7day", "1month", "3month", "6month", "12month", "overall"]

    spacing: 16

    function figure(value: real): string {
        return Math.round(value).toLocaleString(Format.locale, "f", 0)
    }
    function plays(count: int): string {
        return count === 1 ? qsTr("%n play", "", count) : qsTr("%n plays", "", count)
    }
    function ago(at: real): string {
        const seconds = Math.max(0, Date.now() / 1000 - at)
        if (seconds < 60) return qsTr("now")
        if (seconds < 3600) return qsTr("%1m").arg(Math.floor(seconds / 60))
        if (seconds < 86400) return qsTr("%1h").arg(Math.floor(seconds / 3600))
        return qsTr("%1d").arg(Math.floor(seconds / 86400))
    }

    Component.onCompleted: LastFm.loadStats()

    // a list of the account's, ranked or by time. a row opens its page
    component Ranking: StatCard {
        id: ranking

        property var entries: []
        property bool byTime: false
        property string placeholder: "music_note"
        readonly property real most: entries.length > 0 ? entries[0].plays ?? 0 : 0

        visible: entries.length > 0

        Repeater {
            model: ranking.entries

            RankRow {
                required property int index
                required property var modelData

                width: parent.width
                visible: index < 10
                height: visible ? implicitHeight : 0
                rank: index + 1
                rankLabel: !ranking.byTime ? "" : modelData.playing ? "♪" : root.ago(modelData.at)
                name: modelData.name
                subtitle: modelData.artist
                detail: ranking.byTime ? (modelData.playing ? qsTr("Playing now") : " ") : root.plays(modelData.plays)
                share: ranking.byTime || ranking.most <= 0 ? 0 : modelData.plays / ranking.most
                circular: ranking.placeholder === "person"
                placeholderSymbol: ranking.placeholder
                onClicked: if (modelData.url.length > 0) Qt.openUrlExternally(modelData.url)
            }
        }
    }

    Row {
        width: parent.width
        spacing: 12

        ShapeIcon {
            anchors.verticalCenter: parent.verticalCenter
            size: 40
            iconSize: 22
            shape: "burst"
            symbol: "graphic_eq"
        }
        Column {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - 52

            TitleText {
                text: "Last.fm"
                font.pixelSize: Appearance.fontSize.headline
                font.weight: Font.Bold
            }
            StyledText {
                width: parent.width
                text: LastFm.userName + (root.loaded && root.stats.since > 0
                    ? " · " + qsTr("since %1").arg(new Date(root.stats.since * 1000).toLocaleDateString(Format.locale, Locale.ShortFormat)) : "")
                elide: Text.ElideRight
                color: Appearance.colors.onSurfaceVariant
            }
        }
    }

    Flow {
        width: parent.width
        spacing: 12

        SegmentedControl {
            objectName: "lastFmPeriod"
            currentIndex: root.periods.indexOf(LastFm.period)
            segments: [
                Segment { text: qsTr("7 Days") },
                Segment { text: qsTr("1 Month") },
                Segment { text: qsTr("3 Months") },
                Segment { text: qsTr("6 Months") },
                Segment { text: qsTr("1 Year") },
                Segment { text: qsTr("All Time") }
            ]
            onActivated: (index) => LastFm.period = root.periods[index]
        }
        IconButton {
            symbol: "refresh"
            tooltip: qsTr("Refresh")
            enabled: !LastFm.statsLoading
            onClicked: LastFm.loadStats(true)
        }
        LoadingSpinner {
            visible: LastFm.statsLoading
        }
    }

    StyledText {
        objectName: "lastFmStatsProblem"
        width: parent.width
        visible: LastFm.statsProblem.length > 0
        text: LastFm.statsProblem
        wrapMode: Text.Wrap
        color: Appearance.colors.error
    }

    Flow {
        id: totals
        width: parent.width
        visible: root.loaded
        spacing: 12

        readonly property int columns: width >= 900 ? 5 : width >= 560 ? 3 : 2
        readonly property real tileWidth: (width - spacing * (columns - 1)) / columns

        StatTile {
            objectName: "lastFmPeriodPlays"
            // hidden together with the recent plays by a setting on last.fm
            visible: root.loaded && root.stats.period !== "overall" && root.stats.plays !== null
            width: totals.tileWidth
            accent: true
            value: root.figure(root.stats.plays ?? 0)
            label: qsTr("Plays in this period")
            symbol: "play_arrow"
            iconShape: "cookie9"
        }
        StatTile {
            objectName: "lastFmTotalPlays"
            width: totals.tileWidth
            value: root.figure(root.stats.total ?? 0)
            label: qsTr("Plays in all")
            symbol: "graphic_eq"
            iconShape: "sunny"
        }
        StatTile {
            width: totals.tileWidth
            value: root.figure(root.stats.trackCount ?? 0)
            label: qsTr("Songs")
            symbol: "music_note"
            iconShape: "heart"
        }
        StatTile {
            width: totals.tileWidth
            value: root.figure(root.stats.artistCount ?? 0)
            label: qsTr("Artists")
            symbol: "person"
            iconShape: "cookie12"
        }
        StatTile {
            width: totals.tileWidth
            value: root.figure(root.stats.albumCount ?? 0)
            label: qsTr("Albums")
            symbol: "album"
            iconShape: "flower"
        }
    }

    Flow {
        id: lists
        width: parent.width
        visible: root.loaded
        spacing: 16

        readonly property real cardWidth: width >= 860 ? (width - spacing) / 2 : width

        Ranking {
            objectName: "lastFmTracks"
            width: lists.cardWidth
            title: qsTr("Top Songs")
            symbol: "music_note"
            iconShape: "heart"
            entries: root.stats.tracks ?? []
        }
        Ranking {
            objectName: "lastFmArtists"
            width: lists.cardWidth
            title: qsTr("Top Artists")
            symbol: "person"
            iconShape: "cookie12"
            placeholder: "person"
            entries: root.stats.artists ?? []
        }
        Ranking {
            objectName: "lastFmAlbums"
            width: lists.cardWidth
            title: qsTr("Top Albums")
            symbol: "album"
            iconShape: "sunny"
            placeholder: "album"
            entries: root.stats.albums ?? []
        }
        Ranking {
            objectName: "lastFmRecent"
            width: lists.cardWidth
            title: qsTr("Recently Played")
            symbol: "history"
            iconShape: "clamShell"
            byTime: true
            entries: root.stats.recent ?? []
        }
    }
    StyledText {
        width: parent.width
        visible: root.stats.recentHidden === true
        text: qsTr("Recent plays are hidden by your privacy settings on Last.fm.")
        wrapMode: Text.Wrap
        font.pixelSize: Appearance.fontSize.smaller
        color: Appearance.colors.onSurfaceVariant
    }
}
