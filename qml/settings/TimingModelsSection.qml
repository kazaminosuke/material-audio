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
                case "tifa-ja-st":
                    return qsTr("Experimental Japanese singing boundaries on CPU. Requires w2v-BERT. Other songs use w2v-BERT alone.")
                        + " " + qsTr("TextGrid2oto export of openvpi/TIFA. Non-commercial use only. Share adaptations under the same terms.")
                        + " " + qsTr("Manual selection only.")
                case "mms-300m":
                    return qsTr("Latin letters and romanized Japanese. CPU only. For non-commercial use only.")
                        + " " + qsTr("Manual selection only.")
                default: return ""
                }
            }
            selectable: !AiModels.automaticTimingModel
                && (modelData.modelId !== "tifa-ja-st"
                    || AiModels.timing[0].state === AiModel.Ready
                    || (AiModels.timing[1].state === AiModel.Ready && AiModels.device !== "gpu"))
            selected: selectable && AiModels.ear === modelData
            onPicked: AiModels.chooseEar(modelData)
        }
    }

    SettingRow {
        objectName: "lastTimingBackend"
        readonly property var run: LyricsTools.timingBackend
        available: !!run.backend
        text: qsTr("Last completed timing inference")
        searchableNote: ""
        note: {
            if (!run.backend) return ""
            const mode = run.mode === "ahead" ? qsTr("Lookahead")
                : run.mode === "current" ? qsTr("Current song") : qsTr("Manual")
            const engine = run.backend === "rten-cpu" ? qsTr("RTen (CPU only)")
                : run.backend === "ggml-vulkan" ? "ggml (Vulkan)"
                : run.backend === "ggml-gpu" ? "ggml (GPU)" : "ggml (CPU)"
            let description = mode + " · " + run.model + " · " + engine
            if (run.refined) description += " + TIFA (ONNX Runtime, CPU)"
            switch (run.fallback) {
            case "no-vulkan": return description + "\n" + qsTr("This helper was built without Vulkan.")
            case "no-gpu": return description + "\n" + qsTr("No compatible GPU was detected.")
            case "integrated-only": return description + "\n" + qsTr("Only integrated graphics were detected.")
            case "low-vram": return description + "\n" + qsTr("Not enough free graphics memory.")
            case "gpu-load": return description + "\n" + qsTr("The GPU could not start the model.")
            default: return description
            }
        }
    }
    LyricsPreparationStatus { objectName: "aiLyricsPreparationStatus" }
}
