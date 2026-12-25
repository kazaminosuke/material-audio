#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs xtool, which builds Xcode projects on Linux, in a sandbox: no network, no
# home, no session bus. It sees the system read-only and writes to its own
# folder and to those in IPAD_BUILD_BIND (colon-separated); IPAD_BUILD_READ is
# one more path to read. Fetches the pinned release on the first run. Needs
# bwrap, curl and 7z.
set -euo pipefail
prefix=${IPAD_BUILD_PREFIX:-$HOME/.local/opt/ipad-build}
version=2.0.0-beta.5
digest=40f3e09574912254486c3f27456618409e7cb305b1997e59ddbe09b4f42f14b9
xtool=$prefix/xtool-$version
if [[ ! -x $xtool/usr/bin/xtool ]]; then
    [[ $(uname -m) == x86_64 ]] || { echo "only the x86_64 release is pinned here" >&2; exit 1; }
    image=$prefix/downloads/xtool-x86_64.AppImage
    mkdir -p "$prefix/downloads"
    [[ -s $image ]] || curl -fsSL -o "$image" "https://github.com/xtool-org/xtool/releases/download/$version/xtool-x86_64.AppImage"
    echo "$digest  $image" | sha256sum -c --quiet || { rm -f "$image"; exit 1; }
    # unpacked by 7z: the image itself never runs outside the sandbox
    rm -rf "$xtool.new"
    7z x -y -o"$xtool.new" "$image" > /dev/null
    mv "$xtool.new" "$xtool"
fi
data=$prefix/home/.config/xtool
mkdir -p "$data" "$prefix/home/.cache"
binds=()
IFS=: read -ra folders <<< "${IPAD_BUILD_BIND:-}"
for folder in "${folders[@]}"; do binds+=(--bind "$folder" "$folder"); done
[[ -z ${IPAD_BUILD_READ:-} ]] || binds+=(--ro-bind "$IPAD_BUILD_READ" "$IPAD_BUILD_READ")
# xtool looks its home up in the password database, so its data is mounted there
exec bwrap --die-with-parent --unshare-net --unshare-pid --unshare-ipc \
    --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --tmpfs /run/user --tmpfs "$HOME" \
    --bind "$prefix" "$prefix" --bind "$data" "$HOME/.config/xtool" "${binds[@]}" \
    --clearenv --setenv HOME "$HOME" --setenv XDG_CACHE_HOME "$prefix/home/.cache" \
    --setenv PATH /usr/bin --setenv LANG C.UTF-8 \
    "$xtool/usr/bin/xtool" "$@"
