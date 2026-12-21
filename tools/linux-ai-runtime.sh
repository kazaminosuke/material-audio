#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Linux tarball and native CachyOS release steps. No model files are installed.
set -euo pipefail
export LC_ALL=C
version=1.32.0
archive="onnxruntime-linux-x64-$version.tgz"
url="https://github.com/microsoft/onnxruntime/releases/download/v$version/$archive"
sha=bb169b7e374731730d2ae406fb39de7be4b315f413a9132efe896261c31bb503
fail() { echo "Linux AI runtime: $*" >&2; exit 1; }

prepare() {
    local work=$1 sdk="$1/ort" file="$1/tools/$archive"
    if [[ ! -f "$file" ]] || ! echo "$sha  $file" | sha256sum --check --status; then
        curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 -o "$file" "$url"
    fi
    echo "$sha  $file" | sha256sum --check || fail "incorrect ONNX Runtime checksum"
    mkdir -p "$sdk"
    tar -xzf "$file" --strip-components=1 -C "$sdk"
    [[ $(cat "$sdk/VERSION_NUMBER") == "$version" ]] || fail "incorrect SDK version"
    grep -q 'MIT License' "$sdk/LICENSE" || fail "unknown ONNX Runtime license"
    # The official Linux archive ships a .pc for /usr/local/lib64, not
    # the layout of its own headers and libraries. Make it relocatable.
    sed -i -e 's|^prefix=.*|prefix=${pcfiledir}/../..|' \
        -e 's|^libdir=.*|libdir=${prefix}/lib|' \
        -e 's|^includedir=.*|includedir=${prefix}/include|' "$sdk/lib/pkgconfig/libonnxruntime.pc"
    PKG_CONFIG_PATH="$work/ort/lib/pkgconfig" pkg-config --exact-version="$version" libonnxruntime
}

