// SPDX-License-Identifier: GPL-3.0-or-later
import CMaterialColor
import Foundation

/// The colours Material 3 defines, in the order of the PC app's
/// MaterialScheme::Role.
public enum ColorRole: Int, CaseIterable, Sendable {
    case background, onBackground, surface, surfaceDim, surfaceBright, surfaceContainerLowest, surfaceContainerLow,
         surfaceContainer, surfaceContainerHigh, surfaceContainerHighest, onSurface, surfaceVariant, onSurfaceVariant,
         inverseSurface, inverseOnSurface, outline, outlineVariant, shadow, scrim, surfaceTint, primary, onPrimary,
         primaryContainer, onPrimaryContainer, inversePrimary, secondary, onSecondary, secondaryContainer,
         onSecondaryContainer, tertiary, onTertiary, tertiaryContainer, onTertiaryContainer, error, onError,
         errorContainer, onErrorContainer, primaryFixed, primaryFixedDim, onPrimaryFixed, onPrimaryFixedVariant,
         secondaryFixed, secondaryFixedDim, onSecondaryFixed, onSecondaryFixedVariant, tertiaryFixed, tertiaryFixedDim,
         onTertiaryFixed, onTertiaryFixedVariant
}

/// The layer, hover and pressed colours end4 derives from the roles, in the
/// order of MaterialScheme::Derived.
public enum DerivedColor: Int, CaseIterable, Sendable {
    case subtext, layer0, onLayer0, layer0Hover, layer0Active, layer0Border, layer1, onLayer1, onLayer1Inactive,
         layer1Hover, layer1Active, layer2, onLayer2, layer2Hover, layer2Active, layer2Disabled, onLayer2Disabled,
         layer3, onLayer3, layer3Hover, layer3Active, layer4, onLayer4, layer4Hover, layer4Active, primaryHover,
         primaryActive, primaryContainerHover, primaryContainerActive, secondaryHover, secondaryActive,
         secondaryContainerHover, secondaryContainerActive, tertiaryHover, tertiaryActive, tertiaryContainerHover,
         tertiaryContainerActive, surfaceContainerHighestHover, surfaceContainerHighestActive, tooltip, onTooltip,
         scrimOverlay, shadowColor, errorHover, errorActive, errorContainerHover, errorContainerActive
}

/// One Material 3 colour scheme's roles (src/theme/MaterialScheme.cpp).
public struct ColorRoles: Hashable, Sendable {
    private var values: [ColorValue]

    public init() { values = Array(repeating: .black, count: ColorRole.allCases.count) }

    public subscript(_ role: ColorRole) -> ColorValue {
        get { values[role.rawValue] }
        set { values[role.rawValue] = newValue }
    }

    /// The roles built from a seed colour. `fidelity` keeps the seed's own
    /// chroma, as a cover's schemes do; without, the scheme is tonal spot. It
    /// takes tens of milliseconds, so keep it off the main thread.
    public static func seeded(_ seed: ColorValue, dark: Bool, fidelity: Bool) -> ColorRoles {
        var colors = [UInt32](repeating: 0, count: ColorRole.allCases.count)
        material_scheme_roles(seed.argb, dark ? 1 : 0, fidelity ? 1 : 0, &colors)
        var roles = ColorRoles()
        roles.values = colors.map(ColorValue.init)
        roles.sanitize(dark: dark)
        return roles
    }

    /// Tames extreme surface tinting and neon accent chroma on seeded schemes
    /// while preserving WCAG legibility across immersive dialogs and controls.
    private mutating func sanitize(dark: Bool) {
        func capSaturation(_ role: ColorRole, limit: Double, yellowGreenLimit: Double? = nil,
                           lightnessRange: ClosedRange<Double>? = nil) {
            let value = self[role]
            let (h, s, l) = value.hsl
            let isYellowGreen = h >= 45 && h <= 115
            let maxS = isYellowGreen ? (yellowGreenLimit ?? limit) : limit
            let nextS = min(s, maxS)
            let nextL = lightnessRange.map { min(max(l, $0.lowerBound), $0.upperBound) } ?? l
            if abs(nextS - s) > 1e-4 || abs(nextL - l) > 1e-4 {
                self[role] = ColorValue(hue: h, saturation: nextS, lightness: nextL, alpha: value.alphaUnit)
            }
        }

        func ensureContrast(_ foreground: ColorRole, on background: ColorRole, minimum: Double) {
            let bg = self[background]
            let fg = self[foreground]
            guard ColorValue.contrast(fg, bg) < minimum else { return }
            let target: ColorValue = ColorValue.contrast(.white, bg) >= ColorValue.contrast(.black, bg) ? .white : .black
            var t = 0.1
            while t <= 1.0001 {
                let candidate = ColorValue.mix(target, fg, min(t, 1.0))
                if ColorValue.contrast(candidate, bg) >= minimum {
                    self[foreground] = candidate
                    return
                }
                t += 0.1
            }
            self[foreground] = target
        }

        if dark {
            let darkSurfaces: [ColorRole] = [
                .background, .surface, .surfaceDim, .surfaceBright,
                .surfaceContainerLowest, .surfaceContainerLow, .surfaceContainer,
                .surfaceContainerHigh, .surfaceContainerHighest, .surfaceVariant
            ]
            for role in darkSurfaces {
                capSaturation(role, limit: 0.16, yellowGreenLimit: 0.12)
            }
            for role in [ColorRole.primary, .secondary, .tertiary] {
                capSaturation(role, limit: 0.68, yellowGreenLimit: 0.58, lightnessRange: 0.64 ... 0.86)
            }
            for role in [ColorRole.primaryContainer, .secondaryContainer, .tertiaryContainer] {
                capSaturation(role, limit: 0.48, yellowGreenLimit: 0.38)
            }
        } else {
            for role in [ColorRole.primary, .secondary, .tertiary] {
                capSaturation(role, limit: 0.72, yellowGreenLimit: 0.62)
            }
        }

        ensureContrast(.onBackground, on: .background, minimum: 7.0)
        ensureContrast(.onSurface, on: .surface, minimum: 7.0)
        ensureContrast(.onSurface, on: .surfaceContainerLow, minimum: 7.0)
        ensureContrast(.onSurface, on: .surfaceContainerHigh, minimum: 7.0)
        ensureContrast(.onSurfaceVariant, on: .surfaceContainerLow, minimum: 4.5)
        ensureContrast(.onSurfaceVariant, on: .surfaceContainerHigh, minimum: 4.5)
        ensureContrast(.onPrimary, on: .primary, minimum: 4.5)
        ensureContrast(.onPrimaryContainer, on: .primaryContainer, minimum: 4.5)
        ensureContrast(.onSecondary, on: .secondary, minimum: 4.5)
        ensureContrast(.onSecondaryContainer, on: .secondaryContainer, minimum: 4.5)
        ensureContrast(.onTertiary, on: .tertiary, minimum: 4.5)
        ensureContrast(.onTertiaryContainer, on: .tertiaryContainer, minimum: 4.5)
    }

