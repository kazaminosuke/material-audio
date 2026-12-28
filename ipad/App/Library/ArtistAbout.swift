// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit

/// The artist page's About section: the logo, what Wikipedia says, when and
/// where they started, the signature, and where to read more, each picture with
/// its credit. Asked of Wikimedia only once the user has turned it on; until
/// then a card offers it, and can be put away (qml/library/ArtistAbout.qml).
struct ArtistAbout: View {
    let artist: Card
    var margin: CGFloat
    var hideLogo: Bool

    init(artist: Card, margin: CGFloat = Appearance.sizes.pageMargin, hideLogo: Bool = false) {
        self.artist = artist
        self.margin = margin
        self.hideLogo = hideLogo
    }

    @Environment(AppModel.self) private var app
    @Environment(\.scheme) private var colors: MaterialScheme

    @State private var expanded = false
    /// Whether the five lines leave some of the summary out.
    @State private var truncated = false

    private var asking: Bool {
        !app.settings.artistInfo && !app.settings.artistInfoAsked
    }

    private var showing: Bool {
        app.settings.artistInfo && app.artistInfo.found && app.artistInfo.artistId == artist.id
    }

    var body: some View {
        let info = app.artistInfo
        if asking || showing {
            VStack(alignment: .leading, spacing: 14) {
                TitleText(tr("About the Artist"), size: Appearance.fontSize.title, lines: 1)
                    .padding(.top, 18)

                // Offered once: what turning it on sends, and to whom
                if asking {
                    VStack(alignment: .leading, spacing: 12) {
                        StyledText(
                            tr("Show the artist's biography, logo and signature from Wikipedia and Wikidata?"),
                            size: Appearance.fontSize.small,
                            weight: .semibold,
                            color: colors.onSurface,
                            lines: nil
                        )
                        StyledText(
                            tr("The artist's name and YouTube channel are sent to Wikimedia, and the name to Apple Music, Fanart.tv and TheAudioDB for the logo. Nothing about you is sent, and you can turn it off in Settings."),
                            size: Appearance.fontSize.small,
                            color: colors.onSurfaceVariant,
                            lines: nil
                        )
                        HStack(spacing: 8) {
                            TextButton(tr("Turn On")) {
                                app.settings.artistInfoAsked = true
                                app.settings.artistInfo = true
                                app.artistInfo.lookUp(artist)
                            }
                            TextButton(tr("Not Now"), variant: .text) {
                                app.settings.artistInfoAsked = true
                            }
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 20, style: .circular)
                            .fill(colors.surfaceContainer)
                    )
                }

                if showing {
                    if !hideLogo && app.settings.artistLogos, let logoURL = info.logoUrl {
                        ArtistPlate(
                            source: logoURL,
                            credit: info.logoCredit,
                            page: info.logoPage,
                            pictureHeight: 80
                        )
                    }

                    if !info.description.isEmpty {
                        StyledText(
                            info.description,
                            size: Appearance.fontSize.small,
                            weight: .semibold,
                            color: colors.onSurface,
                            lines: nil
                        )
                        .frame(maxWidth: 820, alignment: .leading)
                    }

                    if !info.facts.isEmpty {
                        StyledText(
                            info.facts,
                            size: Appearance.fontSize.small,
                            color: colors.onSurfaceVariant,
                            lines: nil
                        )
                        .frame(maxWidth: 820, alignment: .leading)
                    }

                    if !info.summary.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            StyledText(
                                info.summary,
                                size: Appearance.fontSize.small,
                                color: colors.onSurface,
                                lines: expanded ? 1000 : 5
                            )
                            .lineSpacing(2)
                            .background { summaryMeasure(info.summary) }

                            if truncated || expanded {
                                TextButton(
                                    expanded ? tr("Show Less") : tr("Read More"),
                                    variant: .text
                                ) {
                                    expanded.toggle()
                                }
                            }

                            StyledText(
                                tr("From Wikipedia, under CC BY-SA 4.0"),
                                size: Appearance.fontSize.smaller,
                                color: colors.onSurfaceVariant,
                                lines: nil
                            )
                        }
                        .frame(maxWidth: 820, alignment: .leading)
                    }

                    // an empty row of them would still take its place in the column
                    let showsImage = (artist.artworkURL ?? "").isEmpty && info.imageUrl != nil
                    if info.signatureUrl != nil || showsImage {
                        FlowLayout(spacing: 12) {
                            if let signatureURL = info.signatureUrl {
                                ArtistPlate(
                                    source: signatureURL,
                                    credit: info.signatureCredit,
                                    page: info.signaturePage,
                                    pictureHeight: 64
                                )
                            }
                            if showsImage, let imageURL = info.imageUrl {
                                ArtistPlate(
                                    source: imageURL,
                                    credit: info.imageCredit,
                                    page: info.imagePage,
                                    pictureHeight: 160
                                )
                            }
                        }
                    }

                    FlowLayout(spacing: 8) {
                        if let url = info.articleUrl {
                            linkButton(symbol: "menu_book", text: tr("Wikipedia"), url: url)
                        }
                        if let url = info.website {
                            linkButton(symbol: "language", text: tr("Website"), url: url)
                        }
                        if let url = info.wikidataUrl {
                            linkButton(symbol: "database", text: tr("Wikidata"), url: url)
                        }
                        if let url = info.musicBrainzUrl {
                            linkButton(symbol: "album", text: tr("MusicBrainz"), url: url)
                        }
                    }
                }
            }
            .padding(.horizontal, margin)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: artist.id) { _, _ in
                expanded = false
                app.artistInfo.lookUp(artist)
            }
            .onAppear {
                app.artistInfo.lookUp(artist)
            }
        } else {
            Color.clear
                .frame(height: 0)
                .onChange(of: artist.id) { _, _ in
                    expanded = false
                    app.artistInfo.lookUp(artist)
                }
                .onAppear {
                    app.artistInfo.lookUp(artist)
                }
        }
    }

    /// The whole summary fits behind the five lines only when they hold all of it.
    private func summaryMeasure(_ summary: String) -> some View {
        ViewThatFits(in: .vertical) {
            StyledText(summary, size: Appearance.fontSize.small, lines: nil)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .onAppear {
                    if !expanded { truncated = false }
                }
            Color.clear
                .onAppear { truncated = true }
        }
        .accessibilityHidden(true)
    }

    private func linkButton(symbol: String, text: String, url: URL) -> some View {
        TextButton(text, variant: .tonal, symbol: symbol, height: 36) {
            UIApplication.shared.open(url)
        }
    }
}

