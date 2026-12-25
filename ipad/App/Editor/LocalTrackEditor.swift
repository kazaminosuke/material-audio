// SPDX-License-Identifier: GPL-3.0-or-later
import PhotosUI
import SwiftUI
import UIKit

/// What a music file of one's own says about itself, written into the file:
/// its cover (a photo framed in the cropper, or none), title, artists, album,
/// album artist, genre, year, track and disc (qml/editor/LocalTrackEditor.qml).
struct LocalTrackEditor: View {
    let track: Track
    var onDismiss: (() -> Void)?

    init(track: Track, onDismiss: (() -> Void)? = nil) {
        self.track = track
        self.onDismiss = onDismiss
    }

    @Environment(AppModel.self) private var app
    @Environment(UiState.self) private var ui
    @Environment(\.scheme) private var colors: MaterialScheme
    @Environment(\.stillness) private var still

    private let coverEdge: CGFloat = 120

    @State private var title = ""
    /// Not at once as on the PC: the keyboard would hide the other fields.
    @State private var titleFocused = false
    @State private var artist = ""
    @State private var album = ""
    @State private var albumArtist = ""
    @State private var genre = ""
    @State private var date = ""
    @State private var trackNumber = ""
    @State private var discNumber = ""
    @State private var currentCover: String?
    @State private var pickedCover: Data?
    @State private var removingCover = false
    @State private var saving = false
    @State private var problem = ""

    @State private var photoItem: PhotosPickerItem?
    @State private var photoPickerPresented = false
    @State private var cropImage: UIImage?

    private func dismiss() {
        if let onDismiss { onDismiss() } else { ui.dialog = nil }
    }

    private var hasCover: Bool {
        pickedCover != nil || (!(currentCover ?? "").isEmpty && !removingCover)
    }

    private func loadTags() {
        if let tags = app.localFiles.tags(of: track) {
            title = tags.title
            artist = tags.artist
            album = tags.album
            albumArtist = tags.albumArtist
            genre = tags.genre
            date = tags.date
            trackNumber = tags.trackNumber
            discNumber = tags.discNumber
            currentCover = tags.artworkURL ?? track.artworkURL
        } else {
            title = track.title
            artist = track.artist
            album = track.album
            currentCover = track.artworkURL
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        problem = ""
        let tags = TrackTags(
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            genre: genre,
            date: date,
            trackNumber: trackNumber,
            discNumber: discNumber,
            artworkURL: currentCover
        )
        let cover = pickedCover
        let removes = removingCover && pickedCover == nil
        Task { @MainActor in
            let error = await app.localFiles.edit(track, tags: tags, coverJPEG: cover, removesCover: removes)
            saving = false
            if let error, !error.isEmpty {
                problem = tr(error)
            } else {
                ui.toast(tr("Saved to the file"))
                dismiss()
            }
        }
    }

    var body: some View {
        ZStack {
            StyledDialog(
                tr("Edit Info"),
                symbol: "edit_note",
                iconShape: "puffy",
                width: 480,
                outsideCloses: false,
                onDismiss: dismiss
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 16) {
                        ZStack {
                            if let data = pickedCover, let uiImage = UIImage(data: data) {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: coverEdge, height: coverEdge)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .circular))
                            } else {
                                ArtworkImage(
                                    removingCover ? nil : currentCover,
                                    radius: 12,
                                    placeholder: "music_note"
                                )
                            }
                        }
                        .frame(width: coverEdge, height: coverEdge)

                        VStack(alignment: .leading, spacing: 8) {
                            TextButton(
                                hasCover ? tr("Change Cover…") : tr("Add Cover…"),
                                variant: .tonal,
                                symbol: "add_photo_alternate"
                            ) {
                                photoPickerPresented = true
                            }

                            if hasCover {
                                TextButton(
                                    tr("Remove Cover"),
                                    variant: .text,
                                    symbol: "hide_image"
                                ) {
                                    pickedCover = nil
                                    removingCover = true
                                }
                            }
                        }
                    }

                    if !problem.isEmpty {
                        StyledText(
                            problem,
                            size: Appearance.fontSize.smaller,
                            color: colors.error,
                            lines: nil
                        )
                        .transition(.pageReveal(still))
                    }

                    OutlinedTextField(text: $title, placeholder: tr("Title"), labelRises: true, focus: $titleFocused, accepted: save)
                    OutlinedTextField(text: $artist, placeholder: tr("Artist"), labelRises: true, accepted: save)
                    OutlinedTextField(text: $album, placeholder: tr("Album"), labelRises: true, accepted: save)
                    OutlinedTextField(text: $albumArtist, placeholder: tr("Album Artist"), labelRises: true, accepted: save)

                    HStack(spacing: 12) {
                        OutlinedTextField(text: $genre, placeholder: tr("Genre"), labelRises: true, accepted: save)
                        OutlinedTextField(text: $date, placeholder: tr("Year"), labelRises: true, accepted: save)
                    }

                    HStack(spacing: 12) {
                        OutlinedTextField(text: $trackNumber, placeholder: tr("Track Number"), labelRises: true, accepted: save)
                            .keyboardType(.numberPad)
                        OutlinedTextField(text: $discNumber, placeholder: tr("Disc Number"), labelRises: true, accepted: save)
                            .keyboardType(.numberPad)
                    }
                }
            } buttons: {
                TextButton(tr("Save"), busy: saving) {
                    save()
                }
                .disabled(saving)

                TextButton(tr("Cancel"), variant: .text) {
                    dismiss()
                }
            }

            if let image = cropImage {
                CoverCropper(
                    image: image,
                    onUse: { jpeg in
                        pickedCover = jpeg
                        removingCover = false
                        cropImage = nil
                    },
                    onDismiss: { cropImage = nil }
                )
            }
        }
        .photosPicker(isPresented: $photoPickerPresented, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, newItem in
            guard let newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    problem = ""
                    cropImage = image
                } else {
                    problem = tr("That image could not be used as cover art.")
                }
                photoItem = nil
            }
        }
        .onAppear(perform: loadTags)
    }
}