# Copy a distro's license directory, following links. Some packages ship
# links into parts that aren't installed (cuda's README): record those and
# carry on, since a dangling link holds no notice to redistribute.
copy_licenses() {
    local from=${1%/} to=$2 file name
    to="$to/$(basename "$from")"
    mkdir -p "$to"
    while IFS= read -r -d '' file; do
        name=${file#"$from"/}
        if [[ ! -e $file ]]; then
            echo "Linux AI runtime: skipping broken license link $file" >&2
            continue
        fi
        if [[ -d $file ]]; then
            cp -rL "$file" "$to/$name" 2>/dev/null || copy_licenses "$file" "$(dirname "$to/$name")"
        else
            mkdir -p "$(dirname "$to/$name")"
            cp -L "$file" "$to/$name"
        fi
    done < <(find "$from" -mindepth 1 -maxdepth 1 -print0)
}

# Which package database owns $1. A stray dpkg-query on an Arch system (some
# tools install one) has an empty database, so ask who knows the file rather
# than which command exists.
package_database() {
    if command -v pacman >/dev/null && pacman -Qoq "$1" >/dev/null 2>&1; then
        echo pacman
    elif command -v dpkg-query >/dev/null &&
        { dpkg-query -S "$1" >/dev/null 2>&1 || dpkg-query -S "${1#/usr}" >/dev/null 2>&1; }; then
        echo dpkg
    else
        return 1
    fi
}

# Distro notices frequently refer to files on the build host. Ship the
# referenced runtime licenses even on systems with no package-specific copy.
runtime_notices() {
    local licenses=$1 runtime=$2 sdk=$3 pair text pkg dest="$1/tifa-runtime/common-licenses"
    mkdir -p "$dest"
    for pair in GPL-2:GPL-2.0-or-later GPL-3:GPL-3.0-or-later LGPL-2:LGPL-2.0-or-later \
                LGPL-2.1:LGPL-2.1-or-later LGPL-3:LGPL-3.0-or-later Apache-2.0:Apache-2.0 CC0-1.0:CC0-1.0; do
        text="/usr/share/common-licenses/${pair%:*}"
        [[ -s $text ]] || text="/usr/share/licenses/spdx/${pair#*:}.txt"
        [[ -s $text ]] || fail "missing $pair (install base-files or licenses)"
        install -m644 "$text" "$dest/${pair%:*}"
    done
    # The Vulkan backend includes Khronos headers, not a driver or an ICD.
    for pkg in libvulkan-dev vulkan-headers spirv-headers; do
        if [[ -s /usr/share/doc/$pkg/copyright ]]; then
            install -m644 "/usr/share/doc/$pkg/copyright" "$licenses/$pkg.copyright"
        elif [[ -d /usr/share/licenses/$pkg ]]; then
            copy_licenses "/usr/share/licenses/$pkg" "$licenses"
        fi
    done
    {
        echo "Material Audio helpers: GPL-3.0-or-later. See LICENSE, ai-crates.LICENSE, llama.cpp.LICENSE, mecab-ipadic.NOTICE, w2v-bert-lyrics.LICENSE, opencc.LICENSE and cmudict.LICENSE."
        echo "Vulkan loader and GPU drivers: supplied by host. No TIFA model weights included."
        echo "ONNX Runtime (MIT) sources: https://github.com/microsoft/onnxruntime/tree/$(cat "$sdk/GIT_COMMIT_ID")"
        echo "See tifa-runtime/ for third-party notices and tifa-runtime/common-licenses/ for license texts."
        echo "Distro libraries: RPATH adjusted on $(date -u +%F) by tools/linux-ai-runtime.sh (patchelf)."
        echo "Redistributors: keep matching sources, patches and build scripts available alongside binaries."
    } >> "$licenses/ai-runtime.txt"
    # Query the two actual shipped FFmpeg libraries, not a host ffmpeg CLI.
    env -u LD_LIBRARY_PATH python3 -I -B - "$runtime" >> "$licenses/ai-runtime.txt" <<'PY'
import ctypes, pathlib, sys
for name in ("avutil", "swresample"):
    path, = pathlib.Path(sys.argv[1]).glob(f"lib{name}.so.*")
    lib = ctypes.CDLL(str(path.resolve()))
    def read(field):
        fn = getattr(lib, f"{name}_{field}")
        fn.restype = ctypes.c_char_p
        return fn().decode()
    license, flags = read("license"), read("configuration")
    if "--enable-nonfree" in flags or license not in {
        "GPL version 2 or later", "GPL version 3 or later",
        "LGPL version 2.1 or later", "LGPL version 3 or later",
    }:
        sys.exit(f"Cannot redistribute {path.name}: {license}")
    # Custom builds may put private local paths in unrelated configure arguments.
    relevant = [opt for opt in flags.split() if opt in ("--enable-gpl", "--enable-version3")]
    print(f"FFmpeg {path.name}: {license}; --enable-nonfree absent", *relevant)
PY
}

bundle() {
    local root=$1 sdk="$2/ort" bin="$1/lib/swiftify" licenses="$1/share/licenses/swiftify"
    local runtime="$bin/tifa-runtime" name source owner copyright deps srcid database
    mkdir -p "$runtime" "$licenses/tifa-runtime"
    chmod 755 "$bin" "$bin/swiftify-ai" "$bin/swiftify-tifa"
    for name in LICENSE ThirdPartyNotices.txt Privacy.md; do
        install -m644 "$sdk/$name" "$licenses/tifa-runtime/onnxruntime.$name"
    done
    printf '\nLinux release: ggml Vulkan + CPU, TIFA CPU\n%s\nSHA-256 %s\n' "$url" "$sha" > "$licenses/ai-runtime.txt"
    # Only the worker needs these. Never inject a second FFmpeg, archive,
    # ICU or XML implementation into Qt, desktop plugins or the player.
    # Read SONAMEs from the linked binary, not unversioned development links.
    install -m644 "$sdk/lib/libonnxruntime.so.1" "$runtime/libonnxruntime.so.1"
    patchelf --set-rpath '$ORIGIN/tifa-runtime:$ORIGIN/..' "$bin/swiftify-tifa"
    deps=$(env -u LD_LIBRARY_PATH ldd "$bin/swiftify-tifa")
    [[ $deps != *"not found"* ]] || fail "$deps"
    while read -r name _ source _; do
        case "$name" in
            libarchive.so.*|libswresample.so.*|libavutil.so.*|libsoxr.so.*|libgomp.so.*|libxml2.so.*|libicu*.so.*|libnettle.so.*|libvpl.so.*|libmfx.so.*|libOpenCL.so.*|libva*.so.*|libvdpau.so.*) ;;
            *) continue ;;
        esac
        # linuxdeploy may already have supplied the exact ICU required by
        # Qt. Reuse that one without trying to attribute a Qt SDK file to apt.
        [[ $source != "$root/"* ]] || continue
        source=$(realpath "$source")
        install -m644 "$source" "$runtime/$name"
        patchelf --set-rpath '$ORIGIN:$ORIGIN/../..' "$runtime/$name"
        # Distribution copyright files include upstream source and license
        # terms. Keep versions beside the dependency inventory for rebuilds.
        database=$(package_database "$source") || fail "no package ownership data for $source"
        if [[ $database == dpkg ]]; then
            owner=$(dpkg-query -S "$source" 2>/dev/null || dpkg-query -S "${source#/usr}")
            owner=${owner%%:*}
            copyright="/usr/share/doc/$owner/copyright"
            dpkg-query -W -f='${Package} ${Version}\n' "$owner" >> "$licenses/ai-runtime.txt"
            srcid=$(dpkg-query -W -f='${source:Package}/${source:Version}' "$owner")
            if grep -qx 'ID=ubuntu' /etc/os-release; then
                echo "Source: https://launchpad.net/ubuntu/+source/$srcid" >> "$licenses/ai-runtime.txt"
            elif grep -qx 'ID=debian' /etc/os-release; then
                echo "Source: https://snapshot.debian.org/package/$srcid/" >> "$licenses/ai-runtime.txt"
            fi
            install -m644 "$copyright" "$licenses/tifa-runtime/$owner.copyright"
        else
            owner=$(pacman -Qoq "$source")
            pacman -Q "$owner" >> "$licenses/ai-runtime.txt"
            pacman -Qi "$owner" | grep '^Licenses ' >> "$licenses/ai-runtime.txt"
            if [[ -d /usr/share/licenses/$owner ]]; then
                copy_licenses "/usr/share/licenses/$owner" "$licenses/tifa-runtime"
            fi
        fi
    done <<< "$deps"
    runtime_notices "$licenses" "$runtime" "$sdk"
}

