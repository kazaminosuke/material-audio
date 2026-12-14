#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
set -euo pipefail
source_dir="$(cd "$(dirname "$0")/.." && pwd)"
sandbox="$(mktemp -d)"
trap 'rm -rf -- "$sandbox"' EXIT
export HOME="$sandbox/home"
export XDG_DATA_HOME="$sandbox/xdg data"
mkdir -p "$HOME/.config/Swiftify" "$XDG_DATA_HOME/Swiftify"
printf '[General]\nalternateAppIcon=true\n' > "$HOME/.config/Swiftify/Swiftify.ini"
printf 'local index\n' > "$XDG_DATA_HOME/Swiftify/library-test"

release="$sandbox/release"
app="$release/app"
mkdir -p "$app/bin" "$app/share/applications" "$app/share/icons/hicolor/32x32/apps"
cp "$source_dir"/packaging/cachyos/{install,uninstall}.sh "$release"
cp "$source_dir/packaging/swiftify.desktop" "$app/share/applications"
printf '#!/bin/sh\nexit 0\n' > "$app/bin/swiftify"
chmod +x "$app/bin/swiftify"
icons="$app/share/icons/hicolor/32x32/apps"
cp "$source_dir/packaging/icons/material-audio/linux/default-32.png" "$icons/swiftify.png"
cp "$icons/swiftify.png" "$icons/material-audio.png"
cp "$source_dir/packaging/icons/material-audio/linux/alternate-32.png" "$icons/material-audio-alternate.png"

bash "$release/install.sh"
desktop="$XDG_DATA_HOME/applications/swiftify.desktop"
grep -qx 'Name=Material Audio' "$desktop"
grep -qx 'Icon=material-audio' "$desktop"
grep -qx 'StartupWMClass=swiftify' "$desktop"
grep -qx 'X-Swiftify-Install=user' "$desktop"
test "$(readlink "$HOME/.local/bin/swiftify")" = "$HOME/.local/opt/swiftify/bin/swiftify"
test -f "$XDG_DATA_HOME/icons/hicolor/32x32/apps/material-audio-alternate.png"
if command -v desktop-file-validate >/dev/null; then desktop-file-validate "$desktop"; fi

sed -i 's/^Icon=material-audio$/Icon=material-audio-alternate/' "$desktop"
bash "$release/install.sh"
grep -qx 'Icon=material-audio-alternate' "$desktop"

# An independent/custom XDG entry is not owned by the installer.
sed -i '/^X-Swiftify-Install=user$/d' "$desktop"
printf '# user customizations\nX-Swiftify-Install=user\n' >> "$desktop"
# The marker above is in a Desktop Action, not the main group.
cp "$desktop" "$sandbox/custom.desktop"
bash "$release/install.sh"
cmp "$desktop" "$sandbox/custom.desktop"

# A prefix containing spaces must still have a valid Exec, including actions.
prefix="$sandbox/custom prefix"
bash "$release/install.sh" --prefix "$prefix"
entry="$prefix/share/applications/swiftify.desktop"
grep -Fqx "Exec=\"$prefix/opt/swiftify/bin/swiftify\" --play-pause" "$entry"
if command -v desktop-file-validate >/dev/null; then desktop-file-validate "$entry"; fi
# CI tarballs use a flat app directory, not a child named app.
flat="$sandbox/release-flat"
cp -a "$app" "$flat"
cp "$release"/{install,uninstall}.sh "$flat"
sed -i 's/^Icon=material-audio$/Icon=material-audio-alternate/' "$entry"
bash "$flat/install.sh" --prefix "$prefix"
grep -qx 'Icon=material-audio-alternate' "$entry"
if bash "$prefix/opt/swiftify/install.sh" --prefix "$prefix"; then
    echo 'self-update should have failed' >&2
    exit 1
fi
bash "$release/uninstall.sh" --prefix "$prefix"
test ! -e "$entry"
test ! -e "$prefix/share/icons/hicolor/32x32/apps/material-audio-alternate.png"

mkdir -p "$XDG_DATA_HOME/icons/hicolor/96x96/apps"
printf 'an icon the installer did not create\n' > "$XDG_DATA_HOME/icons/hicolor/96x96/apps/swiftify.png"
printf 'my modified icon\n' > "$XDG_DATA_HOME/icons/hicolor/32x32/apps/material-audio.png"
bash "$release/uninstall.sh"
test ! -e "$XDG_DATA_HOME/icons/hicolor/32x32/apps/material-audio-alternate.png"
grep -qx 'my modified icon' "$XDG_DATA_HOME/icons/hicolor/32x32/apps/material-audio.png"
grep -qx 'an icon the installer did not create' "$XDG_DATA_HOME/icons/hicolor/96x96/apps/swiftify.png"
cmp "$desktop" "$sandbox/custom.desktop"
grep -qx 'alternateAppIcon=true' "$HOME/.config/Swiftify/Swiftify.ini"
grep -qx 'local index' "$XDG_DATA_HOME/Swiftify/library-test"
echo 'CachyOS branding: same-ID upgrade, icon persistence, custom entry, prefix, uninstall and user-state checks passed.'
