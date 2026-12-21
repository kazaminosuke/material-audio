#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Runs the iPad client's tests against the PC's real SA01 transport on
# loopback: spotify-core serves, `swift test` connects. Needs cargo and swift.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
server=
trap '[[ -z $server ]] || kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT
core=(cargo test --manifest-path "$root/spotify-core/Cargo.toml" --locked --no-default-features --features capi --lib)
"${core[@]}" --no-run
SA01_ADDRESS_FILE="$work/address" "${core[@]}" -- --ignored --exact ai_offload::tests::serve_for_the_ipad_client &
server=$!
for _ in $(seq 300); do
    [[ -s $work/address ]] && break
    kill -0 "$server" 2>/dev/null || { echo "the server did not start" >&2; exit 1; }
    sleep 0.2
done
SA01_ADDRESS=$(cat "$work/address") swift test --package-path "$root/ipad" "$@"
wait "$server"
server=
