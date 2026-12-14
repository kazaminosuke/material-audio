#!/usr/bin/env bash
# Swiftify, a spotify player for desktop
# Copyright (C) 2026  shred0s
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# Builds the Spotify-disabled Release against CachyOS's own Qt and stages a
# distribution directory that installs for the current user without root:
#
#   dist/swiftify-<version>-cachyos-x86_64/
#     app/            bin/swiftify, share/swiftify/fonts, licenses, icons, desktop entry
#     install.sh      installs or updates into ~/.local (keeps settings and sign-in)
#     uninstall.sh    removes the installed app (keeps settings and sign-in)
#     README.md
#
# usage
#   tools/build-cachyos-release.sh                 build and stage
#   tools/build-cachyos-release.sh --install       build, stage and install/update
#   tools/build-cachyos-release.sh --build-dir DIR --out DIR --jobs N
#
# At most 4 parallel jobs are used (the CachyOS freeze of 2026-11-29 happened
# during an 8-job build; docs/history/cachyos-freeze-2026-11-29.md).

set -euo pipefail

SOURCE="$(cd "$(dirname "$0")/.." && pwd)"
WORKSPACE="$(cd "$SOURCE/.." && pwd)"
BUILD="$WORKSPACE/experiments/swiftify-release"
OUT="$WORKSPACE/dist"
JOBS=4
INSTALL=0

while [[ $# -gt 0 ]]; do
    case $1 in
        --build-dir) BUILD="$2"; shift 2 ;;
        --out) OUT="$2"; shift 2 ;;
        --jobs) JOBS="$2"; shift 2 ;;
        --install) INSTALL=1; shift ;;
        -h|--help) sed -n '18,35p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 1 ;;
    esac
done

fail() { echo "error: $1" >&2; exit 1; }
# Normalize leading zeroes and cap before any shell arithmetic: a very large
# unsigned argument must not bypass the limit by overflowing a shell integer.
[[ "$JOBS" =~ ^0*([1-9][0-9]*)$ ]] || fail "--jobs takes a positive number"
JOBS=${BASH_REMATCH[1]}
case $JOBS in
    1|2|3|4) ;;
    *) echo "limiting --jobs $JOBS to 4"; JOBS=4 ;;
esac
[[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]] || fail "this builds Linux x86_64 only"
for tool in cmake ninja cargo git curl patchelf pkg-config readelf python3; do
    command -v "$tool" >/dev/null || fail "$tool is missing"
done
[[ -f /usr/lib/cmake/Qt6/Qt6Config.cmake ]] || fail "the system Qt 6 is missing (pacman -S qt6-base qt6-declarative)"

VERSION="$(sed -n '/^project(Swiftify/,/VERSION/s/^ *VERSION \([0-9.]*\).*/\1/p' "$SOURCE/CMakeLists.txt")"
[[ -n "$VERSION" ]] || fail "could not read the version from CMakeLists.txt"
COMMIT="$(git -C "$SOURCE" rev-parse --short HEAD)"
DIRTY="$(git -C "$SOURCE" status --porcelain --untracked-files=no | head -1)"
NAME="swiftify-$VERSION-cachyos-x86_64"
STAGE="$OUT/$NAME"

echo "source  $SOURCE ($COMMIT${DIRTY:+, uncommitted changes})"
echo "build   $BUILD (Release, Spotify off, $JOBS jobs)"
echo "output  $STAGE"

# Keep the workspace SDK fallback, but never reuse a cached CPU-only Release.
# The system alternative is vulkan-headers, spirv-headers and shaderc.
SDK="$WORKSPACE/experiments/vulkan-sdk/prefix"
if [[ ! -f /usr/include/vulkan/vulkan.h && -z "${VULKAN_SDK:-}" && -f "$SDK/include/vulkan/vulkan.h" ]]; then
    export VULKAN_SDK="$SDK" CMAKE_PREFIX_PATH="$SDK${CMAKE_PREFIX_PATH:+:$CMAKE_PREFIX_PATH}"
fi

# Share the tarball's pinned runtime and capability checks. Only Qt is
# intentionally different: the native package uses the distribution's Qt.
pkg-config --exists libarchive 'libswresample >= 4.7' 'libavutil >= 57.28' || fail "install libarchive and ffmpeg >= 5.1"
AI_RUNTIME="$SOURCE/tools/linux-ai-runtime.sh"
WORK="$(realpath -m "$BUILD")/linux-ai"
mkdir -p "$WORK/tools"
bash "$AI_RUNTIME" prepare "$WORK"
export PKG_CONFIG_PATH="$WORK/ort/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
cmake -S "$SOURCE" -B "$BUILD" -G Ninja -U '*TIFA_RUNTIME*' \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_AUTOGEN_PARALLEL=1 \
    -DENABLE_SPOTIFY=OFF \
    -DSWIFTIFY_WITH_AI=ON -DSWIFTIFY_AI_VULKAN=ON -DSWIFTIFY_AI_TIFA=ON -DSWIFTIFY_REQUIRE_AI_RUNTIME=ON \
    -DBUILD_TESTING=OFF \
    -DCMAKE_INSTALL_PREFIX=/usr
# A single Ninja slot can launch Cargo, a nested CMake build or Qt autogen.
# Limit each of those independently; --parallel controls the outer build.
CARGO_BUILD_JOBS=1 CMAKE_BUILD_PARALLEL_LEVEL=1 nice cmake --build "$BUILD" --parallel "$JOBS"

mkdir -p "$OUT"
rm -rf "$STAGE.tmp"
cmake --install "$BUILD" --prefix "$STAGE.tmp/app"
[[ -x "$STAGE.tmp/app/bin/swiftify" ]] || fail "the install step produced no binary"
bash "$AI_RUNTIME" bundle "$STAGE.tmp/app" "$WORK"
bash "$AI_RUNTIME" verify-system-qt "$STAGE.tmp/app"
install -m 0755 "$SOURCE/packaging/cachyos/install.sh" "$SOURCE/packaging/cachyos/uninstall.sh" "$STAGE.tmp/"
sed 's|../../docs/branding-migration-ja.md|BRANDING.md|' "$SOURCE/packaging/cachyos/README.md" > "$STAGE.tmp/README.md"
install -m 0644 "$SOURCE/docs/branding-migration-ja.md" "$STAGE.tmp/BRANDING.md"
{
    echo "version=$VERSION"
    echo "commit=$COMMIT${DIRTY:+-dirty}"
    echo "built=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "qt=$(pacman -Q qt6-base 2>/dev/null | cut -d" " -f2)"
    echo "spotify=off"
    echo "ai=vulkan"
    echo "tifa=cpu"
} > "$STAGE.tmp/BUILD-INFO"
rm -rf "$STAGE"
mv "$STAGE.tmp" "$STAGE"
echo "staged $STAGE"

if (( INSTALL )); then
    "$STAGE/install.sh"
else
    echo "install or update with: $STAGE/install.sh"
fi
