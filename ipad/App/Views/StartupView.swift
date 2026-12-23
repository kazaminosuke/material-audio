// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Shown while the saved sign-in is being restored (qml/views/StartupView.qml).
struct StartupView: View {
    @Environment(\.scheme) private var colors: MaterialScheme
    @State private var alternateIcon = false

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
                    Image(alternateIcon ? "PulsePreview" : "SleevePreview")
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .softShadow(
                            radius: 14,
                            blur: 14,
                            y: 5,
                            color: colors.primary.opacity(0.28)
                        )

                    TitleText("Material Audio", size: Appearance.fontSize.headline, lines: 1)

                    LoadingSpinner(size: 44)

                    StyledText(
                        tr("Checking the sign-in…"),
                        size: Appearance.fontSize.small,
                        color: colors.onSurfaceVariant,
                        lines: 1
                    )
                }
            }
        }
        .task {
            #if canImport(UIKit)
            alternateIcon = UIApplication.shared.alternateIconName == "PulseDark"
            #endif
        }
    }
}
