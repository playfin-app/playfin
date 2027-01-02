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

- `Cable` stands between the app and the server: the test slows it down, cuts it and plugs it in again. Made of plain sockets: a first one, with the Network framework, blocked the MP4 files when slowed down, and made the app look guilty. An independent proxy told them apart.
- A test must act like a person: the app reads the position 4 times per second, and a player closed 0.1 s after a jump has not seen it yet.
- Each run starts with `server.sh reset`: the tests watch, delete and download.

## When

The live tests come first, and run before each version. The clicks (below) are slower and find smaller things: for the big versions only, by decision of the user (2027-01-01).

## "Playfin Test"

- Configuration `E2E`: another identifier, name and link scheme. `AppPaths` builds every folder from them, so that the preferences, the tokens, the Keychain service, the downloads and the pictures follow.
- `scripts/e2e/app.sh real` prints the names, sizes and dates of the files of the real app: to compare before and after.

## Remote control of "Playfin Test"

- `scripts/e2e/ui.py` clicks, types, hovers, opens the menus and takes pictures. The app does it to itself (`App/RemoteControl.swift`, compiled in the `E2E` configuration only): **no permission of macOS is needed**, and nothing else on the Mac can be seen or touched. Accessibility, which would let another program control the whole Mac, was refused by the user.
- A click is a press, 80 ms, then a release: both at once are not a click for SwiftUI. The release comes from a timer, because a control of AppKit holds the app until then.
- A menu that opens is read and closed at once, and `choose` runs one of its items: an open menu holds the app.
- SwiftUI checks where the mouse is before it believes a hover: the app pretends, the real mouse does not move.
- What is on screen is read with the accessibility API **on the main thread**: an app that asks about itself is answered on the thread that asks, and another one deadlocks with SwiftUI.
- The pictures are drawn by the app, not captured from the screen: a screen capture could make macOS ask for a permission. The video comes from mpv, with its subtitles.
- Known limits: the picture of a popover comes out white (its background is drawn by macOS), so `tree` is what tells its content; no sound, no HDR. One click out of about sixty was lost: a defect is only reported once it has been seen twice.

## What they found

- **The same subtitles in another stream.** The title of a track is not the same in the file and after a conversion ("SDH", then "SDH - Hearing Impaired - SUBRIP"; nothing, then "English - SUBRIP"), and the separate files arrive one by one, in an order that changes. The app took the first one of the right language: with two French subtitles, the other one was shown after a change of quality, and a delay was lost. It now remembers the title, and a better match replaces the first one until the user chooses. The same for a track chosen on the page of a film.
- Watching together works with the real server, also when a friend disappears without leaving.
- Resume, the next episode, a short cut with a jump during it, a server that goes away, a session ended elsewhere, a download cut, paused, deleted on the server or not allowed: all as expected.
- **Audiobooks: Jellyfin keeps nothing of the first five minutes, and counts a book as finished when less than five are left**, whatever its length. The app showed the place until the server answered, then lost it. It now keeps these places on this Mac (see 0010).
- On screen (corrected): the format of a subtitle file said twice, the title of the player 23 points off the middle, an example of address in blue like a link, a film on the card of an author or of a book in several files.