    /// From one scheme to another, `progress` from 0 to 1.
    public static func blended(from: ColorRoles, to: ColorRoles, progress: Double) -> ColorRoles {
        var roles = to
        for index in roles.values.indices {
            roles.values[index] = .mix(to.values[index], from.values[index], progress)
        }
        return roles
    }

    /// Every DerivedColor, in order.
    public func derived() -> [ColorValue] {
        func mix(_ a: ColorRole, _ b: ColorRole, _ amount: Double) -> ColorValue { .mix(self[a], self[b], amount) }
        let layer1Hover = mix(.surfaceContainerLow, .onSurfaceVariant, 0.92)
        let layer1Active = mix(.surfaceContainerLow, .onSurfaceVariant, 0.85)
        func hover(_ role: ColorRole, _ amount: Double) -> ColorValue { .mix(self[role], layer1Hover, amount) }
        func active(_ role: ColorRole, _ amount: Double) -> ColorValue { .mix(self[role], layer1Active, amount) }
        var colors: [ColorValue] = []
        colors.reserveCapacity(DerivedColor.allCases.count)
        colors += [self[.outline], self[.background], self[.onBackground],
                   mix(.background, .onBackground, 0.9), mix(.background, .onBackground, 0.8),
                   mix(.outlineVariant, .background, 0.4)]
        colors += [self[.surfaceContainerLow], self[.onSurfaceVariant],
                   mix(.onSurfaceVariant, .surfaceContainerLow, 0.45), layer1Hover, layer1Active]
        colors += [self[.surfaceContainer], self[.onSurface],
                   mix(.surfaceContainer, .onSurface, 0.9), mix(.surfaceContainer, .onSurface, 0.8),
                   mix(.surfaceContainer, .background, 0.8), mix(.onSurface, .background, 0.4)]
        colors += [self[.surfaceContainerHigh], self[.onSurface],
                   mix(.surfaceContainerHigh, .onSurface, 0.9), mix(.surfaceContainerHigh, .onSurface, 0.8)]
        colors += [self[.surfaceContainerHighest], self[.onSurface],
                   mix(.surfaceContainerHighest, .onSurface, 0.9), mix(.surfaceContainerHighest, .onSurface, 0.8)]
        colors += [hover(.primary, 0.87), active(.primary, 0.7),
                   mix(.primaryContainer, .onPrimaryContainer, 0.9), mix(.primaryContainer, .onPrimaryContainer, 0.8)]
        colors += [hover(.secondary, 0.85), active(.secondary, 0.4),
                   mix(.secondaryContainer, .onSecondaryContainer, 0.9),
                   mix(.secondaryContainer, .onSecondaryContainer, 0.54)]
        colors += [hover(.tertiary, 0.85), active(.tertiary, 0.4),
                   mix(.tertiaryContainer, .onTertiaryContainer, 0.9), active(.tertiaryContainer, 0.54)]
        colors += [mix(.surfaceContainerHighest, .onSurface, 0.95), mix(.surfaceContainerHighest, .onSurface, 0.85),
                   self[.inverseSurface], self[.inverseOnSurface],
                   self[.scrim].withAlpha(0.5), self[.shadow].withAlpha(0.3)]
        colors += [hover(.error, 0.85), active(.error, 0.7),
                   mix(.errorContainer, .onErrorContainer, 0.9), mix(.errorContainer, .onErrorContainer, 0.7)]
        return colors
    }
}
