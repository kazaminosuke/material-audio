// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Per-collection playback profile editor: speed, equalizer curve, crossfade
/// and silence skipping over the app's settings (qml/player/PlaybackProfileDialog.qml).
struct PlaybackProfileDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors

    var collection: String
    var name: String
    var onDismiss: (() -> Void)?

    @State private var ownTempo = false
    @State private var tempo: Double = 1
    @State private var ownCurve = false
    @State private var gains: [Double] = []
    @State private var curveName = ""
    /// -1 follows settings, 0 off, >0 seconds
    @State private var crossfade = -1
    /// -1 follows settings, 0 off, 1 on
    @State private var skipSilence = -1
    @State private var kept = false
    @State private var curveButtonFrame: CGRect = .zero

    init(collection: String, name: String, onDismiss: (() -> Void)? = nil) {
        self.collection = collection
        self.name = name
        self.onDismiss = onDismiss
    }

    private func dismiss() {
        if let onDismiss {
            onDismiss()
        } else {
            ui.dialog = nil
        }
    }

    private func load() {
        let existing = app.profiles.profile(collection)
        ownTempo = existing?.tempo != nil
        tempo = existing?.tempo ?? app.sound.tempo
        ownCurve = existing?.gains != nil
        gains = existing?.gains ?? app.sound.gains
        if ownCurve {
            let savedName = existing?.curveName ?? ""
            curveName = savedName.isEmpty ? app.profiles.matchedPresetName(for: gains) : savedName
        } else {
            curveName = app.sound.activePresetName
        }
        if let cf = existing?.crossfade {
            crossfade = cf
        } else {
            crossfade = -1
        }
        if let ss = existing?.skipSilence {
            skipSilence = ss ? 1 : 0
        } else {
            skipSilence = -1
        }
        kept = app.profiles.hasProfile(collection)
    }

    private func save() {
        let profile = Profile(
            tempo: ownTempo ? tempo : nil,
            gains: ownCurve ? gains : nil,
            curveName: ownCurve ? curveName : "",
            crossfade: crossfade < 0 ? nil : crossfade,
            skipSilence: skipSilence < 0 ? nil : (skipSilence == 1)
        )
        app.profiles.setProfile(collection, name: name, profile)
    }

    private var curveButtonLabel: String {
        if curveName.isEmpty { return tr("Current curve") }
        return app.sound.isSavedPreset(curveName) ? curveName : tr(curveName)
    }

    private func openCurveMenu() {
        let entries: [MenuEntry] = app.sound.presetNames.map { preset in
            .item(MenuItem(
                text: app.sound.isSavedPreset(preset) ? preset : tr(preset),
                checked: preset == curveName,
                action: {
                    curveName = preset
                    gains = app.sound.presetGains(preset)
                }
            ))
        }
        ui.popup(entries, at: curveButtonFrame.offsetBy(dx: 0, dy: 4))
    }

    var body: some View {
        StyledDialog(
            tr("Playback Profile"),
            symbol: "tune",
            body: tr("How “%1” plays. What is left to the settings follows them.", name),
            width: 480,
            onDismiss: dismiss
        ) {
            VStack(alignment: .leading, spacing: 12) {
                choiceBlock(
                    label: tr("Speed"),
                    segments: [Segment(text: tr("Settings")), Segment(text: tr("Its own"))],
                    current: ownTempo ? 1 : 0
                ) { index in
                    ownTempo = index == 1
                }

                if ownTempo {
                    HStack(spacing: 12) {
                        StyledSlider(
                            value: tempo,
                            in: 0.5 ... 2,
                            step: 0.05,
                            valueText: { String(format: "%.2f×", $0) },
                            label: tr("Speed")
                        ) { next in
                            tempo = (next * 100).rounded() / 100
                        }
                        StyledText(
                            String(format: "%.2f×", tempo),
                            color: colors.onSurfaceVariant,
                            lines: 1,
                            tabular: true
                        )
                        .frame(width: 48, alignment: .trailing)
                    }
                }

                choiceBlock(
                    label: tr("Equalizer"),
                    segments: [Segment(text: tr("Settings")), Segment(text: tr("Its own"))],
                    current: ownCurve ? 1 : 0
                ) { index in
                    ownCurve = index == 1
                }

                if ownCurve {
                    TextButton(curveButtonLabel, variant: .tonal, symbol: "equalizer") {
                        openCurveMenu()
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { curveButtonFrame = geo.frame(in: UiState.space) }
                                .onChange(of: geo.frame(in: UiState.space)) { _, r in curveButtonFrame = r }
                        }
                    )

                    StyledText(
                        tr("While it plays, the equalizer in the sound panel changes this curve."),
                        size: Appearance.fontSize.smaller,
                        color: colors.onSurfaceVariant,
                        lines: nil
                    )
                }

                choiceBlock(
                    label: tr("Crossfade"),
                    segments: [
                        Segment(text: tr("Settings")),
                        Segment(text: tr("Off")),
                        Segment(text: tr("On"))
                    ],
                    current: crossfade < 0 ? 0 : (crossfade == 0 ? 1 : 2)
                ) { index in
                    if index == 0 {
                        crossfade = -1
                    } else if index == 1 {
                        crossfade = 0
                    } else {
                        crossfade = max(1, app.settings.crossfadeDurationSeconds)
                    }
                }

                if crossfade > 0 {
                    HStack(spacing: 12) {
                        StyledSlider(
                            value: Double(max(1, crossfade)),
                            in: 1 ... 12,
                            step: 1,
                            valueText: { "\(Int($0.rounded()))" + tr(" s") },
                            label: tr("Crossfade")
                        ) { next in
                            crossfade = Int(next.rounded())
                        }
                        StyledText(
                            "\(crossfade)" + tr(" s"),
                            color: colors.onSurfaceVariant,
                            lines: 1,
                            tabular: true
                        )
                        .frame(width: 48, alignment: .trailing)
                    }
                }

                choiceBlock(
                    label: tr("Skip silence"),
                    segments: [
                        Segment(text: tr("Settings")),
                        Segment(text: tr("Off")),
                        Segment(text: tr("On"))
                    ],
                    current: skipSilence + 1
                ) { index in
                    skipSilence = index - 1
                }
            }
        } buttons: {
            TextButton(tr("Save")) {
                save()
                dismiss()
            }

            TextButton(tr("Cancel"), variant: .text) {
                dismiss()
            }

            if kept {
                TextButton(tr("Remove Profile"), variant: .text) {
                    app.profiles.clearProfile(collection)
                    dismiss()
                }
            }
        }
        .onAppear { load() }
    }

    private func choiceBlock(
        label: String,
        segments: [Segment],
        current: Int,
        activated: @escaping (Int) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            StyledText(
                label,
                size: Appearance.fontSize.normal,
                color: colors.onSurface,
                lines: 1
            )
            GeometryReader { geo in
                let segWidth = max(1, (geo.size.width - 8) / CGFloat(max(1, segments.count)))
                SegmentedControl(
                    segments,
                    current: current,
                    segmentHeight: 32,
                    horizontalPadding: 6,
                    segmentWidth: segWidth,
                    activated: activated
                )
            }
            .frame(height: 40)
        }
    }
}
