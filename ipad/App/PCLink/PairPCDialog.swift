// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import SwiftUI
import VisionKit

/// Pairing dialog (`UiState.Dialog.pairPC`) for scanning the PC's QR code or
/// entering its manual `ip:port/code` invitation. Saves the pairing to the
/// shared Keychain so both SA01 (PC sign-in handoff & lyric timing) and the
/// PC speaker receiver share one credential.
struct PairPCDialog: View {
    var onDismiss: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(SpeakerHost.self) private var speaker
    @Environment(\.scheme) private var colors: MaterialScheme

    @State private var code = ""
    @State private var scanning = false
    @State private var saving = false
    @State private var errorMessage = ""
    @FocusState private var codeFocused: Bool

    private var parsedInvite: Invitation? { Invitation(code) }

    private func dismissDialog() {
        code = ""
        if let onDismiss {
            onDismiss()
        } else {
            ui.dismissDialog()
        }
    }

    var body: some View {
        StyledDialog(
            tr("Pair with your PC"),
            symbol: "qr_code_scanner",
            iconShape: "clover4",
            body: tr("On your PC open Settings → Playback → iPad speaker, choose an address, and show the pairing QR code or code."),
            width: 500,
            outsideCloses: false,
            onDismiss: dismissDialog
        ) {
            VStack(alignment: .leading, spacing: 14) {
                if app.pc.paired {
                    HStack(spacing: 10) {
                        Symbol("computer", size: 20, fill: 1, color: colors.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            StyledText(
                                tr("Paired PC"),
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant
                            )
                            StyledText(
                                app.pc.name,
                                size: Appearance.fontSize.normal,
                                weight: .semibold,
                                tabular: true
                            )
                        }
                        Spacer(minLength: 8)
                        TextButton(tr("Stop and forget"), variant: .outlined, symbol: "link_off") {
                            app.pc.forget()
                        }
                        .disabled(saving)
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: Appearance.rounding.small, style: .circular)
                            .fill(colors.layer1)
                    )
                }

                if Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil {
                    TextButton(tr("Scan QR code"), variant: .tonal, symbol: "qr_code_scanner") {
                        errorMessage = ""
                        scanning = true
                    }
                    .disabled(saving)
                }

                VStack(alignment: .leading, spacing: 6) {
                    StyledText(
                        tr("Or enter the pairing code manually"),
                        size: Appearance.fontSize.smaller,
                        color: colors.onSurfaceVariant
                    )
                    SecureField(tr("PC address:port/pairing code"), text: $code)
                        .font(.system(size: Appearance.fontSize.small, design: .monospaced))
                        .foregroundStyle(colors.onSurface)
                        .textContentType(.oneTimeCode)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .privacySensitive()
                        .focused($codeFocused)
                        .onSubmit {
                            if let invite = parsedInvite { save(invite, connectSpeaker: false) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: Appearance.rounding.verySmall, style: .circular)
                                .strokeBorder(codeFocused ? colors.primary : colors.outline, lineWidth: codeFocused ? 2 : 1)
                        )
                }

                if !errorMessage.isEmpty {
                    StyledText(
                        errorMessage,
                        size: Appearance.fontSize.smaller,
                        color: colors.error,
                        lines: nil
                    )
                } else if !app.pc.problem.isEmpty {
                    StyledText(
                        app.pc.problem,
                        size: Appearance.fontSize.smaller,
                        color: colors.error,
                        lines: nil
                    )
                }
            }
        } buttons: {
            TextButton(tr("Save pairing"), variant: .filled, symbol: "check", busy: saving) {
                if let invite = parsedInvite { save(invite, connectSpeaker: false) }
            }
            .disabled(parsedInvite == nil || saving)

            TextButton(tr("Connect speaker"), variant: .tonal, symbol: "speaker_group") {
                if let invite = parsedInvite { save(invite, connectSpeaker: true) }
            }
            .disabled(parsedInvite == nil || saving)

            TextButton(tr("Cancel"), variant: .text) {
                dismissDialog()
            }
        }
        .task {
            await app.pc.refresh()
        }
        .sheet(isPresented: $scanning) {
            PCQRScannerSheet { scanned in
                scanning = false
                if let invite = scanned {
                    save(invite, connectSpeaker: false)
                }
            }
            .environment(\.scheme, colors)
        }
    }

    private func save(_ invite: Invitation, connectSpeaker: Bool) {
        guard !saving else { return }
        saving = true
        errorMessage = ""
        Task {
            defer { saving = false }
            do {
                if connectSpeaker {
                    try await speaker.pairAndConnect(invite)
                    code = ""
                    ui.toast(tr("PC pairing saved"))
                    ui.dialog = .speaker
                } else {
                    try await speaker.savePairing(invite)
                    code = ""
                    ui.toast(tr("PC pairing saved"))
                    dismissDialog()
                }
            } catch {
                errorMessage = tr("Could not save this PC in the Keychain. Try again.")
            }
        }
    }
}

