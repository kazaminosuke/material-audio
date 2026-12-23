// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 icon button (`qml/components/IconButton.qml`, `contract.md` §6).
struct IconButton: View {
    enum Variant {
        case standard
        case filled
        case tonal
        case outlined
    }

    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(UiState.self) private var ui

    let symbol: String
    let label: String
    let variant: Variant
    let size: CGFloat
    let iconSize: CGFloat
    let toggled: Bool
    let alwaysFilled: Bool
    let color: Color?
    let burst: String?
    let customBackground: Color?
    let customBorder: Color?
    let customHoverBackground: Color?
    let customRippleColor: Color?
    let autoRepeat: Bool
    let action: () -> Void

    @State private var centerInRoot: CGPoint = .zero

    init(
        _ symbol: String,
        label: String,
        variant: Variant = .standard,
        size: CGFloat = 40,
        iconSize: CGFloat = 24,
        toggled: Bool = false,
        alwaysFilled: Bool = false,
        color: Color? = nil,
        burst: String? = nil,
        background: Color? = nil,
        border: Color? = nil,
        hoverBackground: Color? = nil,
        rippleColor: Color? = nil,
        autoRepeat: Bool = false,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.label = label
        self.variant = variant
        self.size = size
        self.iconSize = iconSize
        self.toggled = toggled
        self.alwaysFilled = alwaysFilled
        self.color = color
        self.burst = burst
        self.customBackground = background
        self.customBorder = border
        self.customHoverBackground = hoverBackground
        self.customRippleColor = rippleColor
        self.autoRepeat = autoRepeat
        self.action = action
    }

    private var resolvedIconColor: Color {
        if let color { return color }
        switch variant {
        case .filled:
            return colors.onPrimary
        case .tonal:
            return toggled ? colors.onSecondaryContainer : colors.onSurfaceVariant
        case .standard, .outlined:
            return toggled ? colors.primary : colors.onSurfaceVariant
        }
    }

    private var restBackground: Color {
        if let customBackground { return customBackground }
        switch variant {
        case .filled:
            return colors.primary
        case .tonal:
            return toggled ? colors.secondaryContainer : colors.surfaceContainerHighest
        case .standard, .outlined:
            return .clear
        }
    }

    private var restHoverBackground: Color {
        if let customHoverBackground { return customHoverBackground }
        switch variant {
        case .filled:
            return colors.primaryHover
        case .tonal:
            return toggled ? colors.secondaryContainerHover : colors.surfaceContainerHighestHover
        case .standard, .outlined:
            return colors.layer1Hover
        }
    }

    private var pressRippleColor: Color {
        customRippleColor ?? (variant == .filled ? colors.primaryActive : colors.layer1Active)
    }

    private var restRadius: CGFloat {
        variant == .standard ? Appearance.rounding.full : size / 2
    }

    private var pressedRadius: CGFloat {
        variant == .standard ? restRadius : (size >= 56 ? 12 : 8)
    }

    var body: some View {
        let hasBorder = customBorder != nil || (variant == .outlined && !toggled)
        RippleButton(
            radius: restRadius,
            toggled: toggled,
            background: restBackground,
            toggledBackground: (variant == .standard || variant == .outlined) ? (customBackground ?? .clear) : restBackground,
            ripple: pressRippleColor,
            bounce: true,
            pressedRadius: pressedRadius,
            hoverBackground: restHoverBackground,
            toggledHoverBackground: (variant == .standard || variant == .outlined) ? colors.layer1Hover : restHoverBackground,
            toggledRipple: pressRippleColor,
            borderWidth: hasBorder ? 1 : 0,
            borderColor: customBorder ?? (variant == .outlined ? colors.outlineVariant : colors.secondary)
        ) {
            if let burst, !burst.isEmpty {
                ui.burst(burst, at: centerInRoot)
            }
            action()
        } label: {
            Symbol(symbol, size: iconSize, fill: (alwaysFilled || toggled) ? 1 : 0, color: resolvedIconColor)
                .frame(width: size, height: size)
                .animation(Motion.animation(Motion.fast, still: still), value: toggled)
        }
        .frame(width: size, height: size)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { centerInRoot = CGPoint(x: proxy.frame(in: UiState.space).midX, y: proxy.frame(in: UiState.space).midY) }
                    .onChange(of: proxy.frame(in: UiState.space)) { _, rect in
                        centerInRoot = CGPoint(x: rect.midX, y: rect.midY)
                    }
            }
        )
        .modifier(AutoRepeatModifier(enabled: autoRepeat, action: action))
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct AutoRepeatModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    @State private var repeatTask: Task<Void, Never>?
    @GestureState private var isPressing = false

    func body(content: Content) -> some View {
        if enabled {
            content
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.35)
                        .onEnded { _ in
                            if isPressing { startRepeating() }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isPressing) { _, state, _ in state = true }
                        .onEnded { _ in stopRepeating() }
                )
                .onChange(of: isPressing) { _, pressing in
                    if !pressing { stopRepeating() }
                }
                .onDisappear { stopRepeating() }
        } else {
            content
        }
    }

    private func startRepeating() {
        repeatTask?.cancel()
        repeatTask = Task { @MainActor in
            while !Task.isCancelled {
                action()
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
    }

    private func stopRepeating() {
        repeatTask?.cancel()
        repeatTask = nil
    }
}
