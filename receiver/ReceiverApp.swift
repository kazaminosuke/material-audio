// SPDX-License-Identifier: GPL-3.0-or-later
// The standalone receiver's entry point. The iPad app (ipad/) compiles the
// rest of this folder without it and shows the same views as one of its modes.
import SwiftUI
import UIKit

@main
struct SwiftifyReceiver: App {
    @StateObject private var receiver = Receiver()
    #if RECEIVER_ICONS
    @State private var iconName: String?
    #endif

    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 22) {
                    #if RECEIVER_ICONS
                    Image(iconName == AppIconPicker.pulse ? "PulsePreview" : "SleevePreview")
                        .resizable().frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    #else
                    Image(systemName: "hifispeaker.2.fill").font(.system(size: 56))
                        .accessibilityHidden(true)
                    #endif
                    Text("Material Audio Receiver").font(.largeTitle.bold())
                    ReceiverStatusView(receiver: receiver)
                    PairingView(store: receiver.pairing, active: receiver.active,
                                connect: receiver.connect, disconnect: receiver.stop)
                    #if RECEIVER_ICONS
                    AppIconPicker(iconName: $iconName)
                    #endif
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 500)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

#if RECEIVER_ICONS
// Only the Xcode target declares alternate icons. Playgrounds and manual
// copies can still run without the asset catalog or application settings.
@MainActor
private struct AppIconPicker: View {
    static let pulse = "PulseDark"
    @Environment(\.scenePhase) private var phase
    @Binding var iconName: String?
    @State private var changing = false
    @State private var failed = false

    var body: some View {
        Group {
            if UIApplication.shared.supportsAlternateIcons {
                DisclosureGroup("App icon") {
                    VStack(spacing: 12) {
                        choice("Record sleeve (default)", preview: "SleevePreview", name: nil)
                        choice("Record pulse (dark)", preview: "PulsePreview", name: Self.pulse)
                        if failed {
                            Text("Could not change the icon. Please try again.")
                                .foregroundStyle(.red)
                        }
                    }
                    .disabled(changing || phase != .active)
                    .padding(.top, 8)
                }
            }
        }
        .task(id: phase) {
            // UIKit, not UserDefaults, owns the selection across app launches.
            if phase == .active { iconName = UIApplication.shared.alternateIconName }
        }
    }

    private func choice(_ title: LocalizedStringKey, preview: String, name: String?) -> some View {
        Button {
            guard !changing, phase == .active, UIApplication.shared.supportsAlternateIcons,
                  UIApplication.shared.alternateIconName != name else { return }
            changing = true
            failed = false
            Task { @MainActor in
                defer {
                    iconName = UIApplication.shared.alternateIconName
                    changing = false
                }
                do {
                    try await UIApplication.shared.setAlternateIconName(name)
                } catch {
                    failed = true
                }
            }
        } label: {
            HStack {
                Image(preview).resizable().frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).multilineTextAlignment(.leading)
                Spacer()
                if iconName == name {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .accessibilityAddTraits(iconName == name ? .isSelected : [])
    }
}
#endif
