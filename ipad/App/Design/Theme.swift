// SPDX-License-Identifier: GPL-3.0-or-later
import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension Color {
    init(_ value: ColorValue) {
        self.init(
            .sRGB,
            red: Double(value.red) / 65535.0,
            green: Double(value.green) / 65535.0,
            blue: Double(value.blue) / 65535.0,
            opacity: Double(value.alpha) / 65535.0
        )
    }

    var colorValue: ColorValue {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return ColorValue(red: Float(r), green: Float(g), blue: Float(b), alpha: Float(a))
        #else
        return .black
        #endif
    }

    static func mix(_ a: Color, _ b: Color, _ amountOfA: Double) -> Color {
        Color(ColorValue.mix(a.colorValue, b.colorValue, amountOfA))
    }

    func withAlpha(_ alpha: Double) -> Color {
        Color(colorValue.withAlpha(alpha))
    }
}

/// One Material 3 colour scheme: the 49 Material roles plus the 47 derived
/// layer, hover and active colours of `src/theme/MaterialScheme.h`.
struct MaterialScheme: Equatable, Sendable {
    let dark: Bool
    let roles: ColorRoles
    private let derivedColors: [ColorValue]

    init(roles: ColorRoles, dark: Bool) {
        self.roles = roles
        self.dark = dark
        self.derivedColors = roles.derived()
    }

    private func role(_ role: ColorRole) -> Color { Color(roles[role]) }
    private func derived(_ kind: DerivedColor) -> Color { Color(derivedColors[kind.rawValue]) }

    // MARK: 49 Material roles
    var background: Color { role(.background) }
    var onBackground: Color { role(.onBackground) }
    var surface: Color { role(.surface) }
    var surfaceDim: Color { role(.surfaceDim) }
    var surfaceBright: Color { role(.surfaceBright) }
    var surfaceContainerLowest: Color { role(.surfaceContainerLowest) }
    var surfaceContainerLow: Color { role(.surfaceContainerLow) }
    var surfaceContainer: Color { role(.surfaceContainer) }
    var surfaceContainerHigh: Color { role(.surfaceContainerHigh) }
    var surfaceContainerHighest: Color { role(.surfaceContainerHighest) }
    var onSurface: Color { role(.onSurface) }
    var surfaceVariant: Color { role(.surfaceVariant) }
    var onSurfaceVariant: Color { role(.onSurfaceVariant) }
    var inverseSurface: Color { role(.inverseSurface) }
    var inverseOnSurface: Color { role(.inverseOnSurface) }
    var outline: Color { role(.outline) }
    var outlineVariant: Color { role(.outlineVariant) }
    var shadow: Color { role(.shadow) }
    var scrim: Color { role(.scrim) }
    var surfaceTint: Color { role(.surfaceTint) }
    var primary: Color { role(.primary) }
    var onPrimary: Color { role(.onPrimary) }
    var primaryContainer: Color { role(.primaryContainer) }
    var onPrimaryContainer: Color { role(.onPrimaryContainer) }
    var inversePrimary: Color { role(.inversePrimary) }
    var secondary: Color { role(.secondary) }
    var onSecondary: Color { role(.onSecondary) }
    var secondaryContainer: Color { role(.secondaryContainer) }
    var onSecondaryContainer: Color { role(.onSecondaryContainer) }
    var tertiary: Color { role(.tertiary) }
    var onTertiary: Color { role(.onTertiary) }
    var tertiaryContainer: Color { role(.tertiaryContainer) }
    var onTertiaryContainer: Color { role(.onTertiaryContainer) }
    var error: Color { role(.error) }
    var onError: Color { role(.onError) }
    var errorContainer: Color { role(.errorContainer) }
    var onErrorContainer: Color { role(.onErrorContainer) }
    var primaryFixed: Color { role(.primaryFixed) }
    var primaryFixedDim: Color { role(.primaryFixedDim) }
    var onPrimaryFixed: Color { role(.onPrimaryFixed) }
    var onPrimaryFixedVariant: Color { role(.onPrimaryFixedVariant) }
    var secondaryFixed: Color { role(.secondaryFixed) }
    var secondaryFixedDim: Color { role(.secondaryFixedDim) }
    var onSecondaryFixed: Color { role(.onSecondaryFixed) }
    var onSecondaryFixedVariant: Color { role(.onSecondaryFixedVariant) }
    var tertiaryFixed: Color { role(.tertiaryFixed) }
    var tertiaryFixedDim: Color { role(.tertiaryFixedDim) }
    var onTertiaryFixed: Color { role(.onTertiaryFixed) }
    var onTertiaryFixedVariant: Color { role(.onTertiaryFixedVariant) }