private struct ArtistPlate: View {
    let source: URL
    let credit: String
    let page: URL?
    var pictureHeight: CGFloat = 72

    @State private var image: UIImage?

    private static let paperColor = Color(red: 0xf4 / 255.0, green: 0xf1 / 255.0, blue: 0xea / 255.0)
    private static let creditInk = Color(red: 0x5b / 255.0, green: 0x57 / 255.0, blue: 0x4f / 255.0)

    var body: some View {
        Group {
            if let image {
                let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
                let pictureWidth = pictureHeight * aspect
                let plateWidth = max(160, pictureWidth + 40)

                Button {
                    if let page {
                        UIApplication.shared.open(page)
                    }
                } label: {
                    VStack(spacing: 0) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxWidth: plateWidth - 40, maxHeight: pictureHeight)
                            .padding(.top, 12)
                            .padding(.horizontal, 20)

                        if !credit.isEmpty {
                            StyledText(
                                credit,
                                size: Appearance.fontSize.smallest,
                                color: Self.creditInk,
                                lines: 1
                            )
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                            .padding(.top, 10)
                            .padding(.bottom, 8)
                        } else {
                            Spacer().frame(height: 12)
                        }
                    }
                    .frame(minWidth: 160, maxWidth: plateWidth)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .circular)
                            .fill(Self.paperColor)
                    )
                }
                .buttonStyle(.plain)
                .disabled(page == nil)
            } else {
                Color.clear
                    .frame(width: 0, height: 0)
            }
        }
        .task(id: source) {
            image = nil
            image = await ArtworkLoader.shared.image(
                source.absoluteString,
                pixels: max(512, Int(pictureHeight * 6))
            )
        }
    }
}
