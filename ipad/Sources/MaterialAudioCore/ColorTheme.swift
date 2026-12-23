// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The colour schemes people dress their desktops with, by choice in the
/// settings; each comes as a light and a dark variant (src/theme/Themes.cpp).
public struct ColorTheme: Identifiable, Sendable {
    /// Lowest, window, page, raised, raised more, line, text, subtext, muted,
    /// primary, secondary, tertiary and error.
    public struct Variant: Sendable {
        let lowest, window, page, raised, raisedMore, line, text, subtext, muted: ColorValue
        let primary, secondary, tertiary, error: ColorValue

        init(_ colors: [UInt32]) {
            let values = colors.map(ColorValue.init)
            (lowest, window, page, raised, raisedMore, line) = (values[0], values[1], values[2], values[3], values[4], values[5])
            (text, subtext, muted) = (values[6], values[7], values[8])
            (primary, secondary, tertiary, error) = (values[9], values[10], values[11], values[12])
        }
    }

    /// what the settings call it, and keep
    public let id: String
    public let name: String
    let light: Variant
    let dark: Variant

    /// Material Audio's own accent, the scheme it builds from it being the
    /// "builtin" theme.
    public static let accent = ColorValue(0xffff_3d8a)

    public static func named(_ id: String) -> ColorTheme? { families.first { $0.id == id } }

    // in-between shades a palette has no name for are blended from its own
    // neighbours, and noted where they are

    /// the light half of every Catppuccin flavour
    private static let latte = Variant([0xffef_f1f5, 0xffe6_e9ef, 0xffef_f1f5, 0xffdc_e0e8, 0xffcc_d0da, 0xffbc_c0cc,
                                        0xff4c_4f69, 0xff6c_6f85, 0xff8c_8fa1, 0xff88_39ef, 0xffea_76cb, 0xff17_9299, 0xffd2_0f39])

