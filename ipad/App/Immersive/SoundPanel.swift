// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// The Sound panel in both the immersive player and the side panel: playback
/// profile banner, 10-band equalizer with live spectrum & curve, tempo & pitch,
/// AutoEq/APO parametric EQ, karaoke, channel mix & crossfeed, playback DSP,
/// visualizer quick switch, and stream format (qml/immersive/SoundPanel.qml).
struct SoundPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var immersive: Bool

    @State private var presetButtonFrame: CGRect = .zero
    @State private var importingParametric = false
    @State private var parametricProblem = ""

    init(immersive: Bool = true) {
        self.immersive = immersive
    }

    private var ink: Color { colors.onSurface }
    private var accent: Color { colors.primary }
    private var secondaryText: Color { ink.opacity(0.6) }
    private var tempoModified: Bool { abs(app.sound.tempo - 1) > 0.001 }
    private var pitchModified: Bool { abs(app.sound.pitch) > 0.001 }

    private var activePresetLabel: String {
        let name = app.sound.activePresetName
        if name.isEmpty { return tr("Custom") }
        return app.sound.isSavedPreset(name) ? name : tr(name)
    }

    private func openPresetMenu() {
        let saved = app.sound.presetNames.filter { app.sound.isSavedPreset($0) }
        let builtIn = app.sound.presetNames.filter { !app.sound.isSavedPreset($0) }
        let active = app.sound.activePresetName

        var entries: [MenuEntry] = []
        if active.isEmpty {
            entries.append(.item(MenuItem(
                text: tr("Custom"),
                checked: true,
                enabled: false
            )))
        }
        entries.append(.item(MenuItem(
            text: tr("Save Current…"),
            symbol: "save",
            enabled: !app.sound.flat,
            action: {
                ui.pushDialog(.saveEqPreset)
            }
        )))
        if !active.isEmpty && app.sound.isSavedPreset(active) {
            entries.append(.item(MenuItem(
                text: tr("Delete “%1”", active),
                symbol: "delete",
                destructive: true,
                action: { app.sound.deletePreset(active) }
            )))
        }
        entries.append(.item(MenuItem(
            text: tr("Reset"),
            symbol: "restart_alt",
            enabled: !app.sound.flat || abs(app.sound.preampGain) > 0.01,
            action: { app.sound.reset() }
        )))
        entries.append(.item(MenuItem(
            text: tr("Custom Presets"),
            enabled: !saved.isEmpty,
            submenu: saved.map { preset in
                .item(MenuItem(
                    text: preset,
                    checked: preset == active,
                    action: { app.sound.applyPreset(preset) }
                ))
            }
        )))
        entries.append(.separator)
        for preset in builtIn {
            entries.append(.item(MenuItem(
                text: tr(preset),
                checked: preset == active,
                action: { app.sound.applyPreset(preset) }
            )))
        }
        ui.popup(entries, at: presetButtonFrame.offsetBy(dx: 0, dy: 4))
    }

    var body: some View {
        VStack(spacing: 14) {
            if app.profiles.active {
                profileCard
            }
            equalizerCard
            tempoPitchCard
            parametricCard
            karaokeCard
            channelsCard
            playbackCard
            if immersive {
                visualizerCard
            }
            if !app.player.streamFormat.isEmpty || app.player.reconnecting {
                streamFormatCard
            }
        }
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
        .fileImporter(
            isPresented: $importingParametric,
            allowedContentTypes: [.plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            parametricProblem = app.sound.importParametricEq(url) ?? ""
        }
    }

    // MARK: - Cards

    private var profileCard: some View {
        PanelCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    StyledText(
                        tr("Profile of “%1”", app.profiles.activeName),
                        size: Appearance.fontSize.small,
                        weight: .semibold,
                        color: ink,
                        lines: 1
                    )
                    if app.sound.tempoFromProfile || app.sound.equalizerFromProfile {
                        StyledText(
                            tr("Speed and equalizer changes are kept in the profile."),
                            size: Appearance.fontSize.smaller,
                            color: secondaryText,
                            lines: nil
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                RippleButton(radius: 15, background: ink.opacity(0.12), hoverBackground: ink.opacity(0.18)) {
                    ui.dialog = .playbackProfile(
                        id: app.player.playingCollection ?? "",
                        name: app.player.playingCollectionName
                    )
                } label: {
                    StyledText(
                        tr("Edit"),
                        size: Appearance.fontSize.smaller,
                        weight: .semibold,
                        color: ink,
                        lines: 1
                    )
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                }
            }
        }
    }

    private var equalizerCard: some View {
        PanelCard {
            HStack(spacing: 10) {
                StyledText(
                    tr("Equalizer"),
                    size: Appearance.fontSize.small,
                    weight: .semibold,
                    color: ink,
                    lines: 1
                )
                Spacer(minLength: 8)

                RippleButton(radius: 13, background: ink.opacity(0.12), hoverBackground: ink.opacity(0.18)) {
                    openPresetMenu()
                } label: {
                    HStack(spacing: 4) {
                        StyledText(
                            activePresetLabel,
                            size: Appearance.fontSize.smaller,
                            weight: .semibold,
                            color: ink,
                            lines: 1
                        )
                        Symbol("unfold_more", size: 14, weight: 700, color: ink)
                    }
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .frame(height: 26)
                }
                .disabled(!app.sound.equalizerEnabled)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { presetButtonFrame = geo.frame(in: UiState.space) }
                            .onChange(of: geo.frame(in: UiState.space)) { _, rect in presetButtonFrame = rect }
                    }
                )

                StyledSwitch(
                    isOn: app.sound.equalizerEnabled,
                    label: tr("Equalizer")
                ) { enabled in
                    app.sound.equalizerEnabled = enabled
                }
            }
            .frame(height: 32)

            HStack(spacing: 8) {
                StyledText(
                    tr("Gain"),
                    size: Appearance.fontSize.smaller,
                    color: secondaryText,
                    lines: 1
                )
                Spacer(minLength: 8)
                StyledText(
                    (app.sound.preampGain > 0 ? "+" : "")
                        + String(format: "%.1f", app.sound.preampGain)
                        + tr(" dB"),
                    size: Appearance.fontSize.smaller,
                    weight: .semibold,
                    color: abs(app.sound.preampGain) > 0.01 ? accent : ink,
                    lines: 1,
                    tabular: true
                )
            }
            .frame(height: 26)

            StyledSlider(
                value: app.sound.preampGain,
                in: -12 ... 12,
                step: 0.5,
                trackThickness: 10,
                label: tr("Gain")
            ) { value in
                app.sound.preampGain = value
            }

            ZStack {
                if app.settings.visualizersEnabled && app.settings.immersiveVisualizer {
                    SpectrumView(
                        kind: .equalizer,
                        sensitivity: 0.85,
                        active: app.player.playing && (immersive == ui.immersiveOpen)
                    )
                    .opacity(app.sound.equalizerEnabled ? 0.58 : 0.22)
                    .animation(still.performance ? nil : .easeInOut(duration: 0.22), value: app.sound.equalizerEnabled)
                }
                EqualizerCurve(
                    gains: app.sound.gains,
                    maximumGain: 12,
                    active: app.sound.equalizerEnabled,
                    tint: accent,
                    neutral: ink.opacity(0.55)
                )
            }
            .frame(height: 96)

            HStack(spacing: 0) {
                ForEach(Array(app.sound.bandLabels.enumerated()), id: \.offset) { index, label in
                    let gain = index < app.sound.gains.count ? app.sound.gains[index] : 0
                    VStack(spacing: 10) {
                        VerticalFader(
                            label: label + "Hz",
                            value: gain,
                            from: -12,
                            to: 12,
                            stepSize: 0.5,
                            glowing: app.sound.equalizerEnabled,
                            accent: accent,
                            capColor: colors.dark ? ink : colors.surfaceBright,
                            trackColor: ink.opacity(0.12)
                        ) { value in
                            app.sound.setGain(index, value)
                        }
                        StyledText(
                            label,
                            size: Appearance.fontSize.smallest,
                            weight: .semibold,
                            color: abs(gain) > 0.05 ? accent : secondaryText,
                            lines: 1,
                            tabular: true
                        )
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .disabled(!app.sound.equalizerEnabled)
            .opacity(app.sound.equalizerEnabled ? 1 : 0.4)
            .animation(still.performance ? nil : .easeInOut(duration: 0.22), value: app.sound.equalizerEnabled)
        }
    }

    private var tempoPitchCard: some View {
        PanelCard {
            HStack {
                StyledText(
                    tr("Tempo & Pitch"),
                    size: Appearance.fontSize.small,
                    weight: .semibold,
                    color: ink,
                    lines: 1
                )
                Spacer(minLength: 8)
                TextButton(
                    tr("Reset"),
                    variant: .text,
                    height: 28,
                    labelColor: secondaryText
                ) {
                    app.sound.tempo = 1
                    app.sound.pitch = 0
                }
                .opacity(tempoModified || pitchModified ? 1 : 0)
                .disabled(!(tempoModified || pitchModified))
                .animation(still.performance ? nil : .easeInOut(duration: 0.2), value: tempoModified || pitchModified)
            }
            .frame(height: 24)

            controlRow(
                symbol: "speed",
                valueText: formatTempo(app.sound.tempo),
                modified: tempoModified,
                value: app.sound.tempo,
                range: 0.5 ... 2.0,
                step: 0.05,
                label: tr("Tempo & Pitch")
            ) { value in
                app.sound.tempo = value
            }

            if app.analysis.bpm > 0 {
                let baseBpm = Int(app.analysis.bpm.rounded())
                let adjustedBpm = Int((app.analysis.bpm * app.sound.tempo).rounded())
                StyledText(
                    tempoModified
                        ? tr("This song: %1 BPM, %2 at this speed", baseBpm, adjustedBpm)
                        : tr("This song: %1 BPM", baseBpm),
                    size: Appearance.fontSize.smaller,
                    color: secondaryText,
                    lines: nil
                )
            }

            HStack {
                StyledText(tr("Keep Original Pitch"), color: ink, lines: 1)
                Spacer(minLength: 12)
                StyledSwitch(
                    isOn: app.sound.preservesPitch,
                    label: tr("Keep Original Pitch")
                ) { preserves in
                    app.sound.preservesPitch = preserves
                }
            }
            .frame(height: 32)

            StyledText(
                app.sound.preservesPitch
                    ? tr("speed changes the tempo only, not the key")
                    : tr("speed also affects the key, js like sped up or slowed down songs are"),
                size: Appearance.fontSize.smaller,
                color: secondaryText,
                lines: nil,
                animateChange: true,
                changeDistanceY: 0
            )

            let semitones = Int(app.sound.pitch.rounded())
            controlRow(
                symbol: "piano",
                valueText: semitones > 0 ? "+\(semitones)" : "\(semitones)",
                modified: pitchModified,
                value: app.sound.pitch,
                range: -12 ... 12,
                step: 1,
                label: tr("Tempo & Pitch")
            ) { value in
                app.sound.pitch = value
            }
            .disabled(!app.sound.preservesPitch)
            .opacity(app.sound.preservesPitch ? 1 : 0.35)
            .animation(still.performance ? nil : .easeInOut(duration: 0.22), value: app.sound.preservesPitch)
        }
    }

    private var parametricCard: some View {
        PanelCard {
            HStack(spacing: 12) {
                StyledText(
                    tr("Parametric EQ"),
                    size: Appearance.fontSize.small,
                    weight: .semibold,
                    color: ink,
                    lines: 1
                )
                Spacer(minLength: 12)
                if app.sound.parametricFilterCount > 0 {
                    StyledSwitch(
                        isOn: app.sound.parametricEnabled,
                        label: tr("Parametric EQ")
                    ) { enabled in
                        app.sound.parametricEnabled = enabled
                    }
                }
            }
            .frame(height: 32)

            let filterCount = app.sound.parametricFilterCount
            StyledText(
                filterCount > 0
                    ? (filterCount == 1
                        ? tr("%1 · %n filter", app.sound.parametricName, n: filterCount)
                        : tr("%1 · %n filters", app.sound.parametricName, n: filterCount))
                    : tr("Import a ParametricEQ.txt from AutoEq or an Equalizer APO profile for your headphones."),
                size: Appearance.fontSize.smaller,
                color: secondaryText,
                lines: nil
            )

            if !parametricProblem.isEmpty {
                StyledText(
                    parametricProblem,
                    size: Appearance.fontSize.smaller,
                    color: colors.error,
                    lines: nil
                )
            }

            HStack(spacing: 8) {
                RippleButton(radius: 15, background: ink.opacity(0.12), hoverBackground: ink.opacity(0.18)) {
                    importingParametric = true
                } label: {
                    StyledText(
                        tr("Import…"),
                        size: Appearance.fontSize.smaller,
                        weight: .semibold,
                        color: ink,
                        lines: 1
                    )
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                }

                if filterCount > 0 {
                    RippleButton(radius: 15, background: ink.opacity(0.08), hoverBackground: ink.opacity(0.14)) {
                        parametricProblem = ""
                        app.sound.clearParametricEq()
                    } label: {
                        StyledText(
                            tr("Remove"),
                            size: Appearance.fontSize.smaller,
                            weight: .semibold,
                            color: ink,
                            lines: 1
                        )
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                    }
                }
            }
        }
    }

    private var karaokeCard: some View {
        PanelCard {
            switchLine(tr("Karaoke"), checked: app.sound.karaoke) { checked in
                app.sound.karaoke = checked
            }

            StyledText(
                tr("Turns down the singer, and whatever else is in the middle of the recording."),
                size: Appearance.fontSize.smaller,
                color: secondaryText,
                lines: nil
            )

            if app.sound.karaoke {
                controlRow(
                    symbol: "mic_off",
                    valueText: "−\(Int((app.sound.vocalReduction * 100).rounded()))%",
                    modified: true,
                    value: app.sound.vocalReduction,
                    range: 0.1 ... 1.0,
                    step: 0.05,
                    label: tr("Karaoke")
                ) { value in
                    app.sound.vocalReduction = value
                }
            }
        }
    }

    private var channelsCard: some View {
        PanelCard {
            StyledText(
                tr("Channels"),
                size: Appearance.fontSize.small,
                weight: .semibold,
                color: ink,
                lines: 1
            )

            let balance = app.sound.balance
            let balanceText: String = {
                if abs(balance) < 0.001 { return tr("Centre") }
                if balance < 0 { return tr("L %1", Int((-balance * 100).rounded())) }
                return tr("R %1", Int((balance * 100).rounded()))
            }()
            controlRow(
                symbol: "balance",
                valueText: balanceText,
                modified: abs(balance) > 0.001,
                value: balance,
                range: -1 ... 1,
                step: 0.05,
                label: tr("Channels")
            ) { value in
                app.sound.balance = value
            }

            switchLine(tr("Mono"), checked: app.sound.mono) { checked in
                app.sound.mono = checked
            }

            switchLine(tr("Swap left and right"), checked: app.sound.swapChannels) { checked in
                app.sound.swapChannels = checked
            }

            StyledText(
                tr("Headphone crossfeed"),
                size: Appearance.fontSize.smaller,
                color: secondaryText,
                lines: 1
            )

            GeometryReader { geo in
                let segWidth = max(1, (geo.size.width - 8) / 4)
                SegmentedControl(
                    [
                        Segment(text: tr("Off")),
                        Segment(text: tr("Natural")),
                        Segment(text: tr("Moy")),
                        Segment(text: tr("Meier"))
                    ],
                    current: app.sound.crossfeed,
                    trackColor: ink.opacity(0.08),
                    indicatorColor: ink.opacity(0.92),
                    contentColor: ink.opacity(0.8),
                    selectedContentColor: colors.surface,
                    segmentHeight: 30,
                    horizontalPadding: 6,
                    segmentWidth: segWidth
                ) { index in
                    app.sound.crossfeed = index
                }
            }
            .frame(height: 38)
            .disabled(app.sound.mono)
            .opacity(app.sound.mono ? 0.38 : 1)
        }
    }

    private var playbackCard: some View {
        PanelCard {
            StyledText(
                tr("Playback"),
                size: Appearance.fontSize.small,
                weight: .semibold,
                color: ink,
                lines: 1
            )

            let crossfadeOn = app.profiles.crossfadeFromProfile
                ? app.profiles.crossfades
                : app.settings.crossfadeEnabled
            switchLine(tr("Crossfade"), checked: crossfadeOn) { checked in
                app.settings.crossfadeEnabled = checked
            }
            .disabled(app.profiles.crossfadeFromProfile)

            if app.settings.crossfadeEnabled && !app.profiles.crossfadeFromProfile {
                controlRow(
                    symbol: "timer",
                    valueText: "\(app.settings.crossfadeDurationSeconds)" + tr(" s"),
                    modified: false,
                    value: Double(app.settings.crossfadeDurationSeconds),
                    range: 1 ... 12,
                    step: 1,
                    label: tr("Crossfade")
                ) { value in
                    app.settings.crossfadeDurationSeconds = Int(value.rounded())
                }
            }

            if crossfadeOn {
                switchLine(tr("Automix"), checked: app.settings.automix) { checked in
                    app.settings.automix = checked
                }
            }

            switchLine(tr("Normalize volume"), checked: app.settings.normalizeVolume) { checked in
                app.settings.normalizeVolume = checked
            }

            switchLine(tr("Skip silence"), checked: app.profiles.skipsSilence) { checked in
                app.settings.skipSilence = checked
            }
            .disabled(app.profiles.skipSilenceFromProfile)
        }
    }

    private var visualizerCard: some View {
        PanelCard {
            HStack(spacing: 12) {
                StyledText(
                    tr("Full-screen player visualizer"),
                    size: Appearance.fontSize.small,
                    weight: .semibold,
                    color: ink,
                    lines: nil
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                StyledSwitch(
                    isOn: app.settings.immersiveVisualizer,
                    label: tr("Full-screen player visualizer")
                ) { checked in
                    app.settings.immersiveVisualizer = checked
                }
                .disabled(!app.settings.visualizersEnabled)
            }
            .frame(minHeight: 40)

            if !app.settings.visualizersEnabled {
                StyledText(
                    tr("Audio visualizers are disabled in Settings."),
                    size: Appearance.fontSize.smaller,
                    color: secondaryText,
                    lines: nil
                )
            }
        }
    }

    private var streamFormatCard: some View {
        PanelCard {
            StyledText(
                app.player.reconnecting
                    ? tr("Reconnecting to YouTube Music…")
                    : tr("Streaming %1", app.player.streamFormat),
                size: Appearance.fontSize.small,
                weight: .semibold,
                color: ink,
                lines: nil
            )
        }
    }

    // MARK: - Helpers

    private func formatTempo(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if abs(rounded.rounded() - rounded) < 0.001 {
            return "\(Int(rounded.rounded()))×"
        }
        return String(format: "%g×", rounded)
    }

    private func switchLine(_ title: String, checked: Bool, toggled: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 12) {
            StyledText(
                title,
                size: Appearance.fontSize.smaller,
                color: ink,
                lines: 1
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            StyledSwitch(isOn: checked, label: title, toggled: toggled)
        }
        .frame(height: 32)
    }

    private func controlRow(
        symbol: String,
        valueText: String,
        modified: Bool,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        label: String,
        moved: @escaping (Double) -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Symbol(symbol, size: 18, weight: 600, color: modified ? accent : secondaryText)
                .frame(width: 22)

            StyledSlider(
                value: value,
                in: range,
                step: step,
                trackThickness: 10,
                label: label,
                moved: moved
            )

            StyledText(
                valueText,
                size: Appearance.fontSize.smaller,
                weight: .semibold,
                color: ink,
                lines: 1,
                tabular: true
            )
            .frame(minWidth: 42)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .circular)
                    .fill(ink.opacity(modified ? 0.16 : 0.08))
            )
        }
    }
}

/// Modal dialog hosted in `MainView`'s root dialog layer for saving custom EQ presets.
struct SaveEqPresetDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    @State private var presetDraft = ""
    @State private var nameFocused = false

    private func commitSavePreset() {
        let trimmed = presetDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        app.sound.savePreset(trimmed)
        ui.dismissDialog()
    }

    var body: some View {
        StyledDialog(
            tr("Save Preset"),
            symbol: "tune",
            iconShape: "flower",
            onDismiss: { ui.dismissDialog() }
        ) {
            OutlinedTextField(
                text: $presetDraft,
                placeholder: tr("Name"),
                focus: $nameFocused,
                accepted: commitSavePreset
            )
        } buttons: {
            TextButton(tr("Save")) {
                commitSavePreset()
            }
            .disabled(presetDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            TextButton(tr("Cancel"), variant: .text) {
                ui.dismissDialog()
            }
        }
        .onAppear {
            presetDraft = app.sound.activePresetName
        }
        .task {
            // once the dialog is in the window, as the PC focuses it once open
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
            nameFocused = true
        }
    }
}
