#!/bin/bash
# "Playfin Test": the app, built apart for the tests of the whole app. It has its own identifier, name, folders, preferences and
# links, and never touches what belongs to the real Playfin.
#
# Usage: app.sh build          builds it in build/e2e/app
#        app.sh reset [fr|en]  quits it, empties what it kept, and puts the prepared settings back
#        app.sh open           opens it
#        app.sh quit
#        app.sh real           prints the state of the files of the real Playfin (names, sizes, dates): the same before and after
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ID=com.playfin.app.e2e
NAME="Playfin Test"
APP="$ROOT/build/e2e/app/$NAME.app"
SUPPORT="$HOME/Library/Application Support/$ID"

# The only folders that may be emptied: each one has the name of the test app in it.
PLACES=("$SUPPORT" "$HOME/Library/Caches/$ID" "$HOME/Library/HTTPStorages/$ID" "$HOME/Library/Saved Application State/$ID.savedState"
        "$HOME/Movies/$NAME" "$HOME/Pictures/$NAME")

empty() {
    for place in "${PLACES[@]}"; do
        case "$(basename "$place")" in
        "$ID" | "$ID.savedState" | "$NAME") rm -rf "$place" ;;
        *) echo "❌ Refused: $place" >&2; exit 1 ;;
        esac
    done
}

value() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }

check() {
    [ "$(value CFBundleIdentifier)" = "$ID" ] && [ "$(value CFBundleDisplayName)" = "$NAME" ] \
        && [ "$(value CFBundleURLTypes:0:CFBundleURLSchemes:0)" = playfin-test ] || { echo "❌ This is not the test app: $APP" >&2; exit 1; }
}

# By its exact name, whatever the path it was started with. The real app is called "Playfin".
quit() {
    pkill -x "$NAME" || true
    for _ in $(seq 40); do pgrep -x "$NAME" >/dev/null || return 0; sleep 0.25; done
    echo "❌ $NAME does not quit." >&2; exit 1
}

case "${1:-}" in
build)
    quit
    cd "$ROOT/macos"
    xcodegen generate --quiet
    xcodebuild -project Playfin.xcodeproj -scheme Playfin -configuration E2E -destination "platform=macOS,arch=$(uname -m)" \
        -derivedDataPath "$HOME/Library/Caches/Playfin/DerivedData" build > "$ROOT/build/e2e/build.log" 2>&1 \
        || { grep -E "error:" "$ROOT/build/e2e/build.log" | sort -u | head -20; exit 1; }
    mkdir -p "$(dirname "$APP")"
    rm -rf "$APP"
    cp -Rc "$HOME/Library/Caches/Playfin/DerivedData/Build/Products/E2E/$NAME.app" "$APP"
    check
    codesign --verify --deep --strict "$APP"
    echo "✔ $APP"
    ;;
reset)
    check; quit; empty
    defaults delete "$ID" 2>/dev/null || true
    mkdir -p "$SUPPORT"
    # Nothing heard, nothing in Spotlight, nothing in the menu bar.
    echo '{"player_volume": 0, "spotlight": false, "menu_bar_player": false}' > "$SUPPORT/settings.json"
    defaults write "$ID" AppleLanguages -array "${2:-en}"
    echo "✔ $NAME is as new"
    ;;
open) check; open "$APP" ;;
quit) quit ;;
real)
    for place in "$HOME/Library/Application Support/com.playfin.app" "$HOME/Library/Caches/com.playfin.app" "$HOME/Library/Preferences/com.playfin.app.plist" \
                 "$HOME/Movies/Playfin" "$HOME/Pictures/Playfin"; do
        [ -e "$place" ] && find "$place" -exec stat -f '%N %z %m' {} + || echo "$place absent"
    done | sort
    ;;
*) sed -n '2,10p' "$0"; exit 2 ;;
esac
