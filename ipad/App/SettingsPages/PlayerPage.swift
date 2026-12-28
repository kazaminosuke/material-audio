// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// What the player shows behind and beside the music: its backdrop, its
/// visualizers and the song's waveform (qml/settings/PlayerPage.qml).
struct PlayerPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Background"), symbol: "wallpaper") {
                ConfigSwitch(
                    text: tr("Live background"),
                    note: tr("Moves with the music. Turning it off saves processor and graphics time."),
                    rowKey: "livingBackdrop",
                    checked: settings.livingBackdrop
                ) { checked in
                    settings.livingBackdrop = checked
                }

                ConfigSlider(
                    text: tr("Reactivity"),
                    available: settings.livingBackdrop,
                    rowKey: "backdropReactivity",
                    value: settings.backdropReactivity,
                    from: 0,
                    to: 3,
                    stepSize: 0.1,
                    valueText: "\(Int((settings.backdropReactivity * 100).rounded()))%"
                ) { value in
                    settings.backdropReactivity = value
                }

                ConfigSlider(
                    text: tr("Blur"),
                    rowKey: "backdropBlur",
                    value: settings.backdropBlur,
                    from: 0,
                    to: 60,
                    stepSize: 1
                ) { value in
                    settings.backdropBlur = value
                }
            }

            ContentSection(title: tr("Visualizer"), symbol: "graphic_eq") {
                ConfigSwitch(
                    text: tr("Show audio visualizers"),
                    note: tr("Turning them off saves processor and graphics time."),
                    rowKey: "visualizersEnabled",
                    checked: settings.visualizersEnabled
                ) { checked in
                    settings.visualizersEnabled = checked
                }

                ConfigSwitch(
                    text: tr("Player bar visualizer"),
                    available: settings.visualizersEnabled,
                    rowKey: "playerBarVisualizer",
                    checked: settings.playerBarVisualizer
                ) { checked in
                    settings.playerBarVisualizer = checked
                }

                ConfigSwitch(
                    text: tr("Track list visualizer"),
                    available: settings.visualizersEnabled,
                    rowKey: "trackListVisualizer",
                    checked: settings.trackListVisualizer
                ) { checked in
                    settings.trackListVisualizer = checked
                }

                ConfigSwitch(
                    text: tr("Full-screen player visualizer"),
                    available: settings.visualizersEnabled,
                    rowKey: "immersiveVisualizerSwitch",
                    checked: settings.immersiveVisualizer
                ) { checked in
                    settings.immersiveVisualizer = checked
                }

                ConfigSelection(
                    text: tr("Style"),
                    available: settings.visualizersEnabled && settings.immersiveVisualizer,
                    rowKey: "visualizerStyle",
                    currentIndex: settings.circularVisualizer ? 1 : 0,
                    segments: [
                        Segment(text: tr("Normal")),
                        Segment(text: tr("Circular")),
                    ]
                ) { index in
                    settings.circularVisualizer = index == 1
                }

                ConfigSelection(
                    text: tr("Layout"),
                    available: settings.visualizersEnabled && settings.immersiveVisualizer && !settings.circularVisualizer,
                    rowKey: "visualizerLayout",
                    currentIndex: settings.continuousVisualizer ? 1 : 0,
                    segments: [
                        Segment(text: tr("Mirrored")),
                        Segment(text: tr("Continuous")),
                    ]
                ) { index in
                    settings.continuousVisualizer = index == 1
                }

                ConfigSelection(
                    text: tr("Shape"),
                    available: settings.visualizersEnabled && settings.immersiveVisualizer,
                    rowKey: "visualizerShape",
                    currentIndex: settings.visualizerShape == .wave ? 1 : 0,
                    segments: [
                        Segment(text: tr("Bars")),
                        Segment(text: tr("Wave")),
                    ]
                ) { index in
                    settings.visualizerShape = index == 1 ? .wave : .bars
                }

                ConfigSlider(
                    text: tr("Sensitivity"),
                    available: settings.anyVisualizerEnabled,
                    rowKey: "visualizerSensitivity",
                    value: settings.visualizerSensitivity,
                    from: 0.6,
                    to: 1.8,
                    stepSize: 0.05,
                    valueText: "\(Int((settings.visualizerSensitivity * 100).rounded()))%"
                ) { value in
                    settings.visualizerSensitivity = value
                }
            }

            ContentSection(title: tr("Now Playing"), symbol: "album") {
                ConfigSwitch(
                    text: tr("Round artwork"),
                    enabled: !settings.visualizersEnabled || !settings.immersiveVisualizer,
                    rowKey: "roundArtwork",
                    checked: settings.roundArtwork
                        || (settings.visualizersEnabled && settings.immersiveVisualizer && settings.circularVisualizer)
                ) { checked in
                    settings.roundArtwork = checked
                }

                ConfigSwitch(
                    text: tr("Waveform over the progress line"),
                    note: tr("In the immersive player. Files show theirs at once; YouTube Music songs fill in as they play, and show whole once heard to the end."),
                    rowKey: "waveformSwitch",
                    checked: settings.waveform
                ) { checked in
                    settings.waveform = checked
                }

                ConfigSwitch(
                    text: tr("Work out the tempo (BPM)"),
                    note: tr("Shown in the sound panel."),
                    keywords: tr("beats per minute"),
                    rowKey: "tempoSwitch",
                    checked: settings.tempoAnalysis
                ) { checked in
                    settings.tempoAnalysis = checked
                }
            }

            ContentSection(title: tr("Player Bar"), symbol: "play_circle") {
                ConfigSelection(
                    text: tr("Controls"),
                    note: tr("Which side of the player bar holds the playback buttons."),
                    rowKey: "playerBarControlsSide",
                    currentIndex: settings.playerBarControlsSide == .right ? 1 : 0,
                    segments: [
                        Segment(text: tr("Left")),
                        Segment(text: tr("Right")),
                    ]
                ) { index in
                    settings.playerBarControlsSide = index == 1 ? .right : .left
                }
            }
        }
    }
}
