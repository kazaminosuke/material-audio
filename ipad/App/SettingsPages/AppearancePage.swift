// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The app's language, colours and icon, and how much of it moves
/// (qml/settings/AppearancePage.qml).
struct AppearancePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Theme.self) private var theme
    @Environment(\.scheme) private var colors

    @Environment(\.scenePhase) private var scenePhase
    @State private var currentIconName: String? = nil
    @State private var settingIcon = false
    @State private var iconStatus: String = ""
    @State private var pageWidth: CGFloat = 600

    private let languages = ["", "en", "ja"]
    private let themeModes: [ThemeMode] = [.system, .light, .dark]

    private var japaneseNativeName: String {
        Locale(identifier: "ja_JP").localizedString(forLanguageCode: "ja") ?? "Japanese"
    }

    private var languageIndex: Int {
        languages.firstIndex(of: app.settings.language) ?? 0
    }

    private var themeModeIndex: Int {
        themeModes.firstIndex(of: app.settings.themeMode) ?? 0
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Language"), symbol: "language") {
                ConfigSelection(
                    text: tr("Interface language"),
                    rowKey: "languageSelection",
                    currentIndex: languageIndex,
                    segments: [
                        Segment(text: tr("System")),
                        Segment(text: "English"),
                        Segment(text: japaneseNativeName),
                    ],
                    segmentPadding: pageWidth < 360 ? 2 : 8
                ) { index in
                    if languages.indices.contains(index) {
                        settings.language = languages[index]
                    }
                }
            }

            ContentSection(title: tr("App icon"), symbol: "apps") {
                SettingRow(
                    text: tr("Icon design"),
                    keywords: tr("app icon launcher"),
                    rowKey: "appIconSelection",
                    content: {
                        HStack(alignment: .top, spacing: 16) {
                            AppIconChoice(
                                source: "SleevePreview",
                                selected: currentIconName == nil,
                                caption: tr("Default"),
                                accessibilityName: tr("Default icon")
                            ) {
                                chooseAppIcon(nil)
                            }
                            AppIconChoice(
                                source: "PulsePreview",
                                selected: currentIconName == "PulseDark",
                                accessibilityName: tr("Alternative icon")
                            ) {
                                chooseAppIcon("PulseDark")
                            }
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 2)

                        if !iconStatus.isEmpty {
                            StyledText(
                                iconStatus,
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: nil
                            )
                            .lineSpacing(Appearance.fontSize.smaller * (1.15 - 1))
                        }
                    }
                )
            }

            ContentSection(title: tr("Colours"), symbol: "palette") {
                ConfigSelection(
                    text: tr("Light or dark"),
                    rowKey: "themeMode",
                    currentIndex: themeModeIndex,
                    segments: [
                        Segment(text: tr("System"), symbol: "brightness_auto"),
                        Segment(text: tr("Light"), symbol: "light_mode"),
                        Segment(text: tr("Dark"), symbol: "dark_mode"),
                    ]
                ) { index in
                    if themeModes.indices.contains(index) {
                        settings.themeMode = themeModes[index]
                        theme.reload(settings: settings)
                    }
                }

                SettingRow(
                    text: tr("Colour theme"),
                    rowKey: "themeSource",
                    content: {
                        FlowLayout(spacing: 10) {
                            ForEach(theme.themeOptions(theme.dark)) { option in
                                ThemeSwatch(
                                    option: option,
                                    selected: option.id == settings.themeSource
                                ) {
                                    settings.themeSource = option.id
                                    theme.reload(settings: settings)
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                )
            }

            ContentSection(title: tr("Motion"), symbol: "animation") {
                ConfigSwitch(
                    text: tr("Reduce motion"),
                    note: tr("Nothing moves on its own; what you touch still does."),
                    enabled: !settings.performanceMode,
                    rowKey: "reduceMotion",
                    checked: settings.reduceMotion || settings.performanceMode
                ) { checked in
                    settings.reduceMotion = checked
                }

                ConfigSwitch(
                    text: tr("Performance mode"),
                    note: tr("Nothing animates at all, for the least work on the graphics."),
                    rowKey: "performanceMode",
                    checked: settings.performanceMode
                ) { checked in
                    settings.performanceMode = checked
                }

                ConfigSwitch(
                    text: tr("No shapes"),
                    note: tr("Plain outlines in place of the decorative shapes."),
                    rowKey: "noShapes",
                    checked: settings.noShapes
                ) { checked in
                    settings.noShapes = checked
                }
            }
        }
        .offeredWidth { pageWidth = $0 }
        .task {
            syncIcon()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // the system's own notice of a new icon has just closed, and the
            // name may yet be the one before
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                syncIcon()
            }
        }
    }

    /// The icon there really is. Not while one is being set: until the system
    /// is done with it, it names the one before.
    private func syncIcon() {
        #if canImport(UIKit)
        guard !settingIcon else { return }
        currentIconName = UIApplication.shared.alternateIconName
        #endif
    }

    private func chooseAppIcon(_ name: String?) {
        #if canImport(UIKit)
        guard UIApplication.shared.supportsAlternateIcons else {
            iconStatus = tr("Could not change the icon. Please try again.")
            return
        }
        // the choice shown is compared, and not alternateIconName, which lags
        // behind it and would refuse what may well be chosen
        guard !settingIcon, currentIconName != name else { return }
        iconStatus = ""
        settingIcon = true
        Task { @MainActor in
            defer { settingIcon = false }
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                currentIconName = name
            } catch {
                iconStatus = tr("Could not change the icon. Please try again.")
                currentIconName = UIApplication.shared.alternateIconName
            }
        }
        #endif
    }
}
