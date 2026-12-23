// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

extension View {
    /// Where the PC stretches a list pulled past its end
    /// (`qml/motion/OverscrollStretch.qml`), the iPad keeps the system's bounce.
    ///
    /// The stretch needs the pull past the edge and the end of the flick, with
    /// the bounce itself off. SwiftUI tells of neither before iOS 18
    /// (`onScrollGeometryChange`), and a scroll view with its bounce off reports
    /// no pull at all, so on iOS 17 this leaves the scroll view as it is. The
    /// call marks the lists that stretch on the PC.
    func overscrollStretch(horizontal: Bool = false) -> some View {
        self
    }
}
