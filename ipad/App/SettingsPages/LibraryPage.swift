// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The music on this device, and what is looked up about artists
/// (qml/settings/LibraryPage.qml).
struct LibraryPage: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    @State private var folderPickerPresented = false
    @State private var filesPickerPresented = false

    private func isAudioFileName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension
        guard (2 ... 4).contains(ext.count) else { return false }
        return ext.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    var body: some View {
        let settings = app.settings
        SettingsPage {
            ContentSection(title: tr("Local Files"), symbol: "folder_open") {
                ForEach(app.localFiles.sources, id: \.id) { source in
                    SettingRow(
                        text: source.name,
                        note: source.detail,
                        symbol: isAudioFileName(source.name) ? "audio_file" : "folder",
                        rowKey: "localSource_\(source.id)",
                        control: {
                            IconButton(
                                "close",
                                label: tr("Remove"),
                                size: 32,
                                iconSize: 18
                            ) {
                                app.localFiles.removeSource(source.id)
                            }
                        }
                    )
                }

                SettingRow(
                    text: tr("Add your music"),
                    note: tr("each songs title, artists, album and cover come from its own tags, and a .lrc file ")
                        + tr("beside a song gives its lyrics. files and folders can also be dragged in from another app"),
                    rowKey: "addYourMusic",
                    content: {
                        FlowLayout(spacing: 8) {
                            TextButton(
                                tr("Add Folder"),
                                variant: .tonal,
                                symbol: "create_new_folder"
                            ) {
                                folderPickerPresented = true
                            }
                            TextButton(
                                tr("Add Files"),
                                variant: .tonal,
                                symbol: "audio_file"
                            ) {
                                filesPickerPresented = true
                            }
                            TextButton(
                                app.localFiles.scanning ? tr("Looking…") : tr("Look Again"),
                                variant: .text,
                                symbol: "refresh"
                            ) {
                                app.localFiles.rescan()
                            }
                            .disabled(app.localFiles.sources.isEmpty || app.localFiles.scanning)
                        }
                        .padding(.top, 4)
                    }
                )
            }
            .musicPicker(
                folderPresented: $folderPickerPresented,
                filesPresented: $filesPickerPresented
            )

            ContentSection(title: tr("Artist Information"), symbol: "person_book") {
                ConfigSwitch(
                    text: tr("Biography, logo and signature from Wikipedia"),
                    note: tr("The artist's name and YouTube channel are sent to Wikidata, Wikipedia and Wikimedia Commons. What they return is kept on this iPad for up to 30 days."),
                    rowKey: "artistInfoSwitch",
                    checked: settings.artistInfo
                ) { checked in
                    settings.artistInfoAsked = true
                    settings.artistInfo = checked
                }

                SettingRow(
                    text: tr("Forget artist information"),
                    symbol: "delete_sweep",
                    interactive: true,
                    rowKey: "forgetArtistInfo",
                    action: {
                        app.artistInfo.clearCache()
                        ui.toast(tr("Artist information forgotten"))
                    }
                )
            }
        }
    }
}
