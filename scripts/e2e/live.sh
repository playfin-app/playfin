#!/bin/bash
# The tests of the app against the real server (macos/Tests/Live). Usage: live.sh [TestClass or TestClass/test ...]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DATA="$HOME/Library/Caches/Playfin/DerivedData"
LOG="$ROOT/build/e2e/live.log"
# As new: the tests watch, delete and download.
"$ROOT/scripts/e2e/server.sh" start
"$ROOT/scripts/e2e/server.sh" reset
cd "$ROOT/macos"
xcodegen generate --quiet
classes=("$@")
[ $# -gt 0 ] || while read -r class; do classes+=("$class"); done < <(grep -hoE 'final class Live[A-Za-z]+Tests' Tests/Live/*.swift | awk '{print $3}')
only=()
for class in "${classes[@]}"; do only+=("-only-testing:PlayfinTests/$class"); done
# A display that sleeps stops the picture.
caffeinate -d -t 1200 & trap "kill $! 2>/dev/null" EXIT
export TEST_RUNNER_PLAYFIN_LIVE_SERVER=http://127.0.0.1:18096
TEST_RUNNER_PLAYFIN_LIVE_ACCOUNTS="$(tr -d '\n' < "$ROOT/scripts/e2e/accounts.json")"
export TEST_RUNNER_PLAYFIN_LIVE_ACCOUNTS
status=0
xcodebuild -project Playfin.xcodeproj -scheme Playfin -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DATA" "${only[@]}" test > "$LOG" 2>&1 || status=$?
grep -E "^/.*error:|^LIVE:|Test Case .*(passed|failed)|Executed [0-9]+ tests" "$LOG" | sed "s#$ROOT/##" | awk '!seen[$0]++'
exit $status