    // MARK: 47 Derived roles
    var subtext: Color { derived(.subtext) }
    var layer0: Color { derived(.layer0) }
    var onLayer0: Color { derived(.onLayer0) }
    var layer0Hover: Color { derived(.layer0Hover) }
    var layer0Active: Color { derived(.layer0Active) }
    var layer0Border: Color { derived(.layer0Border) }
    var layer1: Color { derived(.layer1) }
    var onLayer1: Color { derived(.onLayer1) }
    var onLayer1Inactive: Color { derived(.onLayer1Inactive) }
    var layer1Hover: Color { derived(.layer1Hover) }
    var layer1Active: Color { derived(.layer1Active) }
    var layer2: Color { derived(.layer2) }
    var onLayer2: Color { derived(.onLayer2) }
    var layer2Hover: Color { derived(.layer2Hover) }
    var layer2Active: Color { derived(.layer2Active) }
    var layer2Disabled: Color { derived(.layer2Disabled) }
    var onLayer2Disabled: Color { derived(.onLayer2Disabled) }
    var layer3: Color { derived(.layer3) }
    var onLayer3: Color { derived(.onLayer3) }
    var layer3Hover: Color { derived(.layer3Hover) }
    var layer3Active: Color { derived(.layer3Active) }
    var layer4: Color { derived(.layer4) }
    var onLayer4: Color { derived(.onLayer4) }
    var layer4Hover: Color { derived(.layer4Hover) }
    var layer4Active: Color { derived(.layer4Active) }
    var primaryHover: Color { derived(.primaryHover) }
    var primaryActive: Color { derived(.primaryActive) }
    var primaryContainerHover: Color { derived(.primaryContainerHover) }
    var primaryContainerActive: Color { derived(.primaryContainerActive) }
    var secondaryHover: Color { derived(.secondaryHover) }
    var secondaryActive: Color { derived(.secondaryActive) }
    var secondaryContainerHover: Color { derived(.secondaryContainerHover) }
    var secondaryContainerActive: Color { derived(.secondaryContainerActive) }
    var tertiaryHover: Color { derived(.tertiaryHover) }
    var tertiaryActive: Color { derived(.tertiaryActive) }
    var tertiaryContainerHover: Color { derived(.tertiaryContainerHover) }
    var tertiaryContainerActive: Color { derived(.tertiaryContainerActive) }
    var surfaceContainerHighestHover: Color { derived(.surfaceContainerHighestHover) }
    var surfaceContainerHighestActive: Color { derived(.surfaceContainerHighestActive) }
    var tooltip: Color { derived(.tooltip) }
    var onTooltip: Color { derived(.onTooltip) }
    var scrimOverlay: Color { derived(.scrimOverlay) }
    var shadowColor: Color { derived(.shadowColor) }
    var errorHover: Color { derived(.errorHover) }
    var errorActive: Color { derived(.errorActive) }
    var errorContainerHover: Color { derived(.errorContainerHover) }
    var errorContainerActive: Color { derived(.errorContainerActive) }

    static let defaultDark = MaterialScheme(
        roles: (ColorTheme.named("spotify")?.roles(dark: true)) ?? .seeded(ColorTheme.accent, dark: true, fidelity: true),
        dark: true
    )

    static let defaultLight = MaterialScheme(
        roles: (ColorTheme.named("spotify")?.roles(dark: false)) ?? .seeded(ColorTheme.accent, dark: false, fidelity: true),
        dark: false
    )
}

private struct SchemeKey: EnvironmentKey {
    static let defaultValue = MaterialScheme.defaultDark
}

extension EnvironmentValues {
    var scheme: MaterialScheme {
        get { self[SchemeKey.self] }
        set { self[SchemeKey.self] = newValue }
    }
}

/// A colour theme swatch shown in Appearance settings (`src/theme/Themes.h`).
struct ThemeOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let window: Color
    let page: Color
    let text: Color
    let primary: Color
    let secondary: Color
    let tertiary: Color
}

/// The app chrome's colours (`src/theme/Theme.h`, `src/theme/Theme.cpp`).
@MainActor
@Observable
final class Theme {
    static let accent = Color(ColorTheme.accent)

