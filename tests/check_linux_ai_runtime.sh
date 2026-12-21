#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Regression checks for the CachyOS installer's notice collection.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# shellcheck source=../tools/linux-ai-runtime.sh
source "$root/tools/linux-ai-runtime.sh"
check() { "$@" || { echo "FAILED: $*" >&2; exit 1; }; }

# /usr/share/licenses/cuda/README is a link to nothing on some installs.
mkdir -p "$work/licenses/cuda/nested" "$work/out" "$work/bin"
echo EULA > "$work/licenses/cuda/EULA.txt"
ln -s EULA.txt "$work/licenses/cuda/COPY"
ln -s /nonexistent/README "$work/licenses/cuda/README"
ln -s /nonexistent/other "$work/licenses/cuda/nested/broken"
echo inner > "$work/licenses/cuda/nested/NOTICE"
copy_licenses "$work/licenses/cuda" "$work/out" 2>/dev/null
check test "$(cat "$work/out/cuda/EULA.txt")" = EULA
check test "$(cat "$work/out/cuda/COPY")" = EULA
check test ! -L "$work/out/cuda/COPY"
check test "$(cat "$work/out/cuda/nested/NOTICE")" = inner
check test ! -e "$work/out/cuda/README"
check test ! -L "$work/out/cuda/README"
check test ! -e "$work/out/cuda/nested/broken"

# An empty dpkg database must not shadow pacman, and dpkg still works where
# pacman doesn't know the file.
printf '#!/bin/sh\nexit 1\n' > "$work/bin/dpkg-query"
printf '#!/bin/sh\ncase "$2" in */owned) echo pkg ;; *) exit 1 ;; esac\n' > "$work/bin/pacman"
chmod +x "$work/bin/dpkg-query" "$work/bin/pacman"
PATH="$work/bin:$PATH"
check test "$(package_database /usr/lib/owned)" = pacman
if package_database /usr/lib/unknown >/dev/null; then echo "FAILED: unknown file had an owner" >&2; exit 1; fi
printf '#!/bin/sh\nexit 0\n' > "$work/bin/dpkg-query"
check test "$(package_database /usr/lib/unknown)" = dpkg
check test "$(package_database /usr/lib/owned)" = pacman
echo "linux-ai-runtime notices: OK"
