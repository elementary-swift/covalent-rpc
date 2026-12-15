#!/usr/bin/env bash
# Starts the test server, then runs the client tests against it.
#   ./run.sh            URLSession and Fetch
#   ./run.sh urlsession URLSession only (native)
#   ./run.sh fetch      Fetch only (Wasm in Node; WASM_SDK names the Swift SDK, else the one for .swift-version)
# PORT picks the server's port (default 8090).
set -euo pipefail
cd "$(dirname "$0")"
suites="${1:-urlsession fetch}"
# 6.5.x-snapshot-2026-12-11 -> swift-6.5.x-DEVELOPMENT-SNAPSHOT-2026-12-11-a_wasm
toolchain="$(cat ../.swift-version)"
wasm_sdk="${WASM_SDK:-swift-${toolchain%-snapshot-*}-DEVELOPMENT-SNAPSHOT-${toolchain##*-snapshot-}-a_wasm}"
export PORT="${PORT:-8090}"
export COVALENT_TEST_SERVER="http://127.0.0.1:$PORT"

swift build --product TestServer
"$(swift build --show-bin-path)/TestServer" &
trap 'kill $! 2>/dev/null || true' EXIT
# Any answer means it listens.
curl -s -o /dev/null --retry 30 --retry-delay 1 --retry-connrefused "$COVALENT_TEST_SERVER"

for suite in $suites; do
    case "$suite" in
        urlsession) swift test ;;
        fetch) swift package --disable-sandbox --swift-sdk "$wasm_sdk" js test --environment node ;;
        *) echo "Unknown suite: $suite" >&2; exit 1 ;;
    esac
done
