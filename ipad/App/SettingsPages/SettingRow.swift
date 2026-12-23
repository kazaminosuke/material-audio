// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Search-reveal target communicated from `SettingsDialog` down to `SettingRow`
/// so a chosen search result scrolls into view and flashes briefly.
struct SettingsHighlight: Equatable {
    var key: String = ""
    var serial: Int = 0
}

private struct SettingsHighlightKey: EnvironmentKey {
    static let defaultValue = SettingsHighlight()
}

private struct SettingsPageIDKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    var settingsHighlight: SettingsHighlight {
        get { self[SettingsHighlightKey.self] }
        set { self[SettingsHighlightKey.self] = newValue }
    }

    var settingsPageID: String {
        get { self[SettingsPageIDKey.self] }
        set { self[SettingsPageIDKey.self] = newValue }
    }
}

/// Lays out a row's title/note beside its right-hand control, or drops the
/// control underneath when there is not enough room (SettingRow.qml lines 58–66).
private struct SettingHeadLayout: Layout {
    let hasLabels: Bool
    let hasControl: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        if hasLabels && hasControl && subviews.count >= 2 {
            let labels = subviews[0]
            let control = subviews[1]
            let labelsIdeal = labels.sizeThatFits(.unspecified)
            let controlIdeal = control.sizeThatFits(.unspecified)
            let stacked = controlIdeal.width > 0 && min(labelsIdeal.width, 240) + 16 + controlIdeal.width > width
            if stacked {
                let labelSize = labels.sizeThatFits(ProposedViewSize(width: width, height: nil))
                let controlSize = control.sizeThatFits(ProposedViewSize(width: width, height: nil))
                let gap: CGFloat = labelSize.height > 0 && controlSize.height > 0 ? 10 : 0
                return CGSize(width: width, height: labelSize.height + gap + controlSize.height)
            } else {
                let controlSize = control.sizeThatFits(ProposedViewSize(width: min(controlIdeal.width, width), height: nil))
                let labelWidth = max(0, width - controlSize.width - 16)
                let labelSize = labels.sizeThatFits(ProposedViewSize(width: labelWidth, height: nil))
                return CGSize(width: width, height: max(labelSize.height, controlSize.height))
            }
        }
        guard let only = subviews.first else { return CGSize(width: width, height: 0) }
        let size = only.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width
        if hasLabels && hasControl && subviews.count >= 2 {
            let labels = subviews[0]
            let control = subviews[1]
            let labelsIdeal = labels.sizeThatFits(.unspecified)
            let controlIdeal = control.sizeThatFits(.unspecified)
            let stacked = controlIdeal.width > 0 && min(labelsIdeal.width, 240) + 16 + controlIdeal.width > width
            if stacked {
                let labelSize = labels.sizeThatFits(ProposedViewSize(width: width, height: nil))
                let controlSize = control.sizeThatFits(ProposedViewSize(width: width, height: nil))
                let gap: CGFloat = labelSize.height > 0 && controlSize.height > 0 ? 10 : 0
                labels.place(
                    at: CGPoint(x: bounds.minX, y: bounds.minY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: labelSize.height)
                )
                control.place(
                    at: CGPoint(x: bounds.minX, y: bounds.minY + labelSize.height + gap),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: width, height: controlSize.height)
                )
            } else {
                let controlSize = control.sizeThatFits(ProposedViewSize(width: min(controlIdeal.width, width), height: nil))
                let labelWidth = max(0, width - controlSize.width - 16)
                let labelSize = labels.sizeThatFits(ProposedViewSize(width: labelWidth, height: nil))
                labels.place(
                    at: CGPoint(x: bounds.minX, y: bounds.midY),
                    anchor: .leading,
                    proposal: ProposedViewSize(width: labelWidth, height: labelSize.height)
                )
                control.place(
                    at: CGPoint(x: bounds.maxX, y: bounds.midY),
                    anchor: .trailing,
                    proposal: ProposedViewSize(width: controlSize.width, height: controlSize.height)
                )
            }
            return
        }
        guard let only = subviews.first else { return }
        let size = only.sizeThatFits(ProposedViewSize(width: width, height: nil))
        only.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: width, height: size.height)
        )
    }
}

