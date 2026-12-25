#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Compiles the iPad app on Linux with xtool, against the SDK inside an Xcode
# that you download from Apple yourself.
#   --xcode <Xcode.xip | Xcode.app>  take the SDK from here (once)
#   --ipa                            a Release build, packed as an IPA
# Works on a copy in IPAD_BUILD_PREFIX (~/.local/opt/ipad-build), so the checkout
# stays as it is. Never signs in to Apple and never signs with an account. The
# IPA to install is the one of .github/workflows/ipad-app.yml: this one lacks
# the alternate icon.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
prefix=${IPAD_BUILD_PREFIX:-$HOME/.local/opt/ipad-build}
export CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-4}
xcode='' ipa=()
while (($#)); do
    case $1 in
        --xcode) xcode=$(realpath "${2:?--xcode needs a path}"); shift ;;
        --ipa) ipa=(--configuration release --ipa) ;;
        *) sed -n '3,12s/^# \{0,1\}//p' "$0"; exit 2 ;;
    esac
    shift
done
xtool=$root/tools/ipad-linux-xtool.sh
installed=$prefix/home/.config/xtool/components/xcode/Xcode.app

if [[ -n $xcode ]]; then
    case ${xcode##*/} in
        # as listed by xcodereleases.com
        Xcode_26.6_Apple_silicon.xip) sum=02ce6fccf6c46c12cbef005fbd48f9eaf7489912 ;;
        Xcode_26.6_Universal.xip) sum=31f49573964bb9b13f1c5f4bad83a23e3be2a44e ;;
        *) sum='' ;;
    esac
    [[ -z $sum ]] || echo "$sum  $xcode" | sha1sum -c
    IPAD_BUILD_READ=$xcode "$xtool" xcode install --slim "$xcode"
fi
sdk=$installed/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk
if [[ ! -d $sdk ]]; then
    echo "No iOS SDK yet. Download Xcode_26.6_Apple_silicon.xip from" >&2
    echo "https://developer.apple.com/download/all/?q=Xcode%2026.6 and run" >&2
    echo "  tools/ipad-linux-build.sh --xcode ~/Downloads/Xcode_26.6_Apple_silicon.xip" >&2
    exit 1
fi

rustup target list --installed | grep -qx aarch64-apple-ios || rustup target add aarch64-apple-ios
# cc and bindgen take the SDK from here instead of asking xcrun
CARGO_TARGET_DIR=$prefix/work/rust-ios SDKROOT=$sdk IPHONEOS_DEPLOYMENT_TARGET=17.0 AWS_LC_SYS_USE_SYSTEM=0 \
    CC_aarch64_apple_ios=clang CXX_aarch64_apple_ios=clang++ AR_aarch64_apple_ios=llvm-ar \
    BINDGEN_EXTRA_CLANG_ARGS_aarch64_apple_ios="-isysroot $sdk" \
    cargo rustc --manifest-path "$root/spotify-core/Cargo.toml" --locked --release \
    --no-default-features --features capi,lyric-timing --target aarch64-apple-ios --lib

tree=$prefix/work/tree
mkdir -p "$tree"
(cd "$root" && rsync -a --delete --relative \
    --exclude '/ipad/xtool*' --exclude '/ipad/.b*' --exclude '/ipad/App/Fonts' --exclude '/ipad/timing/target' \
    --exclude '/spotify-core/target' --exclude __pycache__ \
    CMakeLists.txt ipad receiver translations/ja.json spotify-core/include third_party/material-color-utilities "$tree/")
python3 -B "$tree/ipad/fetch_fonts.py"
library=$tree/spotify-core/target/aarch64-apple-ios/release
mkdir -p "$library"
cp -u --preserve=timestamps "$prefix/work/rust-ios/aarch64-apple-ios/release/libspotify_core.a" "$library/"
printf 'version: 1\nproject: MaterialAudio.xcodeproj\nscheme: MaterialAudio\nskipLSP: true\n' > "$tree/ipad/xtool.yml"

cd "$tree/ipad"
IPAD_BUILD_BIND=$tree taskset -c "0-$((CARGO_BUILD_JOBS - 1))" "$xtool" dev build "${ipa[@]}" 2>&1 |
    sed -u "s|$tree/|$root/|g; s|$root/ipad/xtool/|$tree/ipad/xtool/|g"
