#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# What of the iPad app can be checked on Linux without Apple's SDK. It does not
# type-check ipad/App: tools/ipad-linux-build.sh does, given an Xcode.
#   --fast  only the checks that take a second
#   --full  also the core's tests against the PC's transport (ipad-loopback.sh)
# Builds go to IPAD_BUILD_PREFIX (~/.local/opt/ipad-build), not to the checkout;
# only --full writes to spotify-core/target, where the package looks.
set -uo pipefail
mode=${1:-}
case $mode in '' | --fast | --full) ;; *) sed -n '3,9s/^# \{0,1\}//p' "$0"; exit 2 ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)
prefix=${IPAD_BUILD_PREFIX:-$HOME/.local/opt/ipad-build}
jobs=${CARGO_BUILD_JOBS:-4}
export CARGO_BUILD_JOBS=$jobs PYTHONDONTWRITEBYTECODE=1
work=$prefix/work
mkdir -p "$work"
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
cd "$root" || exit 1
failed=0

syntax() {
    find ipad/App ipad/AppTests ipad/AppUITests ipad/Sources ipad/Tests receiver -name '*.swift' -print0 |
        xargs -0 swiftc -frontend -parse -swift-version 5
}

plist() { python3 -c 'import plistlib; plistlib.load(open("ipad/App/Info.plist", "rb"))'; }

# the asset catalog, by xtool's stand-in for actool
assets() {
    local out=$work/assets
    rm -rf "$out"
    mkdir -p "$out"
    IPAD_BUILD_READ=$root/receiver tools/ipad-linux-xtool.sh _emulate actool "$root/receiver/Assets.xcassets" \
        --compile "$out" --output-format human-readable-text --output-partial-info-plist "$out/partial.plist" \
        --app-icon AppIcon --platform iphoneos --minimum-deployment-target 17.0 --target-device ipad
    [[ -s $out/Assets.car && -s $out/partial.plist ]]
}

core() { swift build --package-path ipad --scratch-path "$work/swift" -j "$jobs"; }

# Type-checks the Rust core for the iPad. Its C needs Apple's headers, so the
# compiler is replaced by one that writes empty objects, and QuickJS's bindings
# are made from this PC's headers: this finds Rust errors and nothing in C.
rust() {
    local fake=$work/no-sdk
    mkdir -p "$fake/sdk"
    cat > "$fake/cc" <<'CC'
#!/usr/bin/env bash
args=("$@") out='' compile=''
for ((i = 0; i < $#; i++)); do
    case ${args[i]} in -c) compile=1 ;; -o) out=${args[i + 1]} ;; esac
done
[[ -z $compile || -z $out ]] || exec clang --target=arm64-apple-ios17.0 -x c -c /dev/null -o "$out"
exec clang "$@"
CC
    chmod +x "$fake/cc"
    rustup target list --installed | grep -qx aarch64-apple-ios || rustup target add aarch64-apple-ios || return
    CARGO_TARGET_DIR=$work/rust-check SDKROOT=$fake/sdk IPHONEOS_DEPLOYMENT_TARGET=17.0 AWS_LC_SYS_USE_SYSTEM=0 \
        CC_aarch64_apple_ios=$fake/cc CXX_aarch64_apple_ios=$fake/cc AR_aarch64_apple_ios=llvm-ar \
        BINDGEN_EXTRA_CLANG_ARGS_aarch64_apple_ios=--target=x86_64-linux-gnu \
        cargo check --manifest-path spotify-core/Cargo.toml --locked --no-default-features \
        --features capi,lyric-timing --target aarch64-apple-ios --lib
}

# its own home, so that no test meets the PC app's files
loopback() {
    CARGO_HOME=${CARGO_HOME:-$HOME/.cargo} RUSTUP_HOME=${RUSTUP_HOME:-$HOME/.rustup} HOME=$prefix/home \
        XDG_CONFIG_HOME=$prefix/home/.config XDG_CACHE_HOME=$prefix/home/.cache XDG_DATA_HOME=$prefix/home/.local/share \
        tools/ipad-loopback.sh --scratch-path "$work/swift" -j "$jobs"
}

run() { # <name> <command...>: its result and time go to $logs
    local name=$1 start=$EPOCHREALTIME status
    shift
    "$@" > "$logs/$name.log" 2>&1
    status=$?
    echo "$status $(((${EPOCHREALTIME/./} - ${start/./}) / 1000))" > "$logs/$name"
}

report() {
    local name=$1 status time
    read -r status time < "$logs/$name"
    if [[ $status == 0 ]]; then
        printf 'ok    %-9s %4d.%d s\n' "$name" $((time / 1000)) $((time / 100 % 10))
    else
        printf 'FAIL  %-9s\n' "$name"
        grep -E -e 'error|FAIL|failed|Traceback|: |-->' "$logs/$name.log" | head -40 | sed 's/^/      /'
        failed=1
    fi
}

quick=(syntax project strings ipa plist)
run syntax syntax &
run project python3 ipad/generate_xcodeproj.py --check &
run strings python3 ipad/check_strings.py &
run ipa python3 receiver/test_package_ipa.py &
run plist plist &
if command -v bwrap > /dev/null && command -v 7z > /dev/null; then
    quick+=(assets)
    run assets assets &
else
    echo 'skip  assets    (needs bwrap and 7z)'
fi
wait
for name in "${quick[@]}"; do report "$name"; done
if [[ $mode != --fast ]]; then
    heavy=(core rust)
    [[ $mode != --full ]] || heavy+=(loopback)
    for name in "${heavy[@]}"; do
        run "$name" "$name"
        report "$name"
    done
fi
((failed)) && echo 'FAILED' || echo 'PASSED (ipad/App is not type-checked here)'
exit $failed
