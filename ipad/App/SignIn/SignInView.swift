// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// YouTube Music sign-in dialog (`UiState.Dialog.signIn`).
/// Offers two paths:
/// 1. In-app Google sign-in via non-persistent `WKWebView` (with Universal Links
///    suppressed so pressing "Next" stays inside Material Audio).
/// 2. One-time encrypted PC -> iPad session handoff (`PCLink`), needed when
///    using passkeys / hardware security keys or if Google refuses embedded sign-in.
struct SignInView: View {
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    @State private var flow = SignInFlow()
    /// the service's answer about the session of this attempt is here
    @State private var checked = false

    /// The answer may come after this was closed, over another dialog.
    private func signedIn() {
        guard onDismiss != nil || ui.dialog == .signIn else { return }
        dismissDialog()
    }

    private func dismissDialog() {
        app.pc.clearProblem()
        if let onDismiss {
            onDismiss()
        } else {
            ui.dismissDialog()
        }
    }

    var body: some View {
        Group {
            if flow.step == .choice {
                choiceDialog
            } else {
                webSignInModal
            }
        }
        .task {
            await app.pc.refresh()
        }
        .task(id: flow.patience) {
            guard let wait = flow.patience else { return }
            do {
                try await Task.sleep(for: wait)
                flow.gaveUp()
            } catch {}
        }
    }

    // MARK: - Step 1: Choice (iPad Web Sign-In vs Encrypted PC Handoff)

    private var choiceDialog: some View {
        StyledDialog(
            tr("Sign in to YouTube Music"),
            symbol: "account_circle",
            iconShape: "clover4",
            body: tr("Sign in on this iPad with your password, or receive your paired PC’s sign-in when using a passkey or security key. Only the session cookies are kept in this iPad’s Keychain."),
            width: 540,
            outsideCloses: false,
            onDismiss: dismissDialog
        ) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        ShapeIcon("login", shape: "cookie9", size: 36, iconSize: 19)
                        VStack(alignment: .leading, spacing: 2) {
                            StyledText(
                                tr("Sign in on this iPad"),
                                size: Appearance.fontSize.normal,
                                weight: .semibold,
                                lines: nil
                            )
                            StyledText(
                                tr("Opens Google’s sign-in page inside Material Audio. Best for password and two-step verification."),
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: nil
                            )
                        }
                    }

