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
import QtQuick.Controls.Basic
import Swiftify

// a collection page: a header, then its songs as list rows, with room for a
// loading or empty state in between.
ListView {
    id: root

    // pages run up under the top bar, which floats over them with no
    // background of its own; they start below it
    topMargin: Appearance.sizes.topBarHeight

    property SongListModel songs
    property Component hero
    property bool loading: false
    property string loadingText: qsTr("Loading songs…")
    property bool showsEmpty: false
    property string emptySymbol: "music_note"
    property string emptyTitle
    property string emptyDescription
    property string emptyAction
    property string emptyActionSymbol
    signal emptyActionTriggered()
    property bool allowsPlaylistRemoval: false
    property bool reorderable: false
    /// more rows are on their way below the ones shown (a long playlist)
    property bool loadingMore: false
    property string loadingMoreText: qsTr("Loading more songs…")
    property bool deferOffscreenArtwork: false
    property bool rowsSuspended: false
    property bool restorePending: false
    property real savedContentOffset: 0

    readonly property real margin: Appearance.sizes.pageMargin

    model: loading || rowsSuspended ? null : songs
    reuseItems: true
    cacheBuffer: deferOffscreenArtwork ? 160 : 600
    bottomMargin: Appearance.sizes.playerBarClearance
    ScrollBar.vertical: StyledScrollBar { topPadding: 3 + Appearance.sizes.topBarHeight }

    OverscrollStretch {
        objectName: "overscrollStretch"
        target: root
    }

    onCountChanged: if (restorePending) Qt.callLater(restoreScrollPosition)
    onLoadingChanged: if (restorePending) Qt.callLater(restoreScrollPosition)
    onLoadingMoreChanged: if (restorePending) Qt.callLater(restoreScrollPosition)
    onMovementStarted: restorePending = false

    function suspendRows() {
        cancelFlick()
        restorePending = false
        savedContentOffset = contentY - originY
        rowsSuspended = true
    }

    function restoreRows() {
        if (!rowsSuspended) return
        rowsSuspended = false
        restorePending = true
        Qt.callLater(restoreScrollPosition)
    }

    function restoreScrollPosition() {
        if (!restorePending) return
        forceLayout()
        const first = originY - topMargin
        const last = originY + contentHeight + bottomMargin - height
        const saved = originY + savedContentOffset
        if (saved > last && (loading || loadingMore)) return
        restorePending = false
        contentY = Math.max(first, Math.min(saved, last))
    }

    header: Column {
        width: root.width
        // under the rows, which sit at 1 and up: the hero's stickers reach
        // down behind the first of them
        z: 0.5

        Loader {
            width: root.width
            sourceComponent: root.hero
        }

        Rectangle {
            x: root.margin
            width: root.width - 2 * root.margin
            height: 1
            color: Appearance.colors.outlineVariant
        }

        Item { width: 1; height: 12 }

        Item {
            width: root.width
            height: 240
            Reveal.shown: root.loading

            Loader {
                anchors.centerIn: parent
                active: parent.visible
                sourceComponent: Column {
                    spacing: 12
                    LoadingSpinner { anchors.horizontalCenter: parent.horizontalCenter }
                    StyledText {
                        text: root.loadingText
                        color: Appearance.colors.onSurfaceVariant
                    }
                }
            }
        }

        Item {
            width: root.width
            height: Math.max(280, emptyState.height + 48)
            Reveal.shown: !root.loading && root.showsEmpty

            Loader {
                id: emptyState
                anchors.centerIn: parent
                width: Math.min(420, parent.width - 2 * root.margin)
                active: parent.visible
                sourceComponent: EmptyState {
                    symbol: root.emptySymbol
                    title: root.emptyTitle
                    description: root.emptyDescription
                    actionText: root.emptyAction
                    actionSymbol: root.emptyActionSymbol
                    onActionTriggered: root.emptyActionTriggered()
                }
            }
        }
    }

    footer: Item {
        width: root.width
        height: root.loadingMore ? 72 : 0

        Loader {
            anchors.centerIn: parent
            active: root.loadingMore && root.visible
            sourceComponent: Row {
                spacing: 12
                LoadingSpinner { anchors.verticalCenter: parent.verticalCenter }
                StyledText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.loadingMoreText
                    color: Appearance.colors.onSurfaceVariant
                }
            }
        }
    }

    delegate: SongRow {
        id: row

        x: root.margin
        width: root.width - 2 * root.margin
        songs: root.songs
        allowsPlaylistRemoval: root.allowsPlaylistRemoval
        artworkWanted: !root.deferOffscreenArtwork || (root.visible && !row.inReusePool
                       && row.y + row.height >= root.contentY - row.height
                       && row.y <= root.contentY + root.height + row.height)
        property bool inReusePool: false
        ListView.onPooled: inReusePool = true
        ListView.onReused: inReusePool = false

        // reordering: drag a row with the mouse; a line shows where it will
        // land. touch drags go straight to the list to scroll the playlist.
        DragHandler {
            id: drag
            enabled: root.reorderable
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            grabPermissions: PointerHandler.CanTakeOverFromItems
            target: null
            yAxis.enabled: true
            xAxis.enabled: false
            dragThreshold: 6
            onActiveChanged: {
                if (active) {
                    dropMarker.from = row.index
                    dropMarker.to = row.index
                    dropMarker.y = row.mapToItem(root, 0, 0).y
                } else if (dropMarker.from >= 0) {
                    const to = dropMarker.to
                    const from = dropMarker.from
                    dropMarker.from = -1
                    if (to !== from && to !== from + 1) {
                        Library.moveSongs(from, 1, to)
                    }
                }
            }
            onCentroidChanged: {
                if (!active) {
                    return
                }
                const point = row.mapToItem(root.contentItem, centroid.position.x, centroid.position.y)
                const target = root.indexAt(root.width / 2, point.y)
                const targetItem = root.itemAtIndex(target)
                if (target >= 0 && targetItem) {
                    const local = point.y - targetItem.y
                    dropMarker.to = local > targetItem.height / 2 ? target + 1 : target
                    dropMarker.y = targetItem.mapToItem(root, 0, dropMarker.to > target ? targetItem.height : 0).y
                }
            }
        }
    }

    Rectangle {
        id: dropMarker
        objectName: "reorderDropMarker"
        // mapToItem(root, ...) gives viewport coordinates, not content coordinates.
        parent: root

        property int from: -1
        property int to: -1

        x: root.margin
        z: 2
        width: root.width - 2 * root.margin
        height: 2
        radius: 1
        visible: from >= 0
        color: Appearance.colors.primary
    }
}
