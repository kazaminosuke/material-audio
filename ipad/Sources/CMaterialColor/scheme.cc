// SPDX-License-Identifier: GPL-3.0-or-later
// The PC app's own colour library (third_party/material-color-utilities,
// Apache-2.0), built here as one file so that both apps get the same schemes.
// It needs that folder among the header search paths.
#include "CMaterialColor.h"

#include "cpp/blend/blend.cc"
#include "cpp/cam/cam.cc"
#include "cpp/cam/hct.cc"
#include "cpp/cam/hct_solver.cc"
#include "cpp/cam/viewing_conditions.cc"
#include "cpp/contrast/contrast.cc"
#include "cpp/dislike/dislike.cc"
#include "cpp/dynamiccolor/dynamic_color.cc"
#include "cpp/dynamiccolor/dynamic_scheme.cc"
#include "cpp/dynamiccolor/material_dynamic_colors.cc"
#include "cpp/palettes/tones.cc"
#include "cpp/quantize/lab.cc"
#include "cpp/scheme/scheme_content.cc"
#include "cpp/scheme/scheme_tonal_spot.cc"
#include "cpp/temperature/temperature_cache.cc"
#include "cpp/utils/utils.cc"

void material_scheme_roles(uint32_t seed, int dark, int fidelity, uint32_t *roles)
{
    using namespace material_color_utilities;
    const Hct hct(seed | 0xff000000u);
    const DynamicScheme scheme = fidelity ? static_cast<DynamicScheme>(SchemeContent(hct, dark != 0, 0.0))
                                          : static_cast<DynamicScheme>(SchemeTonalSpot(hct, dark != 0, 0.0));
    const Argb values[] = {
        scheme.GetBackground(),
        scheme.GetOnBackground(),
        scheme.GetSurface(),
        scheme.GetSurfaceDim(),
        scheme.GetSurfaceBright(),
        scheme.GetSurfaceContainerLowest(),
        scheme.GetSurfaceContainerLow(),
        scheme.GetSurfaceContainer(),
        scheme.GetSurfaceContainerHigh(),
        scheme.GetSurfaceContainerHighest(),
        scheme.GetOnSurface(),
        scheme.GetSurfaceVariant(),
        scheme.GetOnSurfaceVariant(),
        scheme.GetInverseSurface(),
        scheme.GetInverseOnSurface(),
        scheme.GetOutline(),
        scheme.GetOutlineVariant(),
        scheme.GetShadow(),
        scheme.GetScrim(),
        scheme.GetSurfaceTint(),
        scheme.GetPrimary(),
        scheme.GetOnPrimary(),
        scheme.GetPrimaryContainer(),
        scheme.GetOnPrimaryContainer(),
        scheme.GetInversePrimary(),
        scheme.GetSecondary(),
        scheme.GetOnSecondary(),
        scheme.GetSecondaryContainer(),
        scheme.GetOnSecondaryContainer(),
        scheme.GetTertiary(),
        scheme.GetOnTertiary(),
        scheme.GetTertiaryContainer(),
        scheme.GetOnTertiaryContainer(),
        scheme.GetError(),
        scheme.GetOnError(),
        scheme.GetErrorContainer(),
        scheme.GetOnErrorContainer(),
        scheme.GetPrimaryFixed(),
        scheme.GetPrimaryFixedDim(),
        scheme.GetOnPrimaryFixed(),
        scheme.GetOnPrimaryFixedVariant(),
        scheme.GetSecondaryFixed(),
        scheme.GetSecondaryFixedDim(),
        scheme.GetOnSecondaryFixed(),
        scheme.GetOnSecondaryFixedVariant(),
        scheme.GetTertiaryFixed(),
        scheme.GetTertiaryFixedDim(),
        scheme.GetOnTertiaryFixed(),
        scheme.GetOnTertiaryFixedVariant(),
    };
    static_assert(sizeof(values) / sizeof(values[0]) == 49);
    for (Argb value : values) {
        *roles++ = value;
    }
}
