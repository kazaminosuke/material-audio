// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Resolves effective window & status-bar safe-area insets on iPadOS/iOS so
/// top chrome never overlaps the status bar (even when SwiftUI reports
/// `safeAreaInsets.top == 0` in landscape) and never double-pads when SwiftUI
/// has already shifted the root view down.
@MainActor
enum WindowSafeArea {
    static let ipadFallbackStatusBarHeight: CGFloat = 24

    #if canImport(UIKit)
    private static func activeSceneAndWindow() -> (UIWindowScene?, UIWindow?) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
        let window = scene?.keyWindow
            ?? scene?.windows.first(where: \.isKeyWindow)
            ?? scene?.windows.first
        return (scene, window)
    }
    #endif

    /// Maximum of SwiftUI's reported top inset, the active window's top safe
    /// area inset, and the visible status bar height (with a 24 pt iPad
    /// fallback when the status bar is visible but its frame is unavailable).
    static func effectiveTopInset(reportedTopInset: CGFloat) -> CGFloat {
        let reported = max(0, reportedTopInset)
        #if canImport(UIKit)
        let (scene, window) = activeSceneAndWindow()
        let windowTopInset = max(0, window?.safeAreaInsets.top ?? 0)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let visibleStatusBarHeight: CGFloat
        if let manager = scene?.statusBarManager {
            if manager.isStatusBarHidden {
                visibleStatusBarHeight = 0
            } else {
                let height = manager.statusBarFrame.height
                visibleStatusBarHeight = height > 0 ? height : (isPad ? ipadFallbackStatusBarHeight : 0)
            }
        } else {
            visibleStatusBarHeight = isPad ? ipadFallbackStatusBarHeight : 0
        }
        return max(reported, windowTopInset, visibleStatusBarHeight)
        #else
        return reported
        #endif
    }

    /// Portion of `effectiveTopInset` not already applied by SwiftUI's layout
    /// positioning of `proxy` in window coordinates.
    static func unappliedTopInset(in proxy: GeometryProxy) -> CGFloat {
        let effective = effectiveTopInset(reportedTopInset: proxy.safeAreaInsets.top)
        let applied = max(0, proxy.frame(in: .global).minY)
        return max(0, effective - applied)
    }

    /// Full window safe-area insets combining SwiftUI's reported insets with
    /// the active `UIWindow` safe area and visible status bar height.
    static func resolvedInsets(reported: EdgeInsets) -> EdgeInsets {
        #if canImport(UIKit)
        let (_, window) = activeSceneAndWindow()
        let windowInsets = window?.safeAreaInsets ?? .zero
        let rtl = UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft
        let windowLeading = max(0, rtl ? windowInsets.right : windowInsets.left)
        let windowTrailing = max(0, rtl ? windowInsets.left : windowInsets.right)
        return EdgeInsets(
            top: effectiveTopInset(reportedTopInset: reported.top),
            leading: max(0, max(reported.leading, windowLeading)),
            bottom: max(0, max(reported.bottom, windowInsets.bottom)),
            trailing: max(0, max(reported.trailing, windowTrailing))
        )
        #else
        return reported
        #endif
    }
}