    public static let families: [ColorTheme] = [
        // nothing special: white or near-black grounds, greys, and the text's
        // own colour for an accent
        ColorTheme(id: "default", name: "Default",
               light: Variant([0xffff_ffff, 0xfff2_f2f3, 0xffff_ffff, 0xffeb_ebec, 0xffe1_e1e3, 0xffd0_d0d3,
                              0xff1b_1b1d, 0xff5c_5c61, 0xff8a_8a90, 0xff1b_1b1d, 0xff5c_5c61, 0xff6f_6f75, 0xffc6_2828]),
               dark: Variant([0xff0c_0c0d, 0xff11_1113, 0xff19_191b, 0xff23_2326, 0xff2e_2e31, 0xff3b_3b3f,
                              0xffec_ecee, 0xffa9_a9ae, 0xff7c_7c82, 0xffec_ecee, 0xffb4_b4b9, 0xff9a_9aa0, 0xffef_5350])),
        // spotify's own: black and its greys in the dark, white in the light,
        // and its green for the highlights. the light green is a shade deeper,
        // so it still reads on white
        ColorTheme(id: "spotify", name: "Spotify",
               light: Variant([0xffff_ffff, 0xfff0_f0f0, 0xffff_ffff, 0xfff6_f6f6, 0xffed_eded, 0xffde_dede,
                              0xff12_1212, 0xff6a_6a6a, 0xff8f_8f8f, 0xff1a_a34a, 0xff6a_6a6a, 0xff16_9c46, 0xffe9_1429]),
               dark: Variant([0xff00_0000, 0xff00_0000, 0xff12_1212, 0xff1f_1f1f, 0xff2a_2a2a, 0xff3e_3e3e,
                              0xffff_ffff, 0xffb3_b3b3, 0xff7c_7c7c, 0xff1e_d760, 0xffb3_b3b3, 0xff1d_b954, 0xfff3_727f])),
        ColorTheme(id: "catppuccin-mocha", name: "Catppuccin Mocha",
               light: latte,
               dark: Variant([0xff11_111b, 0xff18_1825, 0xff1e_1e2e, 0xff31_3244, 0xff45_475a, 0xff58_5b70,
                              0xffcd_d6f4, 0xffa6_adc8, 0xff7f_849c, 0xffcb_a6f7, 0xfff5_c2e7, 0xff94_e2d5, 0xfff3_8ba8])),
        ColorTheme(id: "catppuccin-macchiato", name: "Catppuccin Macchiato",
               light: latte,
               dark: Variant([0xff18_1926, 0xff1e_2030, 0xff24_273a, 0xff36_3a4f, 0xff49_4d64, 0xff5b_6078,
                              0xffca_d3f5, 0xffa5_adcb, 0xff80_87a2, 0xffc6_a0f6, 0xfff5_bde6, 0xff8b_d5ca, 0xffed_8796])),
        ColorTheme(id: "catppuccin-frappe", name: "Catppuccin Frappé",
               light: latte,
               dark: Variant([0xff23_2634, 0xff29_2c3c, 0xff30_3446, 0xff41_4559, 0xff51_576d, 0xff62_6880,
                              0xffc6_d0f5, 0xffa5_adce, 0xff83_8ba7, 0xffca_9ee6, 0xfff4_b8e4, 0xff81_c8be, 0xffe7_8284])),
        // rosé pine: base, surface, overlay, highlight med and high; iris, rose,
        // foam (or pine on dawn) and love
        ColorTheme(id: "rosepine", name: "Rosé Pine",
               light: Variant([0xffff_faf3, 0xfffa_f4ed, 0xffff_faf3, 0xfff2_e9e1, 0xffdf_dad9, 0xffce_cacd,
                              0xff57_5279, 0xff79_7593, 0xff98_93a5, 0xff90_7aa9, 0xffd7_827e, 0xff28_6983, 0xffb4_637a]),
               dark: Variant([0xff19_1724, 0xff19_1724, 0xff1f_1d2e, 0xff26_233a, 0xff40_3d52, 0xff52_4f67,
                              0xffe0_def4, 0xff90_8caa, 0xff6e_6a86, 0xffc4_a7e7, 0xffeb_bcba, 0xff9c_cfd8, 0xffeb_6f92])),
        ColorTheme(id: "rosepine-moon", name: "Rosé Pine Moon",
               light: Variant([0xffff_faf3, 0xfffa_f4ed, 0xffff_faf3, 0xfff2_e9e1, 0xffdf_dad9, 0xffce_cacd,
                              0xff57_5279, 0xff79_7593, 0xff98_93a5, 0xff90_7aa9, 0xffd7_827e, 0xff28_6983, 0xffb4_637a]),
               dark: Variant([0xff23_2136, 0xff23_2136, 0xff2a_273f, 0xff39_3552, 0xff44_415a, 0xff56_526e,
                              0xffe0_def4, 0xff90_8caa, 0xff6e_6a86, 0xffc4_a7e7, 0xffea_9a97, 0xff9c_cfd8, 0xffeb_6f92])),
        // gruvbox: bg0_h, bg0_s/bg0_h, bg0, bg1, bg2, bg3; fg1, fg4, gray; orange,
        // yellow, aqua and red (faded on light, bright on dark)
        ColorTheme(id: "gruvbox", name: "Gruvbox",
               light: Variant([0xfff9_f5d7, 0xfff2_e5bc, 0xfffb_f1c7, 0xffeb_dbb2, 0xffd5_c4a1, 0xffbd_ae93,
                              0xff3c_3836, 0xff7c_6f64, 0xff92_8374, 0xffaf_3a03, 0xffb5_7614, 0xff42_7b58, 0xff9d_0006]),
               dark: Variant([0xff1d_2021, 0xff1d_2021, 0xff28_2828, 0xff3c_3836, 0xff50_4945, 0xff66_5c54,
                              0xffeb_dbb2, 0xffa8_9984, 0xff92_8374, 0xfffe_8019, 0xfffa_bd2f, 0xff8e_c07c, 0xfffb_4934])),
        // nord: snow storm for the light grounds, polar night for the dark; frost
        // and aurora for the accents. nord names no mid greys, so subtext, muted
        // and the most raised light ground are blended between its own.
        ColorTheme(id: "nord", name: "Nord",
               light: Variant([0xffec_eff4, 0xffe5_e9f0, 0xffec_eff4, 0xffd8_dee9, 0xffc8_d0dc, 0xffb9_c2d0,
                              0xff2e_3440, 0xff4c_566a, 0xff7b_8394, 0xff5e_81ac, 0xffb4_8ead, 0xff8f_bcbb, 0xffbf_616a]),
               dark: Variant([0xff2e_3440, 0xff2e_3440, 0xff3b_4252, 0xff43_4c5e, 0xff4c_566a, 0xff4c_566a,
                              0xffec_eff4, 0xffd8_dee9, 0xff92_9aaa, 0xff88_c0d0, 0xff81_a1c1, 0xffa3_be8c, 0xffbf_616a])),
        // tokyo night: day for light; bg_dark, bg, bg_highlight, fg_gutter,
        // terminal black; fg, fg_dark, comment; blue, magenta, cyan, red. day's
        // fg reads under 4.5:1 on its own grounds, so its text is a step deeper.
        ColorTheme(id: "tokyonight", name: "Tokyo Night",
               light: Variant([0xffe9_e9ed, 0xffd0_d5e3, 0xffe1_e2e7, 0xffc4_c8da, 0xffb7_bcd2, 0xffa8_aecb,
                              0xff2f_51a2, 0xff61_72b0, 0xff84_8cb5, 0xff2e_7de9, 0xff98_54f1, 0xff00_7197, 0xfff5_2a65]),
               dark: Variant([0xff16_161e, 0xff16_161e, 0xff1a_1b26, 0xff29_2e42, 0xff3b_4261, 0xff41_4868,
                              0xffc0_caf5, 0xffa9_b1d6, 0xff56_5f89, 0xff7a_a2f7, 0xffbb_9af7, 0xff7d_cfff, 0xfff7_768e])),
        ColorTheme(id: "tokyonight-storm", name: "Tokyo Night Storm",
               light: Variant([0xffe9_e9ed, 0xffd0_d5e3, 0xffe1_e2e7, 0xffc4_c8da, 0xffb7_bcd2, 0xffa8_aecb,
                              0xff2f_51a2, 0xff61_72b0, 0xff84_8cb5, 0xff2e_7de9, 0xff98_54f1, 0xff00_7197, 0xfff5_2a65]),
               dark: Variant([0xff1f_2335, 0xff1f_2335, 0xff24_283b, 0xff29_2e42, 0xff3b_4261, 0xff41_4868,
                              0xffc0_caf5, 0xffa9_b1d6, 0xff56_5f89, 0xff7a_a2f7, 0xffbb_9af7, 0xff7d_cfff, 0xfff7_768e])),
        // dracula, and alucard, its light counterpart; the raised greys and the
        // subtext between foreground and comment are blended
        ColorTheme(id: "dracula", name: "Dracula",
               light: Variant([0xffff_fbeb, 0xfff2_eedc, 0xffff_fbeb, 0xffe8_e4d0, 0xffcf_cfde, 0xffcf_cfde,
                              0xff1f_1f1f, 0xff45_423a, 0xff6c_664b, 0xff64_4ac9, 0xffa3_144d, 0xff03_6a96, 0xffcb_3a2a]),
               dark: Variant([0xff19_1a21, 0xff21_222c, 0xff28_2a36, 0xff34_3746, 0xff44_475a, 0xff44_475a,
                              0xfff8_f8f2, 0xffc3_c6d7, 0xff62_72a4, 0xffbd_93f9, 0xffff_79c6, 0xff8b_e9fd, 0xffff_5555])),
        // everforest, medium contrast: bg_dim, bg0, bg2, bg3, bg4 (bg5 on light);
        // fg, grey2, grey1; green, aqua, yellow, red
        ColorTheme(id: "everforest", name: "Everforest",
               light: Variant([0xfffd_f6e3, 0xffef_ebd4, 0xfffd_f6e3, 0xffe6_e2cc, 0xffe0_dcc7, 0xffbd_c3af,
                              0xff5c_6a72, 0xff82_9181, 0xff93_9f91, 0xff8d_a101, 0xff35_a77c, 0xffdf_a000, 0xfff8_5552]),
               dark: Variant([0xff23_2a2e, 0xff23_2a2e, 0xff2d_353b, 0xff3d_484d, 0xff47_5258, 0xff4f_585e,
                              0xffd3_c6aa, 0xff9d_a9a0, 0xff85_9289, 0xffa7_c080, 0xff83_c092, 0xffdb_bc7f, 0xffe6_7e80])),
        // kanagawa: lotus for light, wave for dark; sumi ink and lotus white for
        // the grounds; crystal blue, oni violet, spring green and wave red
        ColorTheme(id: "kanagawa", name: "Kanagawa",
               light: Variant([0xfff2_ecbc, 0xffe5_ddb0, 0xfff2_ecbc, 0xffe7_dba0, 0xffe4_d794, 0xffc9_c19a,
                              0xff54_5464, 0xff71_6e61, 0xff8a_8980, 0xff4d_699b, 0xff62_4c83, 0xff6f_894e, 0xffc8_4053]),
               dark: Variant([0xff16_161d, 0xff16_161d, 0xff1f_1f28, 0xff2a_2a37, 0xff36_3646, 0xff54_546d,
                              0xffdc_d7ba, 0xffc8_c093, 0xff72_7169, 0xff7e_9cd8, 0xff95_7fb8, 0xff98_bb6c, 0xffe4_6876])),
        // solarized: base3 and base2 for light, base03 and base02 for dark, with
        // the raised steps blended beyond them; blue, cyan, yellow, red. light
        // text is base02, since base01 reads under 4.5:1 on base2.
        ColorTheme(id: "solarized", name: "Solarized",
               light: Variant([0xfffd_f6e3, 0xffee_e8d5, 0xfffd_f6e3, 0xffe6_dfcb, 0xffdd_d6c1, 0xff93_a1a1,
                              0xff07_3642, 0xff58_6e75, 0xff93_a1a1, 0xff26_8bd2, 0xff2a_a198, 0xffb5_8900, 0xffdc_322f]),
               dark: Variant([0xff00_212b, 0xff00_212b, 0xff00_2b36, 0xff07_3642, 0xff0d_4452, 0xff58_6e75,
                              0xff93_a1a1, 0xff83_9496, 0xff58_6e75, 0xff26_8bd2, 0xff2a_a198, 0xffb5_8900, 0xffdc_322f])),
        // one, from atom: one light and one dark
        ColorTheme(id: "one", name: "One",
               light: Variant([0xffff_ffff, 0xffea_eaeb, 0xfffa_fafa, 0xffe5_e5e6, 0xffdb_dbdc, 0xffd4_d4d4,
                              0xff38_3a42, 0xff69_6c77, 0xffa0_a1a7, 0xff40_78f2, 0xffa6_26a4, 0xff50_a14f, 0xffe4_5649]),
               dark: Variant([0xff1b_1d23, 0xff21_252b, 0xff28_2c34, 0xff2c_313a, 0xff3e_4451, 0xff4b_5263,
                              0xffab_b2bf, 0xff9d_a5b4, 0xff5c_6370, 0xff61_afef, 0xffc6_78dd, 0xff98_c379, 0xffe0_6c75])),
    ]