private struct PCQRScannerSheet: View {
    let finish: (Invitation?) -> Void

    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var ready = false
    @State private var unavailable = false
    @State private var invalidCode = false

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 10) {
                ShapeIcon("qr_code_scanner", shape: "clover4", size: 36, iconSize: 19)
                TitleText(tr("Scan the QR code in Material Audio on your PC"), size: Appearance.fontSize.larger, lines: 2)
                Spacer(minLength: 8)
                IconButton("close", label: tr("Close")) {
                    finish(nil)
                }
            }

            if unavailable {
                EmptyState(
                    symbol: "no_photography",
                    title: tr("Camera unavailable"),
                    description: tr("Allow camera access in Settings or enter the pairing code manually.")
                )
            } else if ready {
                PCQRCameraView { outcome in
                    switch outcome {
                    case let .valid(invite):
                        finish(invite)
                    case .invalid:
                        invalidCode = true
                    case .unavailable:
                        unavailable = true
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Appearance.rounding.large, style: .circular))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if invalidCode {
                    StyledText(
                        tr("Not a Material Audio pairing code. Try another QR code."),
                        size: Appearance.fontSize.smaller,
                        color: colors.error,
                        lines: nil
                    )
                }
            } else {
                Spacer()
                LoadingSpinner(size: 48)
                Spacer()
            }

            HStack {
                Spacer()
                TextButton(tr("Cancel"), variant: .text) {
                    finish(nil)
                }
            }
        }
        .padding(24)
        .background(colors.surfaceContainerHigh.ignoresSafeArea())
        .task {
            guard DataScannerViewController.isSupported,
                  await AVCaptureDevice.requestAccess(for: .video),
                  DataScannerViewController.isAvailable else {
                unavailable = true
                return
            }
            if !Task.isCancelled { ready = true }
        }
    }
}

private struct PCQRCameraView: UIViewControllerRepresentable {
    enum Outcome { case valid(Invitation), invalid, unavailable }
    let onOutcome: (Outcome) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onOutcome) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false
        )
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        DispatchQueue.main.async {
            guard coordinator.onOutcome != nil else { return }
            do {
                try scanner.startScanning()
            } catch {
                coordinator.finish(.unavailable, scanner)
            }
        }
        return scanner
    }

    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.onOutcome = nil
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onOutcome: ((Outcome) -> Void)?
        init(_ onOutcome: @escaping (Outcome) -> Void) { self.onOutcome = onOutcome }

        func finish(_ outcome: Outcome, _ scanner: DataScannerViewController) {
            let callback = onOutcome
            onOutcome = nil
            scanner.stopScanning()
            callback?(outcome)
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for case let .barcode(qr) in addedItems {
                guard let value = qr.payloadStringValue, let invite = Invitation(payload: value) else {
                    onOutcome?(.invalid)
                    continue
                }
                finish(.valid(invite), dataScanner)
                return
            }
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
        ) {
            finish(.unavailable, dataScanner)
        }
    }
}
