// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// The 49 roles of a Material 3 scheme built from `seed`, as opaque ARGB in the
/// order of MaterialScheme::Role (src/theme/MaterialScheme.h). `fidelity` keeps
/// the seed's own chroma, for a cover's colour; without, the scheme is tonal spot.
void material_scheme_roles(uint32_t seed, int dark, int fidelity, uint32_t *roles);

#ifdef __cplusplus
}
#endif
