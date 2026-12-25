#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the iPad client's tests against the PC's real SA01 transport on
# loopback: spotify-core serves, `swift test` connects. It runs every test of the
# package, which links the core. Needs cargo and swift.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# A static library cannot carry a system AWS-LC; build the bundled one, as CMake does.
export AWS_LC_SYS_USE_SYSTEM=0
# what ipad/Package.swift links for; C code goes by the SDK otherwise
[[ $(uname) != Darwin ]] || export MACOSX_DEPLOYMENT_TARGET=14.0
export CARGO_BUILD_JOBS=${CARGO_BUILD_JOBS:-4}
work=$(mktemp -d)
server=
trap '[[ -z $server ]] || { pkill -P "$server"; kill "$server"; } 2>/dev/null || true; rm -rf "$work"' EXIT
core=(cargo test --manifest-path "$root/spotify-core/Cargo.toml" --locked --no-default-features --features capi --lib)
"${core[@]}" --no-run
# the Swift package links the release library
cargo build --manifest-path "$root/spotify-core/Cargo.toml" --locked --release --no-default-features --features capi,lyric-timing
SA01_ADDRESS_FILE="$work/address" "${core[@]}" -- --ignored --exact ai_offload::tests::serve_for_the_ipad_client &
server=$!
for _ in $(seq 300); do
    [[ -s $work/address ]] && break
    kill -0 "$server" 2>/dev/null || { echo "the server did not start" >&2; exit 1; }
    sleep 0.2
done
if [[ $(uname) == Linux ]]; then
    # the engine's own test plays into a device that makes no sound
    printf 'pcm.!default { type null }\nctl.!default { type null }\n' > "$work/alsa.conf"
    export ALSA_CONFIG_PATH="$work/alsa.conf" SWIFTIFY_TEST_OUTPUT=1
fi
SA01_ADDRESS=$(cat "$work/address") swift test --package-path "$root/ipad" "$@"
wait "$server"
server=
