// SPDX-License-Identifier: GPL-3.0-or-later
import Observation
import SwiftUI

/// Sub-dialogs triggered from inside scrollable settings pages, hosted over the
/// full `SettingsDialog` so they are never clipped by its scroll view.
@MainActor
@Observable
final class SettingsModalHost {
    var confirmSignOut = false
    var confirmReset = false
}

private struct SettingsModalHostKey: EnvironmentKey {
    static let defaultValue: SettingsModalHost? = nil
}

extension EnvironmentValues {
    var settingsModalHost: SettingsModalHost? {
        get { self[SettingsModalHostKey.self] }
        set { self[SettingsModalHostKey.self] = newValue }
    }
}

private struct SettingsScrollOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Settings, as a sheet over the window rather than a window of its own: the
/// pages down the left, the chosen one beside them, and a search through them
/// all. In a narrow window the pages shrink to their symbols
/// (qml/settings/SettingsDialog.qml).
struct SettingsDialog: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors
    @Environment(\.stillness) private var still

    var onDismiss: (() -> Void)? = nil

    @State private var searchText = ""
    @State private var searchEditing = false
    @State private var highlight = SettingsHighlight()
    @State private var modalHost = SettingsModalHost()
    @State private var contentScrolledDown = false
    @State private var appeared = false
    @State private var closing = false

    init(onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var results: [SettingsSearchResult] {
        SettingsPages.find(query, app: app)
    }

    private var currentDescriptor: SettingsPageDescriptor {
        SettingsPages.descriptor(for: ui.settingsPage)
    }

    var body: some View {
        GeometryReader { window in
            // the reader's size is what the safe area leaves
            let sheetWidth = min(960, max(280, window.size.width - 48))
            let sheetHeight = min(720, max(280, window.size.height - 48))
            let narrow = sheetWidth < 700
            let railWidth: CGFloat = narrow ? 56 : 216

            ZStack {
                colors.scrimOverlay
                    .ignoresSafeArea()
                    .opacity(appeared && !closing ? 1 : 0)
                    .animation(still.performance ? nil : .timingCurve(0.215, 0.61, 0.355, 1, duration: 0.15), value: appeared)
                    .animation(still.performance ? nil : .timingCurve(0.215, 0.61, 0.355, 1, duration: 0.15), value: closing)
                    .onTapGesture {
                        dismiss()
                    }

                sheetBody(
                    sheetWidth: sheetWidth,
                    sheetHeight: sheetHeight,
                    narrow: narrow,
                    railWidth: railWidth
                )
                .frame(width: sheetWidth, height: sheetHeight)
                .background(
                    RoundedRectangle(cornerRadius: Appearance.rounding.veryLarge, style: .circular)
                        .fill(colors.layer0)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Appearance.rounding.veryLarge, style: .circular)
                        .strokeBorder(colors.layer0Border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.veryLarge, style: .circular))
                .animation(still.performance ? nil : .linear(duration: closing ? 0.12 : 0.15)) { view in
                    view.opacity(appeared && !closing ? 1 : 0)
                }
                .animation(still.performance ? nil : (closing ? .linear(duration: 0.12) : Motion.expressiveFastSpatial(0.38))) { view in
                    view.scaleEffect(closing ? 0.97 : (appeared ? 1 : 0.94))
                }

                if modalHost.confirmSignOut {
                    AccountSignOutDialog {
                        modalHost.confirmSignOut = false
                    }
                }
                if modalHost.confirmReset {
                    ResetSettingsDialog {
                        modalHost.confirmReset = false
                    }
                }
            }
            .frame(width: window.size.width, height: window.size.height)
        }
        .environment(\.settingsModalHost, modalHost)
        .onAppear {
            if still.performance {
                appeared = true
            } else {
                Task { @MainActor in
                    await Task.yield()
                    if !closing { appeared = true }
                }
            }
        }
        .background(keyboardShortcuts)
    }

    @ViewBuilder
    private func sheetBody(
        sheetWidth: CGFloat,
        sheetHeight: CGFloat,
        narrow: Bool,
        railWidth: CGFloat
    ) -> some View {
        // each part's width is said outright: a row that would like more than
        // there is has to fold, and never pushes the others past the edge
        let paneWidth = max(120, sheetWidth - 16 - railWidth - 24)
        let headerWidth = paneWidth - 16
        // in a low window the pages move together, so that the last is not cut
        let pages = CGFloat(SettingsPages.allPages.count)
        let railRoom = sheetHeight - 32 - (narrow ? 0 : 48)
        let railItem = min(48, max(40, ((railRoom + 4) / pages - 4).rounded(.down)))

        ScrollViewReader { proxy in
            HStack(alignment: .top, spacing: 0) {
                // Left rail: all settings pages
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        if !narrow {
                            TitleText(tr("Settings"), size: Appearance.fontSize.title, lines: 1)
                                .padding(.leading, 16)
                                .frame(height: 44, alignment: .leading)
                        }

                        ForEach(SettingsPages.allPages) { entry in
                            NavigationItem(
                                entry.title,
                                symbol: entry.symbol,
                                selected: query.isEmpty && ui.settingsPage == entry.name,
                                iconShape: entry.shape,
                                compact: narrow,
                                height: railItem
                            ) {
                                searchText = ""
                                ui.settingsPage = entry.name
                            }
                        }
                    }
                    .frame(width: railWidth, alignment: .leading)
                    .overscrollStretch()
                }
                .frame(width: railWidth, height: max(0, sheetHeight - 32))
                .padding(.leading, 16)
                .padding(.vertical, 16)

                // Right pane: header + page or search results
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        TitleText(
                            query.isEmpty ? currentDescriptor.title : tr("Search Results"),
                            size: Appearance.fontSize.title,
                            lines: 1
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 12)

                        SearchField(
                            text: $searchText,
                            placeholder: tr("Search settings"),
                            editing: $searchEditing
                        ) {
                            if let first = results.first {
                                reveal(first, proxy: proxy)
                            }
                        }
                        .frame(width: min(260, headerWidth * 0.5))
                        .padding(.trailing, 8)

                        IconButton("close", label: tr("Close")) {
                            dismiss()
                        }
                    }
                    .frame(height: 44)
                    .padding(.top, 16)
                    .padding(.trailing, 16)

                    ZStack(alignment: .top) {
                        ScrollView(.vertical, showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 0) {
                                Color.clear
                                    .frame(height: 0)
                                    .id("settingsTopAnchor")
                                    .background(
                                        GeometryReader { geo in
                                            Color.clear.preference(
                                                key: SettingsScrollOffsetKey.self,
                                                value: geo.frame(in: .named("settingsScroller")).minY
                                            )
                                        }
                                    )

                                if query.isEmpty {
                                    SettingsPages(page: ui.settingsPage)
                                        .environment(\.settingsHighlight, highlight)
                                        .modifier(PageArrival(page: ui.settingsPage))
                                        .frame(width: paneWidth - 24, alignment: .leading)
                                        .padding(.bottom, 32)
                                } else {
                                    VStack(alignment: .leading, spacing: 8) {
                                        if !results.isEmpty {
                                            SettingsGroup {
                                                ForEach(results) { item in
                                                    SettingRow(
                                                        text: item.title,
                                                        note: item.place,
                                                        symbol: item.symbol,
                                                        interactive: true,
                                                        action: {
                                                            reveal(item, proxy: proxy)
                                                        }
                                                    )
                                                }
                                            }
                                        } else {
                                            StyledText(
                                                tr("No settings match “%1”.", query),
                                                color: colors.onSurfaceVariant,
                                                lines: nil
                                            )
                                            .multilineTextAlignment(.center)
                                            .frame(maxWidth: .infinity)
                                            .padding(.top, 32)
                                        }
                                    }
                                    .frame(width: paneWidth - 24, alignment: .leading)
                                    .padding(.bottom, 32)
                                }
                            }
                            .frame(width: paneWidth, alignment: .leading)
                            .overscrollStretch()
                        }
                        .coordinateSpace(name: "settingsScroller")
                        .onPreferenceChange(SettingsScrollOffsetKey.self) { minY in
                            let scrolled = minY < -1
                            if scrolled != contentScrolledDown {
                                contentScrolledDown = scrolled
                            }
                        }
                        .onChange(of: ui.settingsPage) { _, _ in
                            proxy.scrollTo("settingsTopAnchor", anchor: .top)
                        }
                        .onChange(of: query) { _, _ in
                            proxy.scrollTo("settingsTopAnchor", anchor: .top)
                        }

                        if contentScrolledDown {
                            LinearGradient(
                                colors: [colors.layer0, colors.layer0.opacity(0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 16)
                            .padding(.trailing, 16)
                            .allowsHitTesting(false)
                        }
                    }
                    .padding(.top, 12)
                    .padding(.bottom, 1)
                }
                .frame(width: paneWidth, alignment: .leading)
                .padding(.leading, 24)
            }
            .frame(width: sheetWidth, height: sheetHeight, alignment: .topLeading)
        }
    }

    private var keyboardShortcuts: some View {
        Group {
            Button("") {
                if modalHost.confirmSignOut {
                    modalHost.confirmSignOut = false
                } else if modalHost.confirmReset {
                    modalHost.confirmReset = false
                } else {
                    dismiss()
                }
            }
            .keyboardShortcut(.escape, modifiers: [])
            Button("") { dismiss() }
                .keyboardShortcut("w", modifiers: .command)
            Button("") { searchEditing = true }
                .keyboardShortcut("f", modifiers: .command)
        }
        .labelsHidden()
        .opacity(0)
        .allowsHitTesting(false)
    }

    private func reveal(_ result: SettingsSearchResult, proxy: ScrollViewProxy) {
        ui.settingsPage = result.page
        searchText = ""
        searchEditing = false
        let targetID = "\(result.page)::\(result.rowKey)"
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            proxy.scrollTo(targetID, anchor: UnitPoint(x: 0.5, y: 0.3))
            highlight = SettingsHighlight(key: targetID, serial: highlight.serial + 1)
        }
    }

    private func dismiss() {
        guard !closing else { return }
        if still.performance {
            finishDismiss()
            return
        }
        closing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            finishDismiss()
        }
    }

    private func finishDismiss() {
        if let onDismiss {
            onDismiss()
        } else if ui.dialog == .settings {
            ui.dialog = nil
        }
    }
}

/// A page arrives from a little below.
private struct PageArrival: ViewModifier {
    @Environment(\.stillness) private var still
    let page: String
    @State private var shown = true
    @State private var settled = true

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: settled ? 0 : 16)
            .onChange(of: page) { _, _ in
                guard !still.performance else { return }
                var at = Transaction()
                at.disablesAnimations = true
                withTransaction(at) {
                    shown = false
                    settled = false
                }
                Task { @MainActor in
                    withAnimation(.easeOut(duration: 0.22)) { shown = true }
                    withAnimation(Motion.emphasizedDecel(0.38)) { settled = true }
                }
            }
    }
}
