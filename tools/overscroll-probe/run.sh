#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Linux Qt 6 probe, no host display, GPU, input, music, account or network.
# Swiftify #167 / TheFoxyyDev: optional, unmodified GPL-3.0-or-later reference.
# https://github.com/swiftify-org/swiftify/commit/70e387d5c19d7c252660a2735d48f55fb9e148b6
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
backend=${1:-software}
if [[ $backend != software && $backend != wayland ]]; then
    echo "usage: $0 [software|wayland]" >&2
    exit 2
fi
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
cd "$temp"
cp "$root/qml/motion/OverscrollStretch.qml" .
mkdir Swiftify
printf '%s\n' 'module Swiftify' 'singleton Appearance 1.0 Appearance.qml' > Swiftify/qmldir
printf '%s\n' 'pragma Singleton' 'import QtQuick' 'QtObject { property bool reduceMotion: false }' > Swiftify/Appearance.qml
reference=70e387d5c19d7c252660a2735d48f55fb9e148b6:qml/motion/OverscrollStretch.qml
modes=(none)
if git -C "$root" cat-file -e "$reference" 2>/dev/null; then
    git -C "$root" show "$reference" > Original.qml
    modes+=(upstream)
else
    echo 'Skipping optional upstream control: Swiftify #167 is not in this local Git database.' >&2
fi
modes+=(adapted horizontal reduced)
c++ -std=c++20 -fPIC -O1 -o bench "$root/tools/overscroll-probe/main.cpp" $(pkg-config --cflags --libs Qt6Quick Qt6Test)

timeout -k 3 130 bwrap --unshare-all --new-session --die-with-parent \
    --ro-bind /usr /usr --ro-bind /etc/fonts /etc/fonts \
    --symlink usr/lib /lib --symlink usr/lib /lib64 --symlink usr/bin /bin \
    --dev /dev --proc /proc --size 536870912 --tmpfs /tmp --dir /run --dir /home/test \
    --tmpfs /usr/share/dbus-1/services --ro-bind "$PWD" /bench \
    --clearenv --setenv PATH /usr/bin --setenv HOME /home/test --setenv LANG C.UTF-8 \
    --setenv XDG_RUNTIME_DIR /run/test --setenv GIO_USE_VFS local --setenv LP_NUM_THREADS 2 --setenv QT_FORCE_STDERR_LOGGING 1 \
    --chdir /bench -- sh -ec '
    umask 077; mkdir /run/test
    echo "test:x:$(id -u):$(id -g)::/home/test:/bin/sh" > /etc/passwd
    dbus-uuidgen --ensure=/etc/machine-id
    if [ "$1" = software ]; then
        export QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software
    else
        printf "output HEADLESS-1 mode 1280x900\nxwayland disable\nswaybg_command -\n" >/tmp/sway.conf
        WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
        for i in $(seq 1 100); do
            if [ -S /run/test/wayland-1 ]; then d=wayland-1; break; fi
            if [ -S /run/test/wayland-0 ]; then d=wayland-0; break; fi
            sleep .1
        done
        if [ -z "${d:-}" ]; then cat /tmp/sway.log; exit 80; fi
        test -r /usr/share/vulkan/icd.d/lvp_icd.json || { echo "Mesa lavapipe not found" >&2; exit 1; }
        export QT_QPA_PLATFORM=wayland WAYLAND_DISPLAY=$d QSG_RHI_BACKEND=vulkan VK_DRIVER_FILES=/usr/share/vulkan/icd.d/lvp_icd.json
    fi
    shift
    rc=0
    for m in "$@"; do
        if [ "$m" = horizontal ]; then ./bench adapted h || rc=$?; else ./bench "$m" || rc=$?; fi
    done
    exit "$rc"
' -- "$backend" "${modes[@]}"
