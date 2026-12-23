// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The models that work on lyrics: which are on this device, and where they
/// run. What is done with them is under Lyrics Tools, beside the lyrics
/// (qml/settings/AiPage.qml).
struct AiPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        SettingsPage {
            NoteText(
                tr("Models run on this computer: neither songs nor lyrics leave it, and no account is needed. Only the models themselves are downloaded, from Hugging Face."),
                available: app.lyricsTools.available
            )
            NoteText(
                tr("This build came without the program that runs the models."),
                available: !app.lyricsTools.available
            )

            TimingModelsSection(available: app.lyricsTools.available)
        }
    }
}
