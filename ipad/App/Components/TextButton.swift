// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 common button (`qml/components/TextButton.qml`, `contract.md` §6):
/// filled, tonal, outlined, text or elevated, with optional leading symbol,
/// busy spinner, scalloped `WavyPill` edge, compact icon-only mode, and burst.
struct TextButton: View {
    enum Variant {
        case filled
        case tonal
        case outlined
        case text
        case elevated
    }

    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(UiState.self) private var ui

    let text: String
    let variant: Variant
    let symbol: String?
    let busy: Bool
    let wavy: Bool
    let iconOnly: Bool
    let burst: String?
    let compactSize: CGFloat
    let customHeight: CGFloat?
    let customBackground: Color?
    let customHoverBackground: Color?
    let customRippleColor: Color?
    let customLabelColor: Color?
    let action: () -> Void

    @State private var hovered = false
    @State private var pressed = false
    @State private var pressSeen = false
    @State private var pressBeganAt: Date?
    @State private var pressEndedAt: Date?
    @State private var tapBouncing = false
    @State private var tapBounceTask: Task<Void, Never>?
    @State private var centerInRoot: CGPoint = .zero

    private static let tapBounceMs = 150

    init(
        _ text: String,
        variant: Variant = .filled,
        symbol: String? = nil,
        busy: Bool = false,
        wavy: Bool = false,
        iconOnly: Bool = false,
        burst: String? = nil,
        compactSize: CGFloat = 40,
        height: CGFloat? = nil,
        background: Color? = nil,
        hoverBackground: Color? = nil,
        rippleColor: Color? = nil,
        labelColor: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.text = text
        self.variant = variant
        self.symbol = symbol
        self.busy = busy
        self.wavy = wavy
        self.iconOnly = iconOnly
        self.burst = burst
        self.compactSize = compactSize
        self.customHeight = height
        self.customBackground = background
        self.customHoverBackground = hoverBackground
        self.customRippleColor = rippleColor
        self.customLabelColor = labelColor
        self.action = action
    }

    private var resolvedLabelColor: Color {
        if let customLabelColor { return customLabelColor }
        switch variant {
        case .filled: return colors.onPrimary
        case .tonal: return colors.onSecondaryContainer
        case .outlined, .text, .elevated: return colors.primary
        }
    }

    private var restBackground: Color {
        if let customBackground { return customBackground }
        switch variant {
        case .filled: return colors.primary
        case .tonal: return colors.secondaryContainer
        case .elevated: return colors.surfaceContainerLow
        case .outlined, .text: return .clear
        }
    }

    private var hoverBackground: Color {
        if let customHoverBackground { return customHoverBackground }
        switch variant {
        case .filled: return colors.primaryHover
        case .tonal: return colors.secondaryContainerHover
        case .elevated: return colors.layer1Hover
        case .outlined, .text: return colors.primary.opacity(0.08)
        }
    }

    private var rippleColor: Color {
        if let customRippleColor { return customRippleColor }
        switch variant {
        case .filled: return colors.primaryActive
        case .tonal: return colors.secondaryContainerActive
        case .outlined, .text, .elevated: return colors.primary.opacity(0.14)
        }
    }

    private var buttonHeight: CGFloat {
        if let customHeight { return customHeight }
        return iconOnly ? compactSize : 40
    }

    var body: some View {
        let hasSymbol = !(symbol ?? "").isEmpty
        let showsWavy = wavy && !iconOnly
        let engagedPress = pressed || tapBouncing
        let wavyFill = engagedPress ? rippleColor : (hovered ? hoverBackground : restBackground)

        RippleButton(
            radius: Appearance.rounding.full,
            toggled: false,
            background: restBackground,
            ripple: rippleColor,
            bounce: true,
            hoverBackground: hoverBackground,
            rippleEnabled: !showsWavy,
            borderWidth: variant == .outlined ? 1 : 0,
            borderColor: variant == .outlined ? colors.outlineVariant : colors.secondary,
            showBackground: !showsWavy,
            onPress: { down in
                pressed = down
                if down {
                    pressSeen = true
                    pressBeganAt = Date()
                    pressEndedAt = nil
                    tapBounceTask?.cancel()
                    tapBounceTask = nil
                    tapBouncing = false
                } else {
                    pressEndedAt = Date()
                }
            }
        ) {
            if showsWavy && !still.performance {
                let now = Date()
                let seenForTap = pressed || (pressSeen && pressEndedAt.map { now.timeIntervalSince($0) < 0.25 } ?? false)
                let heldMs = seenForTap ? max(0, Int((pressBeganAt.map { now.timeIntervalSince($0) } ?? 0) * 1000)) : 0
                let remainingMs = max(0, Self.tapBounceMs - heldMs)
                if remainingMs >= 16 {
                    tapBounceTask?.cancel()
                    tapBouncing = true
                    tapBounceTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(remainingMs))
                        if !Task.isCancelled { tapBouncing = false }
                    }
                }
            }
            pressSeen = false
            pressBeganAt = nil
            pressEndedAt = nil
            if let burst, !burst.isEmpty {
                ui.burst(burst, at: centerInRoot)
            }
            action()
        } label: {
            ZStack {
                if showsWavy {
                    WavyPill(color: wavyFill, pressed: engagedPress, hovered: hovered)
                        .animation(Motion.animation(Motion.fast, still: still), value: hovered)
                        .animation(Motion.animation(Motion.fast, still: still), value: engagedPress)
                }

                HStack(spacing: 8) {
                    if let symbol, !symbol.isEmpty {
                        Symbol(
                            symbol,
                            size: iconOnly ? min(22, buttonHeight * 0.55) : 18,
                            fill: 1,
                            color: resolvedLabelColor
                        )
                    }
                    if !iconOnly {
                        StyledText(
                            text,
                            size: Appearance.fontSize.small,
                            weight: .semibold,
                            color: resolvedLabelColor,
                            lines: 1
                        )
                    }
                }
                .opacity(busy ? 0 : 1)
                .padding(.leading, iconOnly ? 0 : (hasSymbol ? 16 : 24))
                .padding(.trailing, iconOnly ? 0 : 24)

                if busy {
                    LoadingSpinner(size: 20, color: resolvedLabelColor)
                }
            }
            .frame(minWidth: iconOnly ? compactSize : nil, minHeight: buttonHeight, maxHeight: buttonHeight)
            .frame(width: iconOnly ? compactSize : nil)
        }
        .onHover { hovered = $0 }
        .onDisappear {
            pressed = false
            pressSeen = false
            pressBeganAt = nil
            pressEndedAt = nil
            tapBouncing = false
            tapBounceTask?.cancel()
            tapBounceTask = nil
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { centerInRoot = CGPoint(x: proxy.frame(in: UiState.space).midX, y: proxy.frame(in: UiState.space).midY) }
                    .onChange(of: proxy.frame(in: UiState.space)) { _, rect in
                        centerInRoot = CGPoint(x: rect.midX, y: rect.midY)
                    }
            }
        )
        .accessibilityLabel(text)
        .help(iconOnly ? text : "")
    }
}
