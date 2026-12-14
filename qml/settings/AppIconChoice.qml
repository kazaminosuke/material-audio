// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// one app icon in the settings, shown as the icon itself. the chosen one sits
// on a tonal plate that tightens its corners (Material 3 Expressive's selected
// shape), gains a ring, and a tick springs in at its corner. the artwork is
// drawn as shipped, so Linux keeps its transparent squircle.
RippleButton {
    id: root

    required property string source
    property bool selected: false
    /// shown under the icon; empty for icons that need no name
    property string caption

    readonly property real plate: 88
    readonly property bool still: Appearance.performanceMode

    implicitWidth: plate
    implicitHeight: plate + (caption.length > 0 ? captionLabel.implicitHeight + 6 : 0)
    padding: 0
    bounce: false
    colBackground: "transparent"
    colBackgroundHover: "transparent"
    rippleEnabled: false
    backgroundItem.border.width: 0
    Accessible.role: Accessible.RadioButton
    Accessible.checkable: true
    Accessible.checked: selected

    contentItem: Item {
        Item {
            id: tile
            width: root.plate
            height: root.plate
            // a press dips the whole tile; M3E presses morph without bounce, so
            // the effects curve carries it back
            scale: root.down ? 0.94 : 1

            Behavior on scale {
                enabled: !root.still
                ElementMoveFast {}
            }

            Rectangle {
                id: plateShape
                anchors.fill: parent
                // unselected tiles are soft; the chosen one squares up a little
                radius: root.selected ? Appearance.rounding.normal : Appearance.rounding.veryLarge
                color: root.selected ? Appearance.colors.secondaryContainer : root.hovered ? Appearance.colors.layer1Hover : "transparent"
                border.width: root.selected ? 3 : 1
                border.color: root.selected ? Appearance.colors.primary : Appearance.colors.outlineVariant

                Behavior on radius {
                    enabled: !root.still
                    ElementMove {}
                }
                Behavior on border.width {
                    enabled: !root.still
                    ElementMoveFast {}
                }
                Behavior on color {
                    enabled: !root.still
                    ElementMoveFastColor {}
                }
            }

            Rectangle {
                anchors.fill: parent
                anchors.margins: -4
                visible: root.visualFocus
                radius: plateShape.radius + 4
                color: "transparent"
                border.width: 2
                border.color: Appearance.colors.primary
            }

            Image {
                objectName: "appIconPreview"
                anchors.centerIn: parent
                width: 64
                height: 64
                source: root.source
                sourceSize: Qt.size(128, 128)
                fillMode: Image.PreserveAspectFit
                smooth: true
                mipmap: true
                asynchronous: true
                // the chosen icon steps forward; the others rest a touch smaller
                scale: root.selected ? 1.06 : (root.hovered ? 1.02 : 0.96)

                Behavior on scale {
                    enabled: !root.still
                    ElementMoveSmall {}
                }
            }

            MaterialShape {
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: -5
                width: 26
                height: 26
                shape: "cookie9"
                color: Appearance.colors.primary
                spinAngle: root.selected || Appearance.reduceMotion ? 0 : -90
                scale: root.selected ? 1 : 0
                visible: scale > 0.01

                Behavior on scale {
                    enabled: !root.still
                    ElementMoveSmall {}
                }
                Behavior on spinAngle {
                    enabled: !root.still
                    ElementMoveSmall {}
                }

                MaterialSymbol {
                    anchors.centerIn: parent
                    text: "check"
                    iconSize: 16
                    weight: 700
                    color: Appearance.colors.onPrimary
                }
            }
        }

        StyledText {
            id: captionLabel
            y: root.plate + 6
            width: root.plate
            visible: root.caption.length > 0
            horizontalAlignment: Text.AlignHCenter
            text: root.caption
            elide: Text.ElideRight
            font.pixelSize: Appearance.fontSize.smaller
            font.weight: root.selected ? Font.DemiBold : Font.Normal
            color: root.selected ? Appearance.colors.primary : Appearance.colors.onSurfaceVariant
        }
    }
}
