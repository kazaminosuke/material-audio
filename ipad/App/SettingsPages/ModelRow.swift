// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// A model to have on this device: what it is for, how large it is and on what
/// terms, and how far it has come while it downloads (qml/settings/ModelRow.qml).
struct ModelRow: View {
    @Environment(\.scheme) private var colors
    @Environment(\.openURL) private var openURL

    let model: TimingModel
    var about: String = ""
    var selectable: Bool = false
    var selected: Bool = false
    var rowKey: String? = nil
    var picked: (() -> Void)? = nil

    init(
        model: TimingModel,
        about: String = "",
        selectable: Bool = false,
        selected: Bool = false,
        rowKey: String? = nil,
        picked: (() -> Void)? = nil
    ) {
        self.model = model
        self.about = about
        self.selectable = selectable
        self.selected = selected
        self.rowKey = rowKey
        self.picked = picked
    }

    private var here: Bool { model.state == .ready }

    private var problem: String {
        switch model.error {
        case "":
            return ""
        case "space":
            return tr("There is not enough space for it.")
        case "damaged":
            return tr("The download was damaged. Try again.")
        default:
            return tr("The download was cut off. Try again to go on from there.")
        }
    }

    private var descriptionText: String {
        let lead = problem.isEmpty ? (about.isEmpty ? model.about : about) : problem
        let meta = Format.joined([Format.fileSize(model.size), model.license], " · ")
        return lead.isEmpty ? meta : "\(lead)\n\(meta)"
    }

    private var isBusy: Bool {
        model.state == .downloading || model.state == .checking
    }

    var body: some View {
        SettingRow(
            text: model.name,
            note: descriptionText,
            interactive: selectable && here,
            rowKey: rowKey ?? model.id,
            action: { picked?() },
            control: {
                if selectable && here {
                    Symbol(
                        selected ? "radio_button_checked" : "radio_button_unchecked",
                        size: 22,
                        color: selected ? colors.primary : colors.onSurfaceVariant
                    )
                }
                IconButton(
                    "info",
                    label: tr("About %1", model.name),
                    size: 36,
                    iconSize: 20
                ) {
                    openURL(model.page)
                }
                ModelAction(model: model, removable: true)
            },
            content: {
                if isBusy {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(colors.secondaryContainer)
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(colors.primary)
                                .frame(width: proxy.size.width * max(0, min(1, model.progress)))
                        }
                    }
                    .frame(height: 4)
                }
            }
        )
    }
}
