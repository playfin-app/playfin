#!/bin/bash
# Publishes a version in one command, built on this Mac: scripts/release.sh <version> [--dry-run]
#
# On the dev branch, with nothing left to commit, once scripts/check.sh release X.Y.Z has passed:
#   1. writes the version everywhere (core, Xcode project, decision 0011);
#   2. builds the universal app and runs all the tests here (GitHub often has no Mac available);
#   3. commits "chore: version X.Y.Z", moves main to dev, creates the tag vX.Y.Z and pushes all three;
#   4. creates the GitHub release and updates the Homebrew cask, with the GitHub account of this Mac (gh).
# Nothing leaves this Mac before step 3. If step 3 or 4 stops (network…), run the same command again: it goes on from
# there with the app already built. --dry-run: steps 1 and 2 only, then puts the version back.
set -euo pipefail

VERSION="${1:-}"
DRY_RUN=false
[ "${2:-}" = "--dry-run" ] && DRY_RUN=true
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail() { echo "❌ $*" >&2; exit 1; }

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: scripts/release.sh X.Y.Z [--dry-run]"
TAG="v$VERSION"
APP="build/Release/Playfin.app"
ZIP="build/Release/Playfin-macOS.zip"
VERSION_FILES=(core/Cargo.toml core/Cargo.lock macos/project.yml macos/Playfin.xcodeproj/project.pbxproj
    docs/decisions/0011-final-name-language-and-distribution.md)

# The app and the zip built here are complete and of this version.
check_build() {
    [ -f "$ZIP" ] && [ -f "$ZIP.sha256" ] || fail "$ZIP is missing"
    [ "$(shasum -a 256 "$ZIP" | awk '{print $1}')" = "$(cat "$ZIP.sha256")" ] || fail "$ZIP does not match its sha256"
    [ "$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")" = "$VERSION" ] \
        || fail "the app in build/Release is not version $VERSION"
    lipo -archs "$APP/Contents/MacOS/Playfin" | grep -q "x86_64 arm64" || fail "the app is not universal"
}

# Each step does nothing if it is already done.
publish() {
    local repo owner tap published
    repo="$(gh repo view --json nameWithOwner --jq .nameWithOwner)"
    owner="${repo%%/*}"

    git push --quiet origin dev main "$TAG"
    echo "▶ Pushed: dev, main and $TAG"

    if ! gh release view "$TAG" --repo "$repo" > /dev/null 2>&1; then
        gh release create "$TAG" "$ZIP" "$ZIP.sha256" --repo "$repo" --title "Playfin $VERSION" --verify-tag \
            --notes "See the README for installation (Homebrew) and the first launch."
    fi
    published="$(gh release view "$TAG" --repo "$repo" --json assets \
        --jq '.assets[] | select(.name == "Playfin-macOS.zip") | .digest')"
    [ "$published" = "sha256:$(cat "$ZIP.sha256")" ] || fail "the published zip is not the one built here ($published)"
    echo "▶ GitHub release published"

    tap="$(mktemp -d)"
    git clone --quiet "https://github.com/$owner/homebrew-tap.git" "$tap"
    scripts/update-cask.sh "$VERSION" "$(cat "$ZIP.sha256")" "$repo" "$tap/Casks/playfin.rb"
    if [ -n "$(git -C "$tap" status --porcelain)" ]; then
        git -C "$tap" add Casks/playfin.rb
        git -C "$tap" -c user.name="playfin-release" -c user.email="playfin-release@users.noreply.github.com" \
            commit --quiet -m "playfin $VERSION"
        git -C "$tap" push --quiet
    fi
    rm -rf "$tap"
    echo "✔ Playfin $VERSION is published: https://github.com/$repo/releases/tag/$TAG"
}

[ "$(git branch --show-current)" = "dev" ] || fail "run it on the dev branch"
[ -z "$(git status --porcelain)" ] || fail "commit or put aside the changes first"
gh auth status > /dev/null 2>&1 || fail "sign in to GitHub first: gh auth login"
git fetch --quiet origin --tags
git merge-base --is-ancestor origin/main dev || fail "main has commits that dev does not have"
git merge-base --is-ancestor origin/dev dev || fail "pull dev first (origin/dev has commits that are not here)"

if git rev-parse -q --verify "refs/tags/$TAG" > /dev/null; then
    # A publication that stopped on the way: the version is committed and built, only the rest is left.
    $DRY_RUN && fail "the tag $TAG already exists"
    [ "$(git rev-parse "$TAG^{commit}")" = "$(git rev-parse HEAD)" ] || fail "the tag $TAG already exists"
    echo "▶ $TAG already exists here: going on with its publication"
    check_build
    publish
    exit 0
fi

# The heavy checks were done for exactly these files. Not asked to go on with a publication already started (above).
if ! scripts/check.sh passed release "$VERSION"; then
    $DRY_RUN || fail "these files were not checked for $VERSION: run scripts/check.sh release $VERSION first"
    echo "⚠️  Dry run: scripts/check.sh release $VERSION was not done, a real publication would stop here"
fi

CURRENT="$(sed -n 's/^version = "\(.*\)"/\1/p' core/Cargo.toml | head -1)"
[ "$CURRENT" != "$VERSION" ] || fail "the version is already $VERSION"
for target in aarch64-apple-darwin x86_64-apple-darwin; do
    rustup target list --installed | grep -q "$target" || fail "missing target: rustup target add $target"
done
# The tests start a second Playfin: quitting "Playfin" from the Dock then closes that one, and the tests fail.
pgrep -xq Playfin && fail "quit Playfin first, and leave it closed until the end"
echo "▶ Version $CURRENT → $VERSION"

# Stopped before the commit: the version goes back to what it was (these files only).
trap 'git checkout --quiet -- "${VERSION_FILES[@]}"' EXIT

sed -i '' "s/^version = \"$CURRENT\"/version = \"$VERSION\"/" core/Cargo.toml
(cd core && cargo update --quiet -p playfin_core --offline)
sed -i '' "s/MARKETING_VERSION: \"$CURRENT\"/MARKETING_VERSION: \"$VERSION\"/" macos/project.yml
sed -i '' "s/MARKETING_VERSION = $CURRENT;/MARKETING_VERSION = $VERSION;/" macos/Playfin.xcodeproj/project.pbxproj
sed -i '' "s/- \*\*Version\*\*: $CURRENT /- **Version**: $VERSION /" docs/decisions/0011-final-name-language-and-distribution.md

# Every file must have changed: otherwise its format moved and this script must be updated.
for file in "${VERSION_FILES[@]}"; do
    git diff --quiet -- "$file" && fail "the version was not found in $file"
done
git --no-pager diff --stat

# The build number only has to grow from one version to the next: the number of commits does.
VERSION="$VERSION" BUILD_NUMBER="$(git rev-list --count HEAD)" scripts/package-release.sh
check_build
# After the build: it generates the core used by the tests.
scripts/test-all.sh

# What is published must be exactly what was built and tested.
[ "$(git status --porcelain | awk '{print $2}' | sort)" = "$(printf '%s\n' "${VERSION_FILES[@]}" | sort)" ] \
    || fail "other files changed during the build: commit or put them aside, then start again"

if $DRY_RUN; then
    echo "✔ Dry run: Playfin $VERSION is built and tested, nothing was committed or published."
    exit 0
fi

git commit --quiet -m "chore: version $VERSION" -- "${VERSION_FILES[@]}"
trap - EXIT
git checkout --quiet main
git merge --quiet --ff-only dev
git checkout --quiet dev
git tag -a "$TAG" -m "Playfin $VERSION"
publish