    private(set) var colors: MaterialScheme
    var dark: Bool { colors.dark }
    private(set) var usingSystemScheme = false
    private(set) var systemSchemePath = ""
    let fontFamily = Appearance.fontFamily
    let monoFontFamily = Appearance.monoFontFamily

    @ObservationIgnored private weak var settings: Settings?
    @ObservationIgnored private var systemDark: Bool
    @ObservationIgnored private var cachedOptionsDark: [ThemeOption]?
    @ObservationIgnored private var cachedOptionsLight: [ThemeOption]?
    @ObservationIgnored var onSchemeChanged: (() -> Void)?

    init(settings: Settings? = nil, systemDark: Bool = true) {
        self.settings = settings
        self.systemDark = systemDark
        let wantDark = Self.resolveDark(mode: settings?.themeMode ?? .system, systemDark: systemDark)
        let source = settings?.themeSource ?? "spotify"
        self.colors = Self.buildScheme(source: source, dark: wantDark)
    }

    func updateSystemColorScheme(_ isDark: Bool) {
        guard systemDark != isDark else { return }
        systemDark = isDark
        reload()
    }

    func reload(settings overrideSettings: Settings? = nil) {
        if let overrideSettings { self.settings = overrideSettings }
        let wantDark = Self.resolveDark(mode: settings?.themeMode ?? .system, systemDark: systemDark)
        let source = settings?.themeSource ?? "spotify"
        let next = Self.buildScheme(source: source, dark: wantDark)
        guard next != colors else { return }
        colors = next
        onSchemeChanged?()
    }

    func refreshSystemScheme() {
        reload()
    }

    /// Every colour source offered in settings, matching `Theme::themeOptions`.
    func themeOptions(_ dark: Bool) -> [ThemeOption] {
        if dark, let cached = cachedOptionsDark { return cached }
        if !dark, let cached = cachedOptionsLight { return cached }

        func option(id: String, name: String, roles: ColorRoles) -> ThemeOption {
            ThemeOption(
                id: id,
                name: name,
                window: Color(roles[.background]),
                page: Color(roles[.surfaceContainerLow]),
                text: Color(roles[.onSurface]),
                primary: Color(roles[.primary]),
                secondary: Color(roles[.secondary]),
                tertiary: Color(roles[.tertiary])
            )
        }

        var options: [ThemeOption] = [
            option(id: "builtin", name: "Material Audio", roles: .seeded(ColorTheme.accent, dark: dark, fidelity: true)),
        ]
        for family in ColorTheme.families {
            options.append(option(id: family.id, name: family.name, roles: family.roles(dark: dark)))
        }
        if dark { cachedOptionsDark = options } else { cachedOptionsLight = options }
        return options
    }

    static func mix(_ a: Color, _ b: Color, _ amountOfA: Double) -> Color {
        Color.mix(a, b, amountOfA)
    }

    static func withAlpha(_ color: Color, _ alpha: Double) -> Color {
        color.withAlpha(alpha)
    }

    private static func resolveDark(mode: ThemeMode, systemDark: Bool) -> Bool {
        switch mode {
        case .light: return false
        case .dark: return true
        case .system: return systemDark
        }
    }

    private static func buildScheme(source: String, dark: Bool) -> MaterialScheme {
        if let family = ColorTheme.named(source) {
            return MaterialScheme(roles: family.roles(dark: dark), dark: dark)
        }
        return MaterialScheme(roles: .seeded(ColorTheme.accent, dark: dark, fidelity: true), dark: dark)
    }
}

/// The playing cover's colours: its palette for visualisers and backdrop, and
/// the Material schemes seeded from it for the player surfaces
/// (`src/theme/PlayerStyle.h`, `src/theme/PlayerStyle.cpp`).
@MainActor
@Observable
final class PlayerStyle {
    private(set) var palette: [Color]
    private(set) var weights: [Double]
    var primary: Color { palette.first ?? Theme.accent }
    var secondary: Color { palette.dropFirst().first ?? primary }
    /// Follows the app's light or dark.
    private(set) var scheme: MaterialScheme
    /// Always dark, for the immersive player.
    private(set) var darkScheme: MaterialScheme
    /// How far the song is, in the immersive player.
    private(set) var progress: ProgressColors

