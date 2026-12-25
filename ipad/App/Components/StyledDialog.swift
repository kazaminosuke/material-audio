// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Material 3 modal dialog over a scrim (`qml/components/StyledDialog.qml`, `contract.md` §6):
/// headline with optional `ShapeIcon`, body, extra content, and right-aligned
/// buttons where the first button in `buttons` is right-most.
struct StyledDialog<Content: View, Buttons: View>: View {
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    let headline: String
    let symbol: String
    let iconShape: String
    let bodyText: String
    let width: CGFloat
    let contentPadding: CGFloat
    /// A touch beside a dialog that is written in is no wish to lose the words.
    let outsideCloses: Bool
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons

    @State private var shown = false
    @State private var dismissing = false
    @State private var contentHeight: CGFloat = .infinity
    @State private var contentRoom: CGFloat = .infinity

    init(
        _ headline: String,
        symbol: String = "",
        iconShape: String = "cookie9",
        body: String = "",
        width: CGFloat = 440,
        contentPadding: CGFloat = 24,
        outsideCloses: Bool = true,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder buttons: @escaping () -> Buttons
    ) {
        self.headline = headline
        self.symbol = symbol
        self.iconShape = iconShape
        self.bodyText = body
        self.width = width
        self.contentPadding = contentPadding
        self.outsideCloses = outsideCloses
        self.onDismiss = onDismiss
        self.content = content
        self.buttons = buttons
    }

    var body: some View {
        GeometryReader { proxy in
            let maxDialogWidth = min(width, max(240, proxy.size.width - 48))
            // over a keyboard it needs what room there is
            let maxDialogHeight = max(200, proxy.size.height - (proxy.size.height < 480 ? 16 : 48))
            ZStack {
                colors.scrimOverlay
                    .ignoresSafeArea()
                    .opacity(shown ? 1 : 0)
                    .animation(Motion.animation(.timingCurve(0.215, 0.61, 0.355, 1, duration: shown ? 0.150 : 0.120), still: still), value: shown)
                    .onTapGesture {
                        if outsideCloses {
                            dismiss()
                        } else {
                            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        }
                    }

                CappedHeight(maximum: maxDialogHeight) {
                    VStack(alignment: .leading, spacing: 16) {
                        if !headline.isEmpty {
                            HStack(alignment: .center, spacing: 12) {
                                if !symbol.isEmpty {
                                    ShapeIcon(symbol, shape: iconShape, size: 40, iconSize: 21)
                                }
                                TitleText(headline, size: Appearance.fontSize.huge, color: colors.onSurface, lines: nil)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        if !bodyText.isEmpty {
                            StyledText(bodyText, color: colors.onSurfaceVariant, lines: nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if Content.self != EmptyView.self {
                            // over a keyboard there may be less room than it needs
                            ScrollView(.vertical) {
                                VStack(alignment: .leading, spacing: 12) {
                                    content()
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(heightReader($contentHeight))
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .scrollDismissesKeyboard(.interactively)
                            .scrollClipDisabled(contentRoom >= contentHeight - 0.5)
                            .frame(maxHeight: contentHeight)
                            .background(heightReader($contentRoom))
                        }

                        RightToLeftRow(spacing: 8) {
                            buttons()
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, 8)
                    }
                    .padding(contentPadding)
                }
                .frame(width: maxDialogWidth)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .circular)
                        .fill(colors.surfaceContainerHigh)
                )
                .animation(Motion.animation(.linear(duration: shown ? 0.150 : 0.120), still: still)) { view in
                    view.opacity(shown ? 1 : 0)
                }
                .animation(Motion.animation(Motion.expressiveFastSpatial(0.350), still: still)) { view in
                    // going, it only fades
                    view.scaleEffect(shown || dismissing ? 1 : 0.9)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .onAppear {
            if still.performance {
                shown = true
            } else {
                Task { @MainActor in
                    await Task.yield()
                    if !dismissing { shown = true }
                }
            }
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
    }

    private func heightReader(_ height: Binding<CGFloat>) -> some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { height.wrappedValue = geo.size.height }
                .onChange(of: geo.size.height) { _, next in height.wrappedValue = next }
        }
    }

    private func dismiss() {
        guard !dismissing else { return }
        dismissing = true
        if still.performance {
            onDismiss()
            return
        }
        shown = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            onDismiss()
        }
    }
}

extension StyledDialog where Content == EmptyView {
    init(
        _ headline: String,
        symbol: String = "",
        iconShape: String = "cookie9",
        body: String = "",
        width: CGFloat = 440,
        contentPadding: CGFloat = 24,
        onDismiss: @escaping () -> Void,
        @ViewBuilder buttons: @escaping () -> Buttons
    ) {
        self.init(
            headline,
            symbol: symbol,
            iconShape: iconShape,
            body: body,
            width: width,
            contentPadding: contentPadding,
            onDismiss: onDismiss,
            content: { EmptyView() },
            buttons: buttons
        )
    }
}

/// Places children from right to left (first child right-most) without flipping
/// their internal text or icon layout direction, matching `StyledDialog.qml`.
/// Those the row has no room for go below it.
private struct RightToLeftRow: Layout {
    var spacing: CGFloat = 8

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arranged(_ subviews: Subviews, in width: CGFloat) -> [Row] {
        var rows: [Row] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            var row = Row()
            if let last = rows.last, last.width + spacing + size.width <= width + 0.5 { row = rows.removeLast() }
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append((index: index, size: size))
            rows.append(row)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arranged(subviews, in: proposal.width ?? .infinity)
        var height: CGFloat = 0
        var widest: CGFloat = 0
        for row in rows {
            height += (height > 0 ? spacing : 0) + row.height
            widest = max(widest, row.width)
        }
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var top = bounds.minY
        for row in arranged(subviews, in: bounds.width) {
            var rightEdge = bounds.maxX
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: rightEdge - item.size.width, y: top + (row.height - item.size.height) / 2),
                    proposal: ProposedViewSize(item.size)
                )
                rightEdge -= item.size.width + spacing
            }
            top += row.height + spacing
        }
    }
}
