#!/usr/bin/env bash
# Installs or updates Material Audio for the current user, from the distribution
# directory this script sits in. Nothing needs root.
#
#   ~/.local/opt/swiftify/                    the app (replaced as a whole on update)
#   ~/.local/bin/swiftify                     the `swiftify` command (a symlink)
#   ~/.local/share/applications/swiftify.desktop
#   ~/.local/share/icons/hicolor/*/apps/swiftify.png
#
# Settings (~/.config/material-audio), data (~/.local/share/material-audio),
# cache (~/.cache/material-audio), Swiftify's older ~/.config/Swiftify,
# ~/.local/share/Swiftify and ~/.cache/Swiftify (which the app copies to the new
# ones once, and leaves) and the YouTube Music sign-in in the Secret Service
# keyring are never touched, so an update keeps them.
#
# usage: ./install.sh [--prefix DIR]   (default ~/.local)

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PREFIX="${HOME}/.local"
custom_prefix=false
# Check only the main desktop group; desktop-action keys do not imply ownership.
desktop_key() {
    [[ -f "$1" && ! -L "$1" ]] || return 1
    awk -v key="$2" '
        /^\[Desktop Entry\]$/ {inside=1; groups++; next}
        /^\[/ {inside=0; next}
        inside && $0 == key {found++}
        END {exit !(groups == 1 && found == 1)}
    ' "$1"
}
while [[ $# -gt 0 ]]; do
    case $1 in
        --prefix) PREFIX="${2:?missing prefix}"; custom_prefix=true; shift 2 ;;
        -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 1 ;;
    esac
done
[[ "$(id -u)" -ne 0 ]] || { echo "run this as your own user, not root" >&2; exit 1; }
source_app="$HERE/app"
if [[ ! -x "$source_app/bin/swiftify" ]]; then
    source_app="$HERE"
fi
[[ -x "$source_app/bin/swiftify" && -f "$source_app/share/applications/swiftify.desktop" ]] || {
    echo "no Material Audio distribution next to this script" >&2
    exit 1
}

SHARE="$PREFIX/share"
if ! $custom_prefix && [[ "${XDG_DATA_HOME:-}" == /* ]]; then
    SHARE="$XDG_DATA_HOME"
fi

APPS="$PREFIX/opt"
TARGET="$APPS/swiftify"
BIN="$PREFIX/bin"
launcher_bin="$TARGET/bin/swiftify"
# Reject ambiguous Desktop Entry escape characters before changing an installation.
if [[ "$PREFIX" != /* || "$launcher_bin" == *'\'* || "$launcher_bin" == *'"'* || "$launcher_bin" == *'$'* \
      || "$launcher_bin" == *'`'* || "$launcher_bin" == *'%'* \
      || "$launcher_bin" == *$'\n'* || "$launcher_bin" == *$'\r'* || "$launcher_bin" == *$'\t'* ]]; then
    echo "unsupported characters in installation path: $TARGET" >&2
    exit 1
else
    launcher_bin="\"$launcher_bin\""
fi
canonical_target="$(realpath -m -- "$TARGET")"
if [[ "$source_app" == "$canonical_target" || "$source_app" == "$canonical_target/"*       || "$canonical_target" == "$source_app/"* ]]; then
    echo "run install.sh from a separately extracted archive, not inside its installation" >&2
    exit 1
fi
mkdir -p "$APPS" "$BIN" "$SHARE/applications"

# the app is copied beside the old one and swapped in, so a running Swiftify
# keeps its files until it quits
rm -rf "$TARGET.new" "$TARGET.old"
cp -a "$source_app" "$TARGET.new"
install -m 0644 "$HERE/BUILD-INFO" "$TARGET.new/BUILD-INFO" 2>/dev/null || true
if [[ -e "$TARGET" ]]; then
    mv "$TARGET" "$TARGET.old"
fi
mv "$TARGET.new" "$TARGET"
rm -rf "$TARGET.old"

# the command
if [[ -e "$BIN/swiftify" && ! -L "$BIN/swiftify" ]]; then
    echo "note: $BIN/swiftify exists and is not ours; leaving it, start $TARGET/bin/swiftify instead" >&2
else
    ln -sfn "$TARGET/bin/swiftify" "$BIN/swiftify"
fi

# the launcher entry, pointing at this install. its file name is the Wayland
# app id (main.cpp), which Hyprland and the tray match to the window
desktop="$SHARE/applications/swiftify.desktop"
if [[ -L "$desktop" ]] || { [[ -e "$desktop" ]] && ! desktop_key "$desktop" "X-Swiftify-Install=user"; }; then
    echo "note: kept your existing launcher: $desktop" >&2
else
    icon=material-audio
    if desktop_key "$desktop" "Icon=material-audio-alternate"; then
        icon=material-audio-alternate
    fi
    tmp="$(mktemp "$SHARE/applications/.swiftify.desktop.XXXXXX")"
    SWIFTIFY_DESKTOP_EXEC="$launcher_bin" SWIFTIFY_DESKTOP_ICON="$icon" awk '
        /^\[Desktop Entry\]$/ {print; print "X-Swiftify-Install=user"; next}
        /^Exec=swiftify([ ]|$)/ {sub(/^Exec=swiftify/, ""); print "Exec=" ENVIRON["SWIFTIFY_DESKTOP_EXEC"] $0; next}
        /^Icon=material-audio$/ {print "Icon=" ENVIRON["SWIFTIFY_DESKTOP_ICON"]; next}
        {print}
    ' "$TARGET/share/applications/swiftify.desktop" > "$tmp"
    chmod 0644 "$tmp"
    mv -fT -- "$tmp" "$desktop"
fi
for icon in "$TARGET"/share/icons/hicolor/*/apps/*.png; do
    [[ -f "$icon" ]] || continue
    name="$(basename "$icon")"
    case "$name" in swiftify.png|material-audio.png|material-audio-alternate.png) ;; *) continue ;; esac
    size="$(basename "$(dirname "$(dirname "$icon")")")"
    install -Dm 0644 "$icon" "$SHARE/icons/hicolor/$size/apps/$name"
done
command -v update-desktop-database >/dev/null && update-desktop-database -q "$SHARE/applications" || true
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -t "$SHARE/icons/hicolor" 2>/dev/null || true

echo "installed $(sed -n 's/^version=//p' "$HERE/BUILD-INFO" 2>/dev/null) ($(sed -n 's/^commit=//p' "$HERE/BUILD-INFO" 2>/dev/null)) into $TARGET"
case ":$PATH:" in
    *":$BIN:"*) echo "start it from the app launcher, or run: swiftify" ;;
    *) echo "start it from the app launcher, or run: $BIN/swiftify  ($BIN is not on PATH)" ;;
esac
if pgrep -x swiftify >/dev/null 2>&1; then
    echo "Material Audio is running: quit and start it again to use this version"
fi
