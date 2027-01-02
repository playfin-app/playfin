#!/bin/bash
# The tests of the app: one build, then the test classes in several groups at the same time (one after the other on CI,
# whose machine is small). The tests of macos/Tests/Live need the real server: see scripts/e2e/live.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATA="$HOME/Library/Caches/Playfin/DerivedData"
LOGS="$DATA/check"
DESTINATION="platform=macOS,arch=$(uname -m)"
cd "$ROOT/macos"
mkdir -p "$LOGS"
# Stops here if the variable is empty.
rm -f "${LOGS:?}"/*.log

# The animations and the video stop when the display sleeps.
caffeinate -d -t 1200 & AWAKE=$!
trap 'kill $AWAKE 2>/dev/null || true' EXIT

echo "▶ Building the app and its tests"
xcodebuild -project Playfin.xcodeproj -scheme Playfin -destination "$DESTINATION" -derivedDataPath "$DATA" build-for-testing > "$LOGS/build.log" 2>&1 \
    || { grep -E "^/.*error:" "$LOGS/build.log" | sort -u | head -30; echo "❌ The build failed: $LOGS/build.log" >&2; exit 1; }
RUN="$(ls -t "$DATA"/Build/Products/*.xctestrun | head -1)"

# Those with a real player, a window or a clock do not share their group with many others.
alone=(WatchTogetherTests ConversionTests ListTests)
sound=(PlayerComfortTests MusicTests)
window=(); one=(); two=()
count=0
while read -r file class; do
    case " ${alone[*]} ${sound[*]} " in *" $class "*) continue ;; esac
    if grep -qE "RealPlayer|MPVNSView|NSWindow|NSHostingView" "$file"; then window+=("$class")
    elif [ $((count++ % 2)) = 0 ]; then one+=("$class")
    else two+=("$class"); fi
done < <(grep -rHoE "final class [A-Za-z0-9]+: (XCTestCase|AppTestCase)" Tests --exclude-dir Live | sed -E "s/:final class ([A-Za-z0-9]+): .*/ \1/" | sort -u)

group() {
    local name="$1" only=() class; shift
    for class in "$@"; do only+=("-only-testing:PlayfinTests/$class"); done
    xcodebuild -xctestrun "$RUN" -destination "$DESTINATION" -derivedDataPath "$LOGS/$name" "${only[@]}" \
        -retry-tests-on-failure -test-iterations 2 test-without-building > "$LOGS/$name.log" 2>&1 \
        || { grep -E "^/.*error:" "$LOGS/$name.log" | sed "s#$ROOT/##" | sort -u | head -20; echo "❌ Group \"$name\" failed: $LOGS/$name.log" >&2; return 1; }
}

echo "▶ Running the tests"
failed=0
if [ "${TEST_RUNNER_PLAYFIN_CI:-}" = 1 ]; then
    group all "${alone[@]}" "${sound[@]}" "${window[@]}" "${one[@]}" "${two[@]}" || failed=1
else
    pids=()
    group alone "${alone[@]}" & pids+=($!)
    group sound "${sound[@]}" & pids+=($!)
    group window "${window[@]}" & pids+=($!)
    group one "${one[@]}" & pids+=($!)
    group two "${two[@]}" & pids+=($!)
    for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
fi
[ "$failed" = 0 ] || exit 1

# Every group that ran ("all" alone on CI).
results() { find "$LOGS" -maxdepth 1 -name "*.log" ! -name build.log -exec cat {} +; }

# Passed the second time only: said, because it can hide a real defect.
results | grep -E "^Test Case .* failed" | sed -E "s/^Test Case '-\[PlayfinTests\.(.*)\]'.*/⚠️  Failed, then passed when tried again: \1/" | sort -u || true

# A class that no group knows would never run, without anyone noticing.
ran="$(results | grep -oE "^Test Case '[^']+' started" | sort -u | wc -l | tr -d ' ')"
written="$(grep -rhE "^ +func test[A-Za-z0-9_]*\(" Tests --exclude-dir Live | wc -l | tr -d ' ')"
[ "$ran" = "$written" ] || { echo "❌ $ran tests ran, $written are written" >&2; exit 1; }
echo "✔ $ran tests of the app"
