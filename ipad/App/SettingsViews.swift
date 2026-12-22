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
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette
    @State private var paired: String?

    var body: some View {
        @Bindable var model = model
        Form {
            AccountSection()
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
                Picker("Audio quality", selection: $model.settings.quality) {
                    Text("Automatic").tag(AppSettings.Quality.automatic)
                    Text("AAC").tag(AppSettings.Quality.aac)
                    Text("Data saver").tag(AppSettings.Quality.low)
                }
                Picker("Lyrics display", selection: $model.settings.lyricsMode) {
                    Text("Word by word").tag(AppSettings.LyricsMode.words)
                    Text("Line by line").tag(AppSettings.LyricsMode.lines)
                    Text("Text only").tag(AppSettings.LyricsMode.plain)
                }
            }
            Section {
                Toggle("Search other sources for lyrics", isOn: $model.settings.externalLyrics)
                Toggle("Search lyrics for my files too", isOn: $model.settings.searchLocalLyrics)
                    .disabled(!model.settings.externalLyrics)
            } header: {
                Text("Lyrics")
            } footer: {
                Text("When YouTube Music has no timed lyrics, the song's title, artist, album and length are sent to public lyric services.")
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
            paired = await pairedEndpoint().map(\.host)
        }
    }
}

/// The YouTube Music sign-in.
private struct AccountSection: View {
    @Environment(AppModel.self) private var model
    @Environment(Navigator.self) private var navigator
    @Environment(\.palette) private var palette
    @State private var fromPC: LocalizedStringKey?
    @State private var asking = false

    var body: some View {
        Section {
            switch model.account.state {
            case .signedOut:
                Button("Sign in") { navigator.showsSignIn = true }
                pcButton
            case .checking:
                HStack {
                    ProgressView()
                    Text("Checking the sign-in…")
                }
            case let .signedIn(info):
                LabeledContent("Signed in") { Text(verbatim: info.name) }
                Button("Sign out", role: .destructive) { Task { await model.account.signOut() } }
            case .unreachable:
                Text("Could not check the sign-in. It is kept.")
                Button("Try again") { Task { await model.account.restore() } }
                Button("Sign out", role: .destructive) { Task { await model.account.signOut() } }
            case .expired:
                Text("Your sign-in has expired. Sign in again.")
                Button("Sign in") { navigator.showsSignIn = true }
                pcButton
                Button("Sign out", role: .destructive) { Task { await model.account.signOut() } }
            case .failed:
                Text("Could not sign in.").foregroundStyle(Color(palette.error))
                Button("Sign in") { navigator.showsSignIn = true }
                pcButton
            }
            if let fromPC { Text(fromPC).font(.footnote) }
        } header: {
            Text("YouTube Music")
        } footer: {
            Text("The sign-in is kept only in this iPad's Keychain. Without one, search and lyrics work, and YouTube Music may play only the start of a song.")
        }
    }

    /// For when the sign-in page will not work here: the PC hands over its own.
    private var pcButton: some View {
        Button("Use the PC's sign-in") {
            asking = true
            fromPC = "Asking the PC…"
            Task {
                do {
                    try await model.signInFromPC()
                    fromPC = nil
                } catch let error as AlignError {
                    fromPC = handoffExplanation(error)
                } catch {
                    fromPC = "Could not sign in."
                }
                asking = false
            }
        }
        .disabled(asking)
    }

    private func handoffExplanation(_ error: AlignError) -> LocalizedStringKey {
        switch error {
        case .notPaired: return "Save the PC's pairing first, under PC speaker."
        case .unreachable: return "Cannot reach the PC. Start lyric timing on it."
        case .authentication: return "The PC did not accept the pairing. Pair again."
        case .refused: return "On the PC, press “Share sign-in with the iPad” first, then try again."
        default: return "The connection to the PC broke."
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
