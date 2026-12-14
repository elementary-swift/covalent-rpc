#!/usr/bin/env bash
# Starts the test server, then runs the client tests against it.
#   ./run.sh            URLSession and Fetch
#   ./run.sh urlsession URLSession only (native)
#   ./run.sh fetch      Fetch only (Wasm in Node; WASM_SDK names the Swift SDK, else the one for .swift-version)
set -euo pipefail
cd "$(dirname "$0")"
suites="${1:-urlsession fetch}"
# 6.5.x-snapshot-2026-12-11 -> swift-6.5.x-DEVELOPMENT-SNAPSHOT-2026-12-11-a_wasm
toolchain="$(cat ../.swift-version)"
wasm_sdk="${WASM_SDK:-swift-${toolchain%-snapshot-*}-DEVELOPMENT-SNAPSHOT-${toolchain##*-snapshot-}-a_wasm}"

swift build --product TestServer
log="$(mktemp)"
"$(swift build --show-bin-path)/TestServer" >"$log" 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true; rm -f "$log"' EXIT

for _ in $(seq 100); do
    COVALENT_TEST_SERVER="$(grep -m1 "^http://" "$log" || true)"
    [[ "$COVALENT_TEST_SERVER" == http://* ]] && break
    kill -0 $server 2>/dev/null || { cat "$log"; exit 1; }
    sleep 0.1
done
[[ "$COVALENT_TEST_SERVER" == http://* ]] || { echo "Test server didn't start" >&2; cat "$log"; exit 1; }
export COVALENT_TEST_SERVER
echo "Test server at $COVALENT_TEST_SERVER"

for suite in $suites; do
    case "$suite" in
        urlsession) swift test ;;
        fetch) swift package --disable-sandbox --swift-sdk "$wasm_sdk" js test --environment node ;;
        *) echo "Unknown suite: $suite" >&2; exit 1 ;;
    esac
done
