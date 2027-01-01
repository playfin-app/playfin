# 0018 — Tests against a real server, and a test copy of the app

Date: 2027-01-01. Jellyfin 12.4, on Apple silicon.

## Why

The other tests use fake servers, written from what we believe of Jellyfin. The first two tests with a real one found a defect that they could not show (see below).

## Server

- `scripts/e2e/server.sh start | stop | reset`. The official Jellyfin for macOS, started from `build/e2e`, **without Docker**: nothing to install, no virtual machine, no licence. It only listens on 127.0.0.1 and is announced to nobody.
- The media are made by ffmpeg (`media.py`), free of rights. Jellyfin forgets the position of a video shorter than 300 seconds: they all last longer.
- `stop` then `start` changes no data: this is how a server goes away and comes back. `reset` puts back the data and the media.
- The passwords in `accounts.json` only open this server.

## Live tests

- `scripts/e2e/live.sh` runs `macos/Tests/Live`. Without the address of the server, they are skipped: the usual tests need nothing new. They refuse any other address than one of this Mac.
- The accounts are given through the environment. Read from the project, which is in Documents, they made macOS ask the user for the permission after each build.
- Wait for the new stream itself (`path` of mpv), not for "a video is shown": the former one still is, and the test passes in half a second without having tested anything.

## "Playfin Test"

- Configuration `E2E`: another identifier, name and link scheme. `AppPaths` builds every folder from them, so that the preferences, the tokens, the Keychain service, the downloads and the pictures follow.
- `scripts/e2e/app.sh real` prints the names, sizes and dates of the files of the real app: to compare before and after.

## What they found

- **The same subtitles in another stream.** The title of a track is not the same in the file and after a conversion ("SDH", then "SDH - Hearing Impaired - SUBRIP"; nothing, then "English - SUBRIP"), and the separate files arrive one by one, in an order that changes. The app took the first one of the right language: with two French subtitles, the other one was shown after a change of quality, and a delay was lost. It now remembers the title, and a better match replaces the first one until the user chooses. The same for a track chosen on the page of a film.
- Watching together works with the real server, also when a friend disappears without leaving.
