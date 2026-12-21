// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// The receiver, unchanged, as one of the app's modes.
struct SpeakerView: View {
    @ObservedObject var receiver: Receiver

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Image(systemName: "hifispeaker.2.fill").font(.system(size: 48)).accessibilityHidden(true)
                Text("Play your PC's sound through this iPad.").font(.headline)
                ReceiverStatusView(receiver: receiver)
                PairingView(store: receiver.pairing, active: receiver.active,
                            connect: receiver.connect, disconnect: receiver.stop)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 500)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var receiver: Receiver
    let catalog: DemoCatalog
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette
    @State private var paired: String?
    @State private var simulatesFailure = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $model.settings.appearance) {
                    Text("System").tag(AppSettings.Appearance.system)
                    Text("Light").tag(AppSettings.Appearance.light)
                    Text("Dark").tag(AppSettings.Appearance.dark)
                }
                Toggle("Reduce motion", isOn: $model.settings.reduceMotion)
            }
            IconSection()
            Section("Playback") {
                Toggle("Keep playing similar songs", isOn: $model.settings.autoplay)
                Picker("Lyrics display", selection: $model.settings.lyricsMode) {
                    Text("Word by word").tag(AppSettings.LyricsMode.words)
                    Text("Line by line").tag(AppSettings.LyricsMode.lines)
                    Text("Text only").tag(AppSettings.LyricsMode.plain)
                }
            }
            Section {
                LabeledContent("Paired PC") {
                    if let paired { Text(verbatim: paired).monospacedDigit() } else { Text("Not paired") }
                }
                Toggle("Time lyrics on the PC automatically", isOn: $model.settings.automaticPCTiming)
                Button("Open PC speaker") { navigator.select(.speaker) }
            } header: {
                Text("Lyric timing on the PC")
            } footer: {
                Text("The song plays on this iPad. Its audio and lyrics are sent to your PC over your own network, only to work out when each line is sung.")
            }
            Section {
                Toggle("Simulate a connection error", isOn: $simulatesFailure)
                    .onChange(of: simulatesFailure) { _, value in
                        catalog.simulatesFailure = value
                        Task { await model.loadHome() }
                    }
            } header: {
                Text("Demo")
            } footer: {
                Text("The songs here are made by the app to try the player. YouTube Music is not connected yet.")
            }
            Section("About") {
                LabeledContent("Version") {
                    Text(verbatim: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
                Text("Free software under the GPL, version 3 or later.")
                Link("Source code", destination: URL(string: "https://github.com/kazaminosuke/material-audio")!)
            }
            if model.saveFailed || model.library.failedToSave {
                Text("Could not save changes. Free up storage.").foregroundStyle(Color(palette.error))
            }
        }
        .scrollContentBackground(.hidden)
        .task {
            simulatesFailure = catalog.simulatesFailure
            paired = await pairedEndpoint().map(\.host)
        }
    }
}

/// The standard icon or the dark one. UIKit keeps the choice.
private struct IconSection: View {
    @State private var current: String?
    @State private var failed = false

    var body: some View {
        Section("App icon") {
            choice("Record sleeve (default)", preview: "SleevePreview", name: nil)
            choice("Record pulse (dark)", preview: "PulsePreview", name: "PulseDark")
            if failed { Text("Could not change the icon. Please try again.").foregroundStyle(.red) }
        }
        .task { current = UIApplication.shared.alternateIconName }
    }

    private func choice(_ title: LocalizedStringKey, preview: String, name: String?) -> some View {
        Button {
            guard UIApplication.shared.supportsAlternateIcons,
                  UIApplication.shared.alternateIconName != name else { return }
            failed = false
            Task { @MainActor in
                do { try await UIApplication.shared.setAlternateIconName(name) } catch { failed = true }
                current = UIApplication.shared.alternateIconName
            }
        } label: {
            HStack {
                Image(preview).resizable().frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).foregroundStyle(.primary)
                Spacer()
                if current == name { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
        }
        .accessibilityAddTraits(current == name ? .isSelected : [])
    }
}