/// One row of a group of settings (Material 3's expressive list item): an
/// optional symbol, the setting's name with what it does beneath, its control
/// at the right, and anything wider under them (qml/settings/SettingRow.qml).
struct SettingRow<Control: View, Below: View>: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still
    @Environment(\.isEnabled) private var environmentEnabled
    @Environment(\.settingsGroupContext) private var group
    @Environment(\.settingsHighlight) private var highlight
    @Environment(\.settingsPageID) private var pageID

    let text: String
    let note: String
    let symbol: String
    let keywords: String
    let available: Bool
    let interactive: Bool
    let enabled: Bool
    let rowKey: String?
    let action: (() -> Void)?
    private let hasControl: Bool
    private let hasBelow: Bool
    private let control: Control
    private let below: Below

    @State private var rowID = UUID()
    @State private var flashOpacity: Double = 0
    @State private var flashTask: Task<Void, Never>?

    init(
        text: String = "",
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        interactive: Bool = false,
        enabled: Bool = true,
        rowKey: String? = nil,
        action: (() -> Void)? = nil,
        @ViewBuilder control: () -> Control,
        @ViewBuilder content: () -> Below
    ) {
        self.text = text
        self.note = note
        self.symbol = symbol
        self.keywords = keywords
        self.available = available
        self.interactive = interactive
        self.enabled = enabled
        self.rowKey = rowKey
        self.action = action
        self.hasControl = Control.self != EmptyView.self
        self.hasBelow = Below.self != EmptyView.self
        self.control = control()
        self.below = content()
    }

    private var effectiveEnabled: Bool { enabled && environmentEnabled }
    private var leads: Bool { group?.firstID == nil || group?.firstID == rowID }
    private var trails: Bool { group?.lastID == nil || group?.lastID == rowID }
    private var topRadius: CGFloat { leads ? Appearance.rounding.normal + 3 : Appearance.rounding.unsharpenMore }
    private var bottomRadius: CGFloat { trails ? Appearance.rounding.normal + 3 : Appearance.rounding.unsharpenMore }
    private var inset: CGFloat { 16 }
    private var labelX: CGFloat { inset + (symbol.isEmpty ? 0 : 24 + 16) }
    private var effectiveKey: String {
        let base = rowKey ?? text
        return pageID.isEmpty ? base : "\(pageID)::\(base)"
    }

    private var rowShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        )
    }

    private var hasHead: Bool { !text.isEmpty || hasControl }

    var body: some View {
        if available {
            ZStack {
                rowShape
                    .fill(colors.layer1)

                if interactive {
                    RippleButton(
                        radius: 0,
                        background: .clear,
                        bounce: false
                    ) {
                        if effectiveEnabled {
                            action?()
                        }
                    } label: {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .clipShape(rowShape)
                    .disabled(!effectiveEnabled)
                    .accessibilityLabel(text)
                    .accessibilityHint(note)
                }

                if flashOpacity > 0 {
                    rowShape
                        .fill(colors.secondaryContainer)
                        .opacity(flashOpacity)
                        .allowsHitTesting(false)
                }

                VStack(alignment: .leading, spacing: hasHead && hasBelow ? 8 : 0) {
                    if hasHead {
                        HStack(alignment: .center, spacing: 16) {
                            if !symbol.isEmpty {
                                Symbol(symbol, size: 24, color: colors.onSurfaceVariant)
                                    .frame(width: 24, height: 24)
                                    .allowsHitTesting(false)
                            }
                            SettingHeadLayout(hasLabels: !text.isEmpty, hasControl: hasControl) {
                                if !text.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        StyledText(text, lines: nil)
                                        if !note.isEmpty {
                                            StyledText(
                                                note,
                                                size: Appearance.fontSize.smaller,
                                                color: colors.onSurfaceVariant,
                                                lines: nil
                                            )
                                            .lineSpacing(Appearance.fontSize.smaller * (1.15 - 1))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .allowsHitTesting(false)
                                }
                                if hasControl {
                                    HStack(spacing: 8) {
                                        control
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        }
                        .padding(.leading, inset)
                        .padding(.trailing, inset)
                    }

                    if hasBelow {
                        VStack(alignment: .leading, spacing: 8) {
                            below
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, labelX)
                        .padding(.trailing, inset)
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(effectiveEnabled ? 1 : 0.38)
            .disabled(!enabled)
            .id(effectiveKey)
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: SettingsGroupRowPositions.self,
                        value: group.map { [$0.groupID: [rowID: proxy.frame(in: .named($0.groupID)).minY]] } ?? [:]
                    )
                }
            )
            .onChange(of: highlight.serial) { _, _ in
                if !highlight.key.isEmpty && highlight.key == effectiveKey {
                    flash()
                }
            }
            .onDisappear {
                flashTask?.cancel()
            }
        }
    }

    private func flash() {
        flashTask?.cancel()
        flashTask = Task { @MainActor in
            if still.performance {
                flashOpacity = 1
                try? await Task.sleep(for: .milliseconds(700))
                if !Task.isCancelled { flashOpacity = 0 }
                return
            }
            withAnimation(.easeOut(duration: 0.16)) {
                flashOpacity = 1
            }
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.7)) {
                flashOpacity = 0
            }
        }
    }
}

extension SettingRow where Control == EmptyView {
    init(
        text: String = "",
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        interactive: Bool = false,
        enabled: Bool = true,
        rowKey: String? = nil,
        action: (() -> Void)? = nil,
        @ViewBuilder content: () -> Below
    ) {
        self.init(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            interactive: interactive,
            enabled: enabled,
            rowKey: rowKey,
            action: action,
            control: { EmptyView() },
            content: content
        )
    }
}

extension SettingRow where Below == EmptyView {
    init(
        text: String = "",
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        interactive: Bool = false,
        enabled: Bool = true,
        rowKey: String? = nil,
        action: (() -> Void)? = nil,
        @ViewBuilder control: () -> Control
    ) {
        self.init(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            interactive: interactive,
            enabled: enabled,
            rowKey: rowKey,
            action: action,
            control: control,
            content: { EmptyView() }
        )
    }
}

extension SettingRow where Control == EmptyView, Below == EmptyView {
    init(
        text: String = "",
        note: String = "",
        symbol: String = "",
        keywords: String = "",
        available: Bool = true,
        interactive: Bool = false,
        enabled: Bool = true,
        rowKey: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.init(
            text: text,
            note: note,
            symbol: symbol,
            keywords: keywords,
            available: available,
            interactive: interactive,
            enabled: enabled,
            rowKey: rowKey,
            action: action,
            control: { EmptyView() },
            content: { EmptyView() }
        )
    }
}
