// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Shown while the saved sign-in is being restored (qml/views/StartupView.qml).
struct StartupView: View {
    @Environment(\.scheme) private var colors: MaterialScheme

    init() {}

    var body: some View {
        GeometryReader { geo in
            let glowSize = geo.size.width * 1.4
            ZStack {
                colors.layer0.ignoresSafeArea()

                Circle()
                    .fill(
                        LinearGradient(
                            stops: [
                                .init(color: colors.primary.opacity(0.16), location: 0.5),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: glowSize, height: glowSize)
                    .opacity(0.8)
                    .position(x: geo.size.width / 2, y: 0)

                Stickers("startup", count: 6)

                VStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(colors.primaryContainer)
                            .softShadow(
                                radius: 14,
                                blur: 14,
                                y: 5,
                                color: colors.primary.opacity(0.28)
                            )
                        Symbol("music_note", size: 34, fill: 1, color: colors.onPrimaryContainer)
                    }
                    .frame(width: 64, height: 64)

                    TitleText("Material Audio", size: Appearance.fontSize.headline, lines: 1)

                    LoadingSpinner(size: 44)

                    StyledText(
                        tr("Checking your saved Spotify login…"),
                        size: Appearance.fontSize.small,
                        color: colors.onSurfaceVariant,
                        lines: 1
                    )
                }
            }
        }
    }
}
