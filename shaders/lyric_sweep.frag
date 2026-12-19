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

#version 440
// Single-pass karaoke sweep (LyricTextItem): blends premultiplied sung and
// upcoming colors smoothly across the active row's soft edge while keeping
// earlier rows fully sung, later rows upcoming, and color emoji intact.

layout(location = 0) in vec2 vTexCoord;
layout(location = 1) in vec2 vLocal;

layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    float pad0;
    float pad1;
    float pad2;
    vec4 sungColor;
    vec4 upcomingColor;
    // x = activeTop, y = activeBottom, z = sweepCenter, w = invEdge
    vec4 sweep;
};

layout(binding = 1) uniform sampler2D glyphs;

void main()
{
    vec4 sample_ = texture(glyphs, vTexCoord);
    if (sample_.a <= 0.0001) {
        fragColor = vec4(0.0);
        return;
    }
    float w;
    if (vLocal.y < sweep.x) {
        w = 1.0;
    } else if (vLocal.y >= sweep.y) {
        w = 0.0;
    } else if (sweep.w <= 0.0) {
        w = vLocal.x <= sweep.z ? 1.0 : 0.0;
    } else {
        w = clamp(0.5 + (sweep.z - vLocal.x) * sweep.w, 0.0, 1.0);
    }
    vec4 tint = mix(upcomingColor, sungColor, w);
    vec4 mono = tint * sample_.a;
    vec4 emoji = sample_ * mix(upcomingColor.a, sungColor.a, w);
    float colorness = clamp((sample_.a - min(sample_.r, min(sample_.g, sample_.b))) * 16.0, 0.0, 1.0);
    fragColor = mix(mono, emoji, colorness) * qt_Opacity;
}
