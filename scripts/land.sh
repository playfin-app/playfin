#!/bin/bash
# The end of the pipeline: a finished branch goes into dev, and the app is ready to try. Nothing leaves this Mac.
#
#   land.sh        checks the branch (check.sh dev, with the review), builds the app, then moves dev to the branch
#   land.sh app    only the app: for when it was open, and could not be replaced
#
# What was asked for must be in .reviews/request-BRANCH.md (with - for / in the name of the branch): Gemini compares.
# The app to try is build/Release/nouvelle-version/Playfin.app. It is never replaced while it is open.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
STATE="$(git rev-parse --git-common-dir)/playfin-checks"
BUILT="$ROOT/build/package"
TO_TRY="$ROOT/build/Release/nouvelle-version"
mkdir -p "$STATE"

fail() { echo "❌ $*" >&2; exit 1; }
is_clean() { [ -z "$(git status --porcelain)" ]; }
is_state() { [ -f "$STATE/$1" ] && [ "$(cat "$STATE/$1")" = "$(app_files)" ]; }

# All that the app is made of.
app_files() { git rev-parse HEAD:core HEAD:macos HEAD:scripts/build-xcframework.sh HEAD:scripts/package-release.sh | shasum | cut -c1-40; }

build_app() {
    if is_state app-tried && [ -d "$TO_TRY/Playfin.app" ]; then return; fi
    if is_state app-built && [ -d "$BUILT/Playfin.app" ]; then return; fi
    echo "▶ Building the app to try"
    rm -f "$STATE/app-built"
    BUILD_DIR="$BUILT" scripts/package-release.sh > "$STATE/build.log" 2>&1 || { tail -30 "$STATE/build.log"; fail "the app could not be built"; }
    is_clean || fail "building the app changed files: $(git status --porcelain | head -5)"
    app_files > "$STATE/app-built"
}

is_open() {
    local code=0
    pgrep -f "$TO_TRY/Playfin.app/Contents/MacOS/Playfin" > /dev/null || code=$?
    # 1: no such program. Anything else: not known, so not replaced.
    [ "$code" != 1 ]
}

give_app() {
    if is_state app-tried && [ -d "$TO_TRY/Playfin.app" ]; then
        echo "✔ The app to try is already this one: $TO_TRY/Playfin.app"
        return
    fi
    local open="⚠️  The app to try is open, and was not replaced. Once it is closed: scripts/land.sh app"
    if is_open; then echo "$open"; return; fi
    local next="$TO_TRY.next" name
    rm -rf "${next:?}"
    mkdir -p "$next" "$TO_TRY"
    for name in Playfin.app Playfin.app.dSYM; do ditto "$BUILT/$name" "$next/$name"; done
    codesign --verify --deep --strict "$next/Playfin.app" || fail "the copy of the app is damaged"
    # Opened during the copy?
    if is_open; then echo "$open"; return; fi
    for name in Playfin.app Playfin.app.dSYM; do
        rm -rf "${TO_TRY:?}/$name"
        mv "$next/$name" "$TO_TRY/$name"
    done
    rmdir "$next"
    app_files > "$STATE/app-tried"
    echo "✔ The app to try: $TO_TRY/Playfin.app"
    scripts/clean.sh --if-over 10
}

is_clean || fail "commit or put aside the changes first"

if [ "${1:-}" = "app" ]; then
    build_app
    give_app
    exit 0
fi
[ $# = 0 ] || { sed -n '2,8p' "$0"; exit 2; }

branch="$(git branch --show-current)"
case "$branch" in "" | dev | main) fail "run it on the branch to put into dev" ;; esac
git merge-base --is-ancestor dev HEAD || fail "dev has moved since: merge it into $branch first"
[ "$(git rev-parse dev)" != "$(git rev-parse HEAD)" ] || fail "$branch adds nothing to dev"
request=".reviews/request-$(echo "$branch" | tr / -).md"
[ -s "$request" ] || fail "say what was asked for in $request"
checked="$(git rev-parse HEAD)"

scripts/check.sh passed dev || scripts/check.sh dev
# The same tests can have passed before the request was written, or an answer given. Nothing to do if they had not.
scripts/review.sh dev || fail "the review did not pass: $branch does not go into dev"
scripts/check.sh passed dev || fail "the files have changed since they were checked"
build_app
[ "$(git rev-parse "$branch")" = "$checked" ] && is_clean || fail "$branch has changed meanwhile: run scripts/land.sh again"

# dev first, which only goes forward, then the branch in use: no file changes, not even this script while it runs.
git fetch --quiet . "$branch:dev"
git switch --quiet dev
echo "✔ dev is now at $(git log -1 --format='%h %s')"
give_app
