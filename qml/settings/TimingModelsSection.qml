/*
 * Swiftify, a spotify player for desktop
 * Copyright (C) 2026  shred0s
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

pragma ComponentBehavior: Bound
import QtQuick
import Swiftify

// Keep model management available in both modes. Switching to Automatic
// leaves the manual pick alone; only the installed models can be used.
ContentSection {
    title: qsTr("Lyrics Timing")
    symbol: "timer"

    ConfigSelection {
        objectName: "timingModelMode"
        text: qsTr("Model selection")
        note: qsTr("Automatic chooses a compatible model for each song from the ones already installed. It never downloads a model.")
        keywords: qsTr("Manual") + " " + qsTr("Automatic")
        currentIndex: AiModels.automaticTimingModel ? 1 : 0
        segments: [
            Segment { text: qsTr("Manual") },
            Segment { text: qsTr("Automatic") }
        ]
        onActivated: (index) => AiModels.automaticTimingModel = index === 1
    }

    Repeater {
        model: AiModels.timing

        delegate: ModelRow {
            required property AiModel modelData
            model: modelData
            objectName: {
                switch (modelData.modelId) {
                case "w2v-bert-lyrics": return "modelTiming"
                case "hubert-ja": return "modelTimingJapanese"
                case "mms-300m": return "modelTimingLatin"
                default: return "modelTiming_" + modelData.modelId
                }
            }
            about: {
                switch (modelData.modelId) {
                case "w2v-bert-lyrics": return qsTr("For songs in any language. A graphics card makes it many times faster.")
                case "hubert-ja": return qsTr("Compact model for Japanese phonemes. Runs on the CPU.")
                case "mms-300m":
                    return qsTr("Latin letters and romanized Japanese. CPU only. For non-commercial use only.")
                        + " " + qsTr("Manual selection only.")
                case "wav2vec2-en-960h":
                    return qsTr("Experimental CPU model for English lyrics only. It was trained on speech. Lyrics may appear well before or after the vocals.")
                        + " " + qsTr("Manual selection only.")
                case "wav2vec2-ja-xlsr":
                    return qsTr("Experimental alignment of existing Japanese lyrics for songs up to 9 minutes. CPU only. Supports a limited set of kana and kanji, not Latin letters or digits.")
                        + " " + qsTr("Manual selection only.")
                default: return ""
                }
            }
            selectable: !AiModels.automaticTimingModel
            selected: selectable && AiModels.ear === modelData
            onPicked: AiModels.chooseEar(modelData)
        }
    }
}
