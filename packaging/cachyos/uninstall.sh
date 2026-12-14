#!/usr/bin/env bash
# Removes the Swiftify that install.sh put in ~/.local. Settings, data, cache
# and the YouTube Music sign-in stay, so installing again picks them up.
# They are listed at the end for anyone who wants to remove them by hand.
#
# usage: ./uninstall.sh [--prefix DIR]   (default ~/.local)

set -euo pipefail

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
        -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option $1" >&2; exit 1 ;;
    esac
done

SHARE="$PREFIX/share"
if ! $custom_prefix && [[ "${XDG_DATA_HOME:-}" == /* ]]; then
    SHARE="$XDG_DATA_HOME"
fi

TARGET="$PREFIX/opt/swiftify"
BIN="$PREFIX/bin/swiftify"
DESKTOP="$SHARE/applications/swiftify.desktop"

if [[ -L "$BIN" && "$(readlink "$BIN")" == "$TARGET/bin/swiftify" ]]; then
    rm -f "$BIN"
fi
if desktop_key "$DESKTOP" "X-Swiftify-Install=user"; then
    rm -f -- "$DESKTOP"
fi
for source in "$TARGET"/share/icons/hicolor/*/apps/*.png; do
    [[ -f "$source" && ! -L "$source" ]] || continue
    name="$(basename "$source")"
    case "$name" in swiftify.png|material-audio.png|material-audio-alternate.png) ;; *) continue ;; esac
    size="$(basename "$(dirname "$(dirname "$source")")")"
    icon="$SHARE/icons/hicolor/$size/apps/$name"
    if [[ -f "$icon" && ! -L "$icon" ]] && cmp -s -- "$source" "$icon"; then
        rm -f -- "$icon"
    fi
done
rm -rf "$TARGET" "$TARGET.new" "$TARGET.old"
command -v update-desktop-database >/dev/null && update-desktop-database -q "$SHARE/applications" || true
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -t "$SHARE/icons/hicolor" 2>/dev/null || true

echo "removed Material Audio from $PREFIX"
echo "kept: ~/.config/material-audio, ~/.local/share/material-audio, ~/.cache/material-audio,"
echo "      Swiftify's ~/.config/Swiftify, ~/.local/share/Swiftify, ~/.cache/Swiftify and the YouTube Music sign-in"
echo "(Settings → Account → Disconnect removes the sign-in from the keyring)"
