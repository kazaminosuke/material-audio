#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Work out the iPad app's colour tests anew from the PC app's own code. Run it
# after a change to src/theme, src/artwork/ArtworkPalette.cpp or
# third_party/material-color-utilities. Needs Qt's development files.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
moc=$(pkg-config --variable=libexecdir Qt6Core)/moc
flags=(-std=c++20 -O1 -fPIC "-I$root/src" "-I$root/third_party/material-color-utilities" $(pkg-config --cflags Qt6Gui Qt6Qml))
for header in theme/MaterialScheme theme/Themes; do
    "$moc" "-I$root/src" "$root/src/$header.h" -o "$work/moc_$(basename "$header").cpp"
done
c++ "${flags[@]}" -x c++ "$root/ipad/Sources/CMaterialColor/scheme.cc" "-I$root/ipad/Sources/CMaterialColor/include" \
    "$root/ipad/tools/color_goldens.cpp" "$root/src/theme/MaterialScheme.cpp" "$root/src/theme/Themes.cpp" \
    "$root/src/artwork/ArtworkPalette.cpp" "$work"/moc_*.cpp -x none $(pkg-config --libs Qt6Gui Qt6Qml) -o "$work/goldens"
QT_HASH_SEED=0 "$work/goldens" > "$root/ipad/Tests/MaterialAudioCoreTests/ColorGoldens.swift"
