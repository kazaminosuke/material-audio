// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

/// System file & folder pickers for adding local music (`qml/components/MusicPicker.qml`).
struct MusicPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    @Binding var folderPresented: Bool
    @Binding var filesPresented: Bool
    var playlistID: String?

    static let extensions = "*.mp3 *.flac *.ogg *.oga *.opus *.webm *.mka *.m4a *.mp4 *.aac *.wav *.aif *.aiff"

    static var folderTitle: String { tr("Add a Folder of Music") }
    static func filesTitle(playlistID: String?) -> String {
        !(playlistID ?? "").isEmpty ? tr("Add Tracks") : tr("Add Music Files")
    }
    static var filterDescription: String { tr("Music (%1)", extensions) }

    init(folderPresented: Binding<Bool>, filesPresented: Binding<Bool>, playlistID: String? = nil) {
        self._folderPresented = folderPresented
        self._filesPresented = filesPresented
        self.playlistID = playlistID
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .musicPicker(folderPresented: $folderPresented, filesPresented: $filesPresented, playlistID: playlistID)
    }
}

private struct MusicPickerModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui

    @Binding var folderPresented: Bool
    @Binding var filesPresented: Bool
    let playlistID: String?

    private static var audioTypes: [UTType] {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        for ext in ["flac", "ogg", "oga", "opus", "webm", "mka", "m4a", "aac"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    Color.clear
                        .fileImporter(
                            isPresented: $folderPresented,
                            allowedContentTypes: [.folder],
                            allowsMultipleSelection: false
                        ) { result in
                            if case let .success(urls) = result, !urls.isEmpty {
                                add(urls, folder: true)
                            }
                        }
                    Color.clear
                        .fileImporter(
                            isPresented: $filesPresented,
                            allowedContentTypes: Self.audioTypes,
                            allowsMultipleSelection: true
                        ) { result in
                            if case let .success(urls) = result, !urls.isEmpty {
                                add(urls, folder: false)
                            }
                        }
                }
                .allowsHitTesting(false)
            }
    }

    private func add(_ urls: [URL], folder: Bool) {
        if let playlistID, !playlistID.isEmpty {
            let target = app.localFiles.playlists.first { $0.id == playlistID }
            app.localFiles.addFiles(urls, to: target)
            ui.toast(tr("Adding to the playlist…"))
            return
        }
        if folder {
            let before = app.localFiles.sources.count
            app.localFiles.addSources(urls)
            let added = app.localFiles.sources.count - before
            ui.toast(added > 0 ? tr("Looking for music…") : tr("Already in Local Files"))
        } else {
            app.localFiles.addFiles(urls, to: nil)
            ui.toast(tr("Looking for music…"))
        }
    }
}

extension View {
    func musicPicker(
        folderPresented: Binding<Bool>,
        filesPresented: Binding<Bool>,
        playlistID: String? = nil
    ) -> some View {
        modifier(MusicPickerModifier(folderPresented: folderPresented, filesPresented: filesPresented, playlistID: playlistID))
    }
}