                    TextButton(tr("Open sign-in page"), variant: .filled, symbol: "login") {
                        flow.begin()
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular)
                        .fill(colors.layer1)
                )

                PCHandoffView {
                    signedIn()
                }
            }
        } buttons: {
            TextButton(tr("Cancel"), variant: .text) {
                dismissDialog()
            }
        }
    }

    // MARK: - Step 2: Embedded Google Sign-In Page & States

    private var webSignInModal: some View {
        GeometryReader { proxy in
            let modalWidth = min(680, max(320, proxy.size.width - 48))
            // over a keyboard its header has to stay in reach
            let modalHeight = min(760, max(240, proxy.size.height - (proxy.size.height < 520 ? 16 : 64)))

            ZStack {
                colors.scrimOverlay
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    // a touch beside the page is no wish to begin again
                    .onTapGesture {}

                VStack(spacing: 0) {
                    headerBar
                    Divider().overlay(colors.outlineVariant.opacity(0.6))

                    if flow.step == .page, let advice = flow.advice {
                        adviceBanner(advice)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                    }

                    ZStack {
                        if flow.step == .page || flow.step == .arriving {
                            WebSignInSheet(flow: flow) { session in
                                checked = false
                                Task {
                                    await app.account.signIn(session)
                                    if app.account.isSignedIn {
                                        ui.toast(tr("Connected"))
                                        signedIn()
                                    } else {
                                        checked = true
                                    }
                                }
                            }
                            .id(flow.attempt)
                            .opacity(flow.step == .page ? 1 : 0)
                            .allowsHitTesting(flow.step == .page)
                        }

                        switch flow.step {
                        case .arriving:
                            arrivingView
                        case .finished:
                            checkingView
                        case .offline:
                            offlineView
                        case .signedOut:
                            signedOutView
                        case .choice, .page:
                            EmptyView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                }
                .frame(width: modalWidth, height: modalHeight)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .circular)
                        .fill(colors.surfaceContainerHigh)
                )
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .circular))
                .softShadow(radius: 28, blur: 24, y: 8, color: colors.shadowColor)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            IconButton("arrow_back", label: tr("Back")) {
                flow.reconsider()
            }
            ShapeIcon("account_circle", shape: "clover4", size: 34, iconSize: 18)
            TitleText(tr("Sign in to YouTube Music"), size: Appearance.fontSize.larger, lines: 1)
            Spacer(minLength: 8)
            if flow.step == .page {
                IconButton("refresh", label: tr("Try again")) {
                    flow.begin()
                }
            }
            IconButton("close", label: tr("Close")) {
                dismissDialog()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func adviceBanner(_ advice: SignInFlow.Advice) -> some View {
        let isRefused = advice == .refused
        let bg = isRefused ? colors.errorContainer : colors.tertiaryContainer
        let fg = isRefused ? colors.onErrorContainer : colors.onTertiaryContainer

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Symbol(isRefused ? "warning" : "key", size: 20, fill: 1, color: fg)
                StyledText(
                    isRefused
                        ? tr("Google did not accept sign-in from this embedded view. Use your paired PC’s sign-in instead.")
                        : tr("Passkeys and security keys need a full browser. Choose “Try another way” below for a password, or use your PC’s sign-in instead."),
                    size: Appearance.fontSize.smallie,
                    color: fg,
                    lines: nil
                )
            }
            TextButton(
                tr("Use the PC's sign-in"),
                variant: isRefused ? .filled : .tonal,
                symbol: "devices"
            ) {
                flow.reconsider()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Appearance.rounding.small, style: .circular)
                .fill(bg)
        )
    }

    private var arrivingView: some View {
        VStack(spacing: 14) {
            LoadingSpinner(size: 48)
            TitleText(tr("Finishing sign-in…"), size: Appearance.fontSize.larger)
            StyledText(
                tr("Checking your YouTube Music session."),
                size: Appearance.fontSize.small,
                color: colors.onSurfaceVariant,
                lines: nil
            )
            .multilineTextAlignment(.center)
        }
        .padding(32)
    }

    private var checkingView: some View {
        VStack(spacing: 14) {
            if app.account.state == .checking || !checked {
                LoadingSpinner(size: 40)
                StyledText(
                    tr("Checking the sign-in…"),
                    size: Appearance.fontSize.normal,
                    color: colors.onSurfaceVariant,
                    lines: nil
                )
            } else {
                EmptyState(
                    symbol: "error",
                    shape: "ghostish",
                    title: tr("Could not sign in."),
                    description: app.account.problem.isEmpty
                        ? tr("Sign in again, or receive your paired PC’s sign-in.")
                        : app.account.problem,
                    actionText: tr("Try again"),
                    actionSymbol: "refresh"
                ) {
                    if app.account.state == .unreachable {
                        Task {
                            await app.account.retry()
                            if app.account.isSignedIn {
                                ui.toast(tr("Connected"))
                                signedIn()
                            }
                        }
                    } else {
                        flow.begin()
                    }
                }
                TextButton(tr("Use the PC's sign-in"), variant: .tonal, symbol: "devices") {
                    flow.reconsider()
                }
            }
        }
        .padding(32)
    }

    private var offlineView: some View {
        VStack(spacing: 16) {
            EmptyState(
                symbol: "wifi_off",
                title: tr("Could not open the sign-in page"),
                description: tr("Check your internet connection and try again."),
                actionText: tr("Try again"),
                actionSymbol: "refresh"
            ) {
                flow.begin()
            }
            TextButton(tr("Use the PC's sign-in"), variant: .tonal, symbol: "devices") {
                flow.reconsider()
            }
        }
        .padding(24)
    }

    private var signedOutView: some View {
        VStack(spacing: 16) {
            EmptyState(
                symbol: "account_circle",
                shape: "ghostish",
                title: tr("YouTube Music opened without an account"),
                description: tr("Sign in again, or receive your paired PC’s sign-in."),
                actionText: tr("Try again"),
                actionSymbol: "refresh"
            ) {
                flow.begin()
            }
            TextButton(tr("Use the PC's sign-in"), variant: .tonal, symbol: "devices") {
                flow.reconsider()
            }
        }
        .padding(24)
    }
}