verify() {
    local root bin ai worker deps license lib icd=${2:-} qt_dir
    root=$(realpath "$1")
    bin="$root/lib/swiftify"
    ai="$bin/swiftify-ai"
    worker="$bin/swiftify-tifa"
    cd /
    for lib in "$bin" "$ai" "$worker"; do
        [[ ! -L $lib && -x $lib && -O $lib ]] || fail "invalid helper path $lib"
        [[ -z $(find "$lib" -maxdepth 0 -perm /6022 -print) ]] || fail "unsafe permission: $lib"
    done
    for license in LICENSE ThirdPartyNotices.txt Privacy.md; do
        [[ -s "$root/share/licenses/swiftify/tifa-runtime/onnxruntime.$license" ]] || fail "missing $license"
    done
    [[ -z $(find "$root" \( -iname '*.onnx' -o -iname '*.pt' -o -iname '*.safetensors' -o -iname '*tifa*.zip' -o -size 146909691c \) -print) ]] || fail "model files in release"
    deps=$(env -u LD_LIBRARY_PATH ldd "$worker")
    [[ $deps != *"not found"* ]] || fail "$deps"
    for lib in libonnxruntime libarchive libswresample libavutil; do
        [[ $deps == *"$lib.so."*" => $bin/tifa-runtime/$lib.so."* ]] || fail "$lib missing or resolved outside private runtime: $deps"
    done
    if [[ ${3:-} == system ]]; then
        qt_dir=$(pkg-config --variable=libdir Qt6Core) || fail "missing system Qt6Core.pc"
        [[ -n $qt_dir && $(awk '$1 == "libQt6Core.so.6" { print $3 }' <<< "$deps") -ef "$qt_dir/libQt6Core.so.6" ]] ||
            fail "Qt not loaded from system: $deps"
    else
        [[ $deps == *"libQt6Core.so.6 => $bin/../libQt6Core.so.6"* ]] || fail "Qt not loaded from package: $deps"
    fi
    [[ $(env -i ORT_DISABLE_TELEMETRY=1 "$worker" --capabilities) == "swiftify-tifa/1 cpu" ]] || fail "TIFA protocol"
    [[ $(env -i ORT_DISABLE_TELEMETRY=1 "$worker" --self-test) == "swiftify-tifa/1 cpu onnxruntime=$version ok" ]] || fail "TIFA compute"
    echo "TIFA CPU: ONNX Runtime $version and resampler OK"
    [[ $(readelf -d "$ai") == *'Shared library: [libvulkan.so.1]'* ]] || fail "AI helper was built without Vulkan"
    env -i VK_ICD_FILENAMES=/dev/null "$ai" --probe-cpu
    env -i VK_ICD_FILENAMES=/dev/null "$ai" <<<'{"id":1,"job":"about"}' |
        python3 -c 'import json,sys; r=json.load(sys.stdin); sys.exit(not (r["id"] == 1 and r["result"]["vulkan"] is True and r["result"]["gpus"] == []))'
    if [[ -n $icd ]]; then
        # Never enable llvmpipe as a GPU for normal playback. Force only this
        # process to dispatch an actual ggml graph to the software ICD.
        [[ -f $icd ]] || fail "missing test ICD"
        timeout 120 env -i VK_ICD_FILENAMES="$icd" GGML_VK_VISIBLE_DEVICES=0 LP_NUM_THREADS=2 "$ai" --probe-vulkan
        echo "Software Vulkan graph OK ($icd); not a hardware benchmark"
    fi
}

# Sourced by tests/check_linux_ai_runtime.sh for the functions above.
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

case "${1:-}" in
    prepare) prepare "$2" ;;
    bundle) bundle "$2" "$3" ;;
    verify) verify "$2" "${3:-}" ;;
    verify-system-qt) verify "$2" "${3:-}" system ;;
    *) fail "expected prepare WORK | bundle ROOT WORK | verify ROOT [TEST_ICD] | verify-system-qt ROOT [TEST_ICD]" ;;
esac
