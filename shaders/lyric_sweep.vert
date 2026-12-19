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
// Single-pass karaoke sweep quad (LyricTextItem). The rasterized glyph texture
// is uploaded once per layout revision; only the uniform block updates while
// singing.

layout(location = 0) in vec4 position;
layout(location = 1) in vec2 texCoord;
layout(location = 2) in vec2 local;

layout(location = 0) out vec2 vTexCoord;
layout(location = 1) out vec2 vLocal;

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

void main()
{
    vTexCoord = texCoord;
    vLocal = local;
    gl_Position = qt_Matrix * position;
}