    @ObservationIgnored private let theme: Theme
    @ObservationIgnored private var currentURL: String = ""
    @ObservationIgnored private var onFallback = true
    @ObservationIgnored private var cache: [String: PlayerColors] = [:]
    @ObservationIgnored private var cacheOrder: [String] = []
    @ObservationIgnored private var fallback: PlayerColors
    @ObservationIgnored private var current: PlayerColors
    @ObservationIgnored private var fromColors: PlayerColors
    @ObservationIgnored private var toColors: PlayerColors
    @ObservationIgnored private var fetchTask: Task<Void, Never>?
    @ObservationIgnored private var transitionTask: Task<Void, Never>?

    init(theme: Theme) {
        self.theme = theme
        let initial = PlayerColors(theme: theme.colors.roles, dark: theme.dark)
        self.fallback = initial
        self.current = initial
        self.fromColors = initial
        self.toColors = initial
        self.palette = initial.palette.map(Color.init)
        self.weights = initial.weights
        self.scheme = MaterialScheme(roles: initial.roles, dark: theme.dark)
        self.darkScheme = MaterialScheme(roles: initial.darkRoles, dark: true)
        self.progress = ProgressColors(roles: initial.darkRoles)
    }

    func syncTheme() {
        let dark = theme.dark
        cache.removeAll()
        cacheOrder.removeAll()
        fallback = PlayerColors(theme: theme.colors.roles, dark: dark)
        let target = onFallback ? fallback : toColors.reseeded(dark: dark)
        transitionTask?.cancel()
        transitionTask = nil
        fromColors = target
        toColors = target
        apply(target, dark: dark)
    }

    func updateArtwork(_ url: String?, crossfadeMs: Int = 0) {
        let normalized = url ?? ""
        guard normalized != currentURL else { return }
        currentURL = normalized
        fetchTask?.cancel()
        fetchTask = nil

        guard !normalized.isEmpty else {
            adoptFallback(crossfadeMs: crossfadeMs)
            return
        }
        if let cached = cache[normalized] {
            onFallback = false
            retarget(cached, crossfadeMs: crossfadeMs)
            return
        }

        let dark = theme.dark
        fetchTask = Task { [weak self] in
            guard let weighted = await ArtworkLoader.shared.weightedPalette(normalized) else {
                guard let self, !Task.isCancelled, self.currentURL == normalized else { return }
                self.adoptFallback(crossfadeMs: crossfadeMs)
                return
            }
            let worked = await Task.detached(priority: .userInitiated) {
                PlayerColors(cover: weighted, dark: dark)
            }.value
            guard let self, !Task.isCancelled else { return }
            let nowDark = self.theme.dark
            let target = dark == nowDark ? worked : worked.reseeded(dark: nowDark)
            self.remember(target, for: normalized)
            guard self.currentURL == normalized else { return }
            self.onFallback = false
            self.retarget(target, crossfadeMs: crossfadeMs)
        }
    }

    private func remember(_ colors: PlayerColors, for key: String) {
        if cache[key] == nil {
            cacheOrder.append(key)
            if cacheOrder.count > 128, let oldest = cacheOrder.first {
                cacheOrder.removeFirst()
                cache.removeValue(forKey: oldest)
            }
        }
        cache[key] = colors
    }

    private func adoptFallback(crossfadeMs: Int) {
        onFallback = true
        retarget(fallback, crossfadeMs: crossfadeMs)
    }

    private func retarget(_ target: PlayerColors, crossfadeMs: Int) {
        fromColors = current
        toColors = target
        transitionTask?.cancel()
        let durationMs = max(600, crossfadeMs)
        let duration = Double(durationMs) / 1000.0
        let dark = theme.dark
        let start = ProcessInfo.processInfo.systemUptime

        transitionTask = Task { [weak self] in
            // 30 Hz crossfade step, matching InOutQuad curve of PlayerStyle.cpp.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                let raw = min(1.0, max(0.0, (ProcessInfo.processInfo.systemUptime - start) / duration))
                let eased = raw < 0.5 ? 2 * raw * raw : 1 - pow(-2 * raw + 2, 2) / 2
                let blended = PlayerColors.blended(from: self.fromColors, to: self.toColors, progress: eased)
                self.apply(blended, dark: dark)
                if raw >= 1.0 { return }
            }
        }
    }

    private func apply(_ colors: PlayerColors, dark: Bool) {
        current = colors
        palette = colors.palette.map(Color.init)
        weights = colors.weights
        scheme = MaterialScheme(roles: colors.roles, dark: dark)
        darkScheme = MaterialScheme(roles: colors.darkRoles, dark: true)
        progress = ProgressColors(roles: colors.darkRoles)
    }
}
