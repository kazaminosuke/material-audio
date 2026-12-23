// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Security
import SwiftUI
import VisionKit

/// One device-local generic password. Keep the endpoint and key together in
/// the protected value, not in searchable attributes or preferences. Keychain
/// calls are blocking; run them off the network/audio control queue.
actor PairingKeychain {
    private enum Failure: Error { case unavailable }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.swiftify.receiver.pairing",
         kSecAttrAccount as String: "SS01",
         kSecAttrSynchronizable as String: false]
    }

    func read() throws -> Invitation? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let text = String(data: data, encoding: .utf8),
              let invite = Invitation(payload: text) else { throw Failure.unavailable }
        return invite
    }

    func save(_ invite: Invitation) throws {
        let fields: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: invite.keychainValue
        ]
        // Replace atomically; a write failure must not delete the old pairing.
        var status = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(fields) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }

    func forget() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.unavailable }
    }
}

/// Like Receiver, state is accessed on the main queue. Only the authenticated
/// clock-echo path may commit a pending invitation. Reuse Receiver's bounded
/// retries; never restart them on foregrounding or SwiftUI view reconstruction.
final class PairingStore: ObservableObject, @unchecked Sendable {
    private let keychain = PairingKeychain()
    private var intent = PairingIntent()
    @Published private(set) var busy = false
    @Published private(set) var savedAddress: String?
    @Published private(set) var error: LocalizedStringKey?

    func restore(onLaunch: Bool, connect: @escaping (Invitation) -> Void) {
        guard !busy, !onLaunch || intent.shouldRestoreOnLaunch() else { return }
        begin(remember: false)
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let invite = try await keychain.read()
                savedAddress = invite?.address
                if let invite { connect(invite) }
            } catch {
                self.error = "Could not read the saved PC from Keychain. Connect manually or forget it."
            }
        }
    }

    func begin(remember: Bool) {
        intent.begin(remember: remember)
        error = nil
    }

    func authenticated(_ invite: Invitation) {
        guard intent.consumeSaveAfterAuthentication() else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await keychain.save(invite)
                savedAddress = invite.address
            } catch {
                self.error = "Could not save this PC in Keychain. The saved pairing was not changed."
            }
        }
    }

    func refreshSavedAddress() {
        guard !busy else { return }
        Task { @MainActor in
            if let invite = try? await keychain.read() {
                savedAddress = invite.address
            } else {
                savedAddress = nil
            }
        }
    }

    func forget() {
        guard !busy else { return }
        begin(remember: false)
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await keychain.forget()
                savedAddress = nil
            } catch {
                self.error = "Could not remove the saved PC from Keychain. Try again."
            }
        }
    }
}

struct PairingView: View {
    @ObservedObject var store: PairingStore
    let active: Bool
    let connect: (Invitation) -> Void
    let disconnect: () -> Void

    @State private var code = ""
    @State private var remember = false
    @State private var scanning = false

    var body: some View {
        VStack(spacing: 16) {
            if active {
                Button("Disconnect") {
                    store.begin(remember: false)
                    disconnect()
                }
                .buttonStyle(.borderedProminent)
            } else {
                controls.disabled(store.busy)
            }
            if let error = store.error {
                Text(error).foregroundStyle(.red)
            }
            if let address = store.savedAddress {
                Text("Saved PC: \(address)").font(.callout.monospacedDigit())
            }
            if store.savedAddress != nil || store.error != nil {
                Button(role: .destructive) {
                    code = ""
                    remember = false
                    if active { disconnect() }
                    store.forget()
                } label: {
                    if active { Text("Disconnect and forget saved PC") }
                    else { Text("Forget saved PC") }
                }
                .disabled(store.busy)
            }
        }
        .onAppear {
            if !active { store.restore(onLaunch: true, connect: connect) }
        }
        .sheet(isPresented: $scanning) {
            PairingScanner {
                guard scanning else { return }
                scanning = false
                if let invite = $0 { submit(invite) }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 16) {
            if store.savedAddress != nil {
                Button("Reconnect to saved PC") {
                    code = ""
                    remember = false
                    store.restore(onLaunch: false, connect: connect)
                }
                .buttonStyle(.borderedProminent)
                Divider()
            }
            Text("On your PC open Playback → iPad speaker and show the pairing code.")
                .foregroundStyle(.secondary)
            Toggle(isOn: $remember) {
                if store.savedAddress == nil { Text("Save this PC and reconnect on launch") }
                else { Text("Replace the saved PC after connecting") }
            }
            // Playgrounds and hand-copied projects may lack a camera purpose
            // string. Keep manual entry working without requesting permission.
            if Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil {
                Button { scanning = true } label: {
                    Label("Scan QR code", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(.borderedProminent)
            }
            SecureField("PC address:port/pairing code", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.asciiCapable)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .textFieldStyle(.roundedBorder)
                .privacySensitive()
            Button("Connect") {
                if let invite = Invitation(code) { submit(invite) }
            }
            .buttonStyle(.bordered)
            .disabled(Invitation(code) == nil)
        }
    }

    private func submit(_ invite: Invitation) {
        guard !active, !store.busy else { return }
        code = ""
        store.begin(remember: remember)
        remember = false
        connect(invite)
    }
}

private struct PairingScanner: View {
    let finish: (Invitation?) -> Void
    @State private var ready = false
    @State private var unavailable = false
    @State private var invalidCode = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Scan the QR code in Material Audio on your PC").font(.headline)
            if unavailable {
                Text("Camera unavailable. Allow camera access in Settings or enter the code manually.")
            } else if ready {
                Camera { result in
                    switch result {
                    case .valid(let invite): finish(invite)
                    case .invalid: invalidCode = true
                    case .unavailable: unavailable = true
                    }
                }
                if invalidCode { Text("Not a Material Audio pairing code. Try another QR code.") }
            } else {
                ProgressView()
            }
            Button("Cancel") { finish(nil) }
        }
        .padding()
        .task {
            guard DataScannerViewController.isSupported,
                  await AVCaptureDevice.requestAccess(for: .video),
                  DataScannerViewController.isAvailable else { unavailable = true; return }
            if !Task.isCancelled { ready = true }
        }
    }
}

private struct Camera: UIViewControllerRepresentable {
    enum Scan { case valid(Invitation), invalid, unavailable }
    let result: (Scan) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false)
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        DispatchQueue.main.async {
            guard coordinator.result != nil else { return }
            do { try scanner.startScanning() }
            catch { coordinator.finish(.unavailable, scanner) }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.result = nil
        scanner.delegate = nil
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var result: ((Scan) -> Void)?
        init(_ result: @escaping (Scan) -> Void) { self.result = result }

        func finish(_ scan: Scan, _ scanner: DataScannerViewController) {
            let callback = result
            result = nil
            scanner.stopScanning()
            callback?(scan)
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let qr) in addedItems {
                guard let value = qr.payloadStringValue, let invite = Invitation(payload: value) else {
                    result?(.invalid)
                    continue
                }
                finish(.valid(invite), scanner)
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(.unavailable, scanner)
        }
    }
}
