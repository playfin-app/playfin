#!/bin/bash
# The checks of Playfin, heavier as a release comes closer. Each step does the former ones again.
#
#   check.sh quick             a few seconds   before each commit
#   check.sh normal            1 or 2 minutes  when a feature is finished and committed: then Gemini reviews it
#   check.sh dev               2 or 3 minutes  before a branch goes into dev: with a real Jellyfin server
#   check.sh release X.Y.Z     before scripts/release.sh, on dev: Gemini reviews all that is new, then a person checks
#   check.sh passed STEP [X.Y.Z]   did these files pass this step? (read by scripts/release.sh)
#
# "dev" and "release" remember the files that passed (not the commit: its message or its branch do not matter).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PASSED="$(git rev-parse --git-common-dir)/playfin-checks"
# Not in build: a cleaning of the caches would take it away.
LOG="$PASSED/last.log"
mkdir -p "$PASSED"

fail() { echo "❌ $*" >&2; exit 1; }

# The files of the last commit, whatever the commit.
files() { git rev-parse "HEAD^{tree}"; }

is_clean() { [ -z "$(git status --porcelain)" ]; }

remember() {
    if is_clean; then
        files > "$PASSED/$1"
        echo "✔ Remembered for $(git rev-parse --short HEAD)"
    else
        echo "⚠️  Not remembered: some changes are not committed, and what was checked is not what a commit holds."
    fi
}

has_passed() { [ -f "$PASSED/$1" ] && [ "$(cat "$PASSED/$1")" = "$(files)" ]; }

# check NAME COMMAND…: says something only if it fails.
check() {
    local name="$1" output; shift
    output="$("$@" 2>&1)" || { echo "❌ $name"; echo "$output"; return 1; }
}

quick() {
    local pids=() pid failed=0
    check "Swift style" swiftlint lint --strict --quiet & pids+=($!)
    check "Rust style" cargo fmt --check --manifest-path core/Cargo.toml & pids+=($!)
    check "Addresses" scripts/check-hosts.sh & pids+=($!)
    check "Secrets" gitleaks detect --source . --no-banner --redact & pids+=($!)
    # What is about to be committed is not in the history yet.
    check "Secrets to commit" gitleaks git --staged --no-banner --redact & pids+=($!)
    for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
    [ "$failed" = 0 ] || fail "quick"
    echo "✔ quick"
}

# A review by Gemini of what is new since dev or main (scripts/review.sh): done once for the same changes.
# In the background, because it only waits for an answer: begin_review, something else, then end_review.
REVIEWED=true
REVIEW=""
trap '[ -z "$REVIEW" ] || kill "$REVIEW" 2> /dev/null || true' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

begin_review() {
    scripts/review.sh "$1" > "$PASSED/review.log" 2>&1 &
    REVIEW=$!
}

end_review() {
    local code=0
    wait "$REVIEW" || code=$?
    REVIEW=""
    cat "$PASSED/review.log"
    case "$code" in
    0) ;;
    3) REVIEWED=false ;;
    4) fail "the review found defects" ;;
    5) fail "no agreement after several reviews: the maintainer decides" ;;
    *) fail "the review stopped on an error" ;;
    esac
}

# Leaves the review going on.
tests() {
    quick
    begin_review dev
    # The app holds a copy of the core: built again only when it has changed.
    if [ ! -d macos/PlayfinCore.xcframework ] \
        || [ -n "$(find core/src core/Cargo.toml core/Cargo.lock -newer macos/PlayfinCore.xcframework/Info.plist)" ]; then
        echo "▶ The core has changed: building it"
        scripts/build-xcframework.sh > "$LOG" 2>&1 || { tail -30 "$LOG"; fail "normal: the core could not be built"; }
    fi
    scripts/test-all.sh > "$LOG" 2>&1 || { grep -vE "^$|====|^test |^ +(Compiling|Checking|Running)" "$LOG" | tail -12; fail "normal (everything: $LOG)"; }
    grep -E "^✔ [0-9]+ tests|^test result: ok. [1-9]|^⚠️" "$LOG"
}

normal() {
    tests
    echo "▶ The tests passed, waiting for the review"
    end_review
    echo "✔ normal"
}

dev() {
    tests
    echo "▶ The real server"
    local ok=0
    scripts/e2e/live.sh || ok=$?
    scripts/e2e/server.sh stop
    [ "$ok" = 0 ] || fail "dev"
    echo "▶ The tests passed, waiting for the review"
    end_review
    if is_clean && ! $REVIEWED; then fail "dev: the tests passed, but Gemini did not review the changes (see above)"; fi
    echo "✔ dev"
    remember dev
}

# One question for each line of docs/release-checklist.md.
ask_the_person() {
    local version="$1" line answer
    echo ""
    echo "Now what only you can check, with the app in build/Release:"
    # Read apart from the answers, which come from the keyboard.
    while IFS= read -r line <&3; do
        case "$line" in
        "- [big] "*) [[ "$version" == *.0 ]] || continue; line="${line#- \[big\] }" ;;
        "- "*) line="${line#- }" ;;
        *) continue ;;
        esac
        read -r -p "  $line — OK? [y/N] " answer
        [[ "$answer" =~ ^[yYoO] ]] || fail "release: $line"
    done 3< docs/release-checklist.md
}

release() {
    local version="$1"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: scripts/check.sh release X.Y.Z"
    [ -t 0 ] || fail "the last questions are for a person: run this command in your Terminal"
    is_clean || fail "commit or put aside the changes first"
    if has_passed dev; then echo "✔ dev (already done for these files)"; else dev; fi
    begin_review main
    echo "▶ The app, as it will be (nothing is published here), and the review of all that is new since main"
    scripts/package-release.sh > "$LOG" 2>&1 || { tail -30 "$LOG"; fail "release: the app could not be built"; }
    end_review
    $REVIEWED || fail "release: Gemini must review all that is new since main"
    ask_the_person "$version"
    echo "$(files) $version" > "$PASSED/release"
    echo "✔ release: scripts/release.sh $version can publish"
}

case "${1:-}" in
quick | normal | dev) "$1" ;;
release) release "${2:-}" ;;
passed)
    case "${2:-}" in
    dev) has_passed dev ;;
    release) [ -f "$PASSED/release" ] && [ "$(cat "$PASSED/release")" = "$(files) ${3:-}" ] ;;
    *) exit 2 ;;
    esac
    ;;
*) sed -n '2,10p' "$0"; exit 2 ;;
esac