    public func roles(dark isDark: Bool) -> ColorRoles {
        let variant = isDark ? dark : light
        let page = variant.page, text = variant.text
        var roles = ColorRoles()
        roles[.background] = variant.window
        roles[.onBackground] = text
        roles[.surface] = page
        roles[.surfaceDim] = isDark ? variant.lowest : .mix(page, variant.raisedMore, 0.4)
        roles[.surfaceBright] = isDark ? variant.raisedMore : variant.lowest
        roles[.surfaceContainerLowest] = variant.lowest
        roles[.surfaceContainerLow] = page
        roles[.surfaceContainer] = .mix(page, variant.raised, 0.5)
        roles[.surfaceContainerHigh] = variant.raised
        roles[.surfaceContainerHighest] = variant.raisedMore
        roles[.onSurface] = text
        roles[.surfaceVariant] = variant.raised
        roles[.onSurfaceVariant] = variant.subtext
        roles[.inverseSurface] = text
        roles[.inverseOnSurface] = page
        roles[.outline] = variant.muted
        roles[.outlineVariant] = variant.line
        roles[.shadow] = .black
        roles[.scrim] = .black
        roles[.surfaceTint] = variant.primary

        // an accent, its container (a wash of it over the page) and what goes
        // on each. on the accent: the theme's darkest or lightest, whichever
        // reads better, or plain black or white where neither reaches 4.5:1.
        // on the container: the accent drawn toward the text until it reads.
        let darkInk = isDark ? variant.lowest : text
        let lightInk = isDark ? text : variant.lowest
        func onto(_ ground: ColorValue) -> ColorValue {
            let themed = ColorValue.contrast(ground, darkInk) >= ColorValue.contrast(ground, lightInk) ? darkInk : lightInk
            if ColorValue.contrast(ground, themed) >= 4.5 { return themed }
            return ColorValue.contrast(ground, .black) >= ColorValue.contrast(ground, .white) ? .black : .white
        }
        func ink(of tone: ColorValue, on ground: ColorValue) -> ColorValue {
            var amount = 0.45
            while amount > 0.001 {
                let candidate = ColorValue.mix(tone, text, amount)
                if ColorValue.contrast(candidate, ground) >= 4.5 { return candidate }
                amount -= 0.05
            }
            return text
        }
        func accent(_ tone: ColorValue, _ role: ColorRole, _ on: ColorRole, _ container: ColorRole, _ onContainer: ColorRole) {
            let wash = ColorValue.mix(tone, page, isDark ? 0.3 : 0.22)
            roles[role] = tone
            roles[on] = onto(tone)
            roles[container] = wash
            roles[onContainer] = ink(of: tone, on: wash)
        }
        accent(variant.primary, .primary, .onPrimary, .primaryContainer, .onPrimaryContainer)
        accent(variant.secondary, .secondary, .onSecondary, .secondaryContainer, .onSecondaryContainer)
        accent(variant.tertiary, .tertiary, .onTertiary, .tertiaryContainer, .onTertiaryContainer)
        accent(variant.error, .error, .onError, .errorContainer, .onErrorContainer)
        roles[.inversePrimary] = .mix(variant.primary, isDark ? .black : .white, 0.6)

        // the fixed roles are the same in light and dark: a pale and a deeper
        // tint of the accent, and dark ink for each
        func fixed(_ tone: ColorValue, _ pale: ColorRole, _ deeper: ColorRole, _ on: ColorRole, _ onVariant: ColorRole) {
            roles[pale] = .mix(tone, .white, 0.3)
            roles[deeper] = .mix(tone, .white, 0.6)
            roles[on] = .mix(tone, .black, 0.2)
            roles[onVariant] = .mix(tone, .black, 0.5)
        }
        fixed(variant.primary, .primaryFixed, .primaryFixedDim, .onPrimaryFixed, .onPrimaryFixedVariant)
        fixed(variant.secondary, .secondaryFixed, .secondaryFixedDim, .onSecondaryFixed, .onSecondaryFixedVariant)
        fixed(variant.tertiary, .tertiaryFixed, .tertiaryFixedDim, .onTertiaryFixed, .onTertiaryFixedVariant)
        return roles
    }
}
