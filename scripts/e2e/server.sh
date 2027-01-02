#!/bin/bash
# A real Jellyfin server for the tests of the whole app, on this Mac only (127.0.0.1), without Docker.
# Everything is in build/e2e: nothing is installed, and deleting this folder removes it all.
#
# Usage: server.sh start   starts it; the first time: downloads it, makes the media and fills it
#        server.sh stop    stops it, and changes no data: stop then start is how a server goes away and comes back
#        server.sh reset   puts back its data and its media as they were just after the filling
#        server.sh status
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
E2E="$ROOT/build/e2e"
STATE="$E2E/server"
PORT=18096
VERSION=12.4
ARCH=$([ "$(uname -m)" = arm64 ] && echo arm64 || echo amd64)
# Jellyfin publishes no sum beside its files: the one of the file read on 2027-01-01.
SUM_ARM64=c107d4e0d85e8ba12924c9114d2a8ad43e9d83540a67923dbef788b93311fe2d

pid() { [ -f "$E2E/server.pid" ] && ps -p "$(cat "$E2E/server.pid")" -o command= 2>/dev/null | grep -qF "$E2E/jellyfin" && cat "$E2E/server.pid" || true; }

install() {
    [ -x "$E2E/jellyfin/jellyfin/jellyfin" ] && return
    local file="jellyfin_$VERSION-$ARCH.tar.xz"
    mkdir -p "$E2E/download" "$E2E/jellyfin"
    [ -f "$E2E/download/$file" ] || echo "▶ Downloading Jellyfin $VERSION (86 MB, once)"
    [ -f "$E2E/download/$file" ] || curl -fsSL -o "$E2E/download/$file" "https://repo.jellyfin.org/files/server/macos/stable/v$VERSION/$ARCH/$file"
    if [ "$ARCH" = arm64 ]; then echo "$SUM_ARM64  $E2E/download/$file" | shasum -a 256 -c - >/dev/null; fi
    tar -xf "$E2E/download/$file" -C "$E2E/jellyfin"
}

launch() {
    [ -z "$(pid)" ] || return 0
    mkdir -p "$STATE/config" "$STATE/log"
    # Before the first start: on this Mac only, and announced to nobody.
    [ -f "$STATE/config/network.xml" ] || cat > "$STATE/config/network.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<NetworkConfiguration>
  <InternalHttpPort>$PORT</InternalHttpPort>
  <PublicHttpPort>$PORT</PublicHttpPort>
  <AutoDiscovery>false</AutoDiscovery>
  <EnableIPv6>false</EnableIPv6>
  <EnableRemoteAccess>false</EnableRemoteAccess>
  <LocalNetworkAddresses><string>127.0.0.1</string></LocalNetworkAddresses>
</NetworkConfiguration>
XML
    # In its own session: it goes on after this script.
    python3 - "$E2E" "$(command -v ffmpeg)" <<'PY'
import subprocess, sys
e2e, ffmpeg = sys.argv[1:]
state = f"{e2e}/server"
log = open(f"{state}/log/output.txt", "ab")
server = subprocess.Popen([f"{e2e}/jellyfin/jellyfin/jellyfin", "--configdir", f"{state}/config", "--datadir", f"{state}/data", "--cachedir", f"{state}/cache",
                           "--logdir", f"{state}/log", "--ffmpeg", ffmpeg], stdin=subprocess.DEVNULL, stdout=log, stderr=log, start_new_session=True)
open(f"{e2e}/server.pid", "w").write(str(server.pid))
PY
    for _ in $(seq 240); do
        [ "$(curl -s -m 2 "http://127.0.0.1:$PORT/health")" = Healthy ] && return
        sleep 0.25
    done
    echo "❌ The server does not answer: see $STATE/log" >&2
    exit 1
}

stop() {
    local running; running="$(pid)"
    if [ -n "$running" ]; then
        kill "$running"
        for _ in $(seq 120); do [ -n "$(pid)" ] || break; sleep 0.25; done
        [ -z "$(pid)" ] || { echo "❌ The server ($running) does not stop." >&2; exit 1; }
    fi
    rm -f "$E2E/server.pid"
}

restore() {
    rm -rf "$STATE" "$E2E/media"
    # Clones: they take no place until something changes.
    cp -Rc "$E2E/snapshot" "$STATE"
    cp -Rc "$E2E/media-original" "$E2E/media"
}

case "${1:-}" in
start)
    install
    if [ ! -d "$E2E/snapshot" ]; then
        stop
        [ -f "$E2E/media-original/.done" ] || { rm -rf "$E2E/media-original"; python3 "$HERE/media.py" "$E2E/media-original"; touch "$E2E/media-original/.done"; }
        rm -rf "$STATE" "$E2E/media"
        cp -Rc "$E2E/media-original" "$E2E/media"
        launch
        python3 "$HERE/seed.py" "http://127.0.0.1:$PORT" "$E2E/media"
        stop
        cp -Rc "$STATE" "$E2E/snapshot"
    fi
    launch
    echo "✔ Jellyfin $VERSION on http://127.0.0.1:$PORT (accounts: scripts/e2e/accounts.json)"
    ;;
stop) stop; echo "✔ Stopped" ;;
reset)
    [ -d "$E2E/snapshot" ] || { echo "Nothing to put back: server.sh start" >&2; exit 1; }
    stop; restore; launch; echo "✔ As new"
    ;;
status) [ -n "$(pid)" ] && echo "running ($(pid))" || echo "stopped" ;;
*) sed -n '2,9p' "$0"; exit 2 ;;
esac
