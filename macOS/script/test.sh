#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source script/toolchain.sh
TMP_DIR="$(mktemp -d)"
python3 Tests/relay_fixture.py "$TMP_DIR/port" > "$TMP_DIR/relay.log" 2>&1 &
FIXTURE_PID=$!
trap 'kill "$FIXTURE_PID" 2>/dev/null || true; rm -rf "$TMP_DIR"' EXIT
for i in {1..40}; do [[ -f "$TMP_DIR/port" ]] && break; sleep 0.1; done
export VERSAL_SYNTHETIC_RELAY="http://127.0.0.1:$(cat "$TMP_DIR/port")"
swift test --build-system native --sdk "$VERSAL_SDK"
