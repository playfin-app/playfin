<div align="center">

<img src="docs/icon.png" width="112" alt="">

# Playfin

**Your Jellyfin library, in a fast and native Mac app.**

Movies, shows, music and audiobooks, one click away.

[Download](https://github.com/playfin-app/playfin/releases/latest) · [Install with Homebrew](#install) · [Report a bug](https://github.com/playfin-app/playfin/issues)

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/home-light.png">
  <img src="docs/screenshots/home.png" alt="Home: a large banner for a movie, then the movies in progress and the ones recently added">
</picture>

</div>

| | |
|:---:|:---:|
| ![A library shown as a grid of posters](docs/screenshots/movies.png) | ![The page of a movie, with its cast, over one of its scenes](docs/screenshots/movie.png) |
| **Your libraries**, sorted and filtered the way you like | **Movie pages** with the essentials, over the artwork |
| ![The video player with its controls](docs/screenshots/player.png) | ![The page of an audiobook, its chapters and the mini player](docs/screenshots/audiobook.png) |
| **A player** that handles nearly every format | **Audiobooks and music**, which keep playing while you browse |

## Install

```bash
brew tap playfin-app/tap
brew trust playfin-app/tap
brew install --cask playfin
```

You need a Mac with macOS 14 or later (Apple silicon or Intel) and a [Jellyfin](https://jellyfin.org) server, version 10.9 or later. [Other ways to install](#install-by-hand)

## What it does

- **Opens instantly.** Your home and libraries are kept in a local cache, and refresh quietly in the background.
- **Plays almost anything.** Playback uses mpv with hardware decoding, so most files play without the server converting them. For the rest, or on a slow connection, the server converts the video, at the quality you choose for it. HDR10 and HLG show in real HDR on screens that support it, and 5.1 / 7.1 sound can go straight to your amplifier.
- **Knows how you watch.** Audio and subtitles sorted by language, "Skip intro" and "Skip credits", automatic next episode, picture in picture, and a preview of the scene when you move over the seek bar. A sleep timer pauses for you, and Playfin asks if you are still watching.
- **Helps you follow.** Two subtitles at the same time, each with its own delay, subtitles found online by your server, clearer voices, and a night mode that lowers loud scenes and bass.
- **Helps you choose.** Filter by genre, years, rating, 4K or HDR, or let "Surprise me" pick a title.
- **Goes further than the film.** Trailers, bonuses and similar titles on each page, and a choice between the files when you have several (4K and 1080p, extended cut…).
- **Keeps your lists.** Create playlists, give them a photo, reorder them, and play them one title after the other. Collections too, if your account may change them.
- **Watches with your friends.** Start a group, or join one: everyone sees the same video at the same time, and play, pause and jumps are shared (SyncPlay).
- **Asks for what is missing.** If you have a Seerr or Jellyseerr server, the search also shows, under “To add”, what your library does not have, with a button to ask for it. Each of these titles has its page (trailer, cast, similar titles), to be sure that it is the right one. It can have two addresses, one for home and one for away.
- **Plays music and audiobooks too.** A mini player stays at the bottom of the window while you browse, and another one in the menu bar. Music has lyrics, repeat, mixes of your whole library and the same volume for every song. Audiobooks have their chapters, your bookmarks, and remember where you stopped.
- **Works offline.** Download a movie or a whole season, or let Playfin keep the next episodes ready. What you watched offline is synced once you are back.
- **Works at home and away.** Give a server several addresses: Playfin uses the one that answers, and switches when you change networks.
- **Fits in with macOS.** Dark and light themes, media keys, Now Playing, your titles in Spotlight, links for the Shortcuts app, and a keyboard shortcut for most actions (press ⇧⌘/ to see them). In English and in French.
- **Handles several people.** Each profile has its own server, account, cache and downloads.

Playfin is an independent open-source project, not affiliated with the Jellyfin team.

## More about installing

With Homebrew, the `trust` line is only needed once, on recent versions. To update later, run `brew upgrade --cask playfin`. "Skip intro" needs Jellyfin 10.10 or later. The previews of the seek bar show if your server makes them ("Trickplay" in the settings of a library). Finding subtitles online needs a plugin on your server, such as Open Subtitles.

### Install by hand

Download `Playfin-macOS.zip` from the [Releases page](https://github.com/playfin-app/playfin/releases), unzip it and move `Playfin.app` to your Applications folder.

The app is not notarized by Apple yet, so macOS blocks it the first time you open it. To allow it, go to **System Settings → Privacy & Security** and click **Open Anyway**. Or run this in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/Playfin.app
```

Homebrew does this step for you.

### Use it from the Shortcuts app

Add an "Open URLs" action with one of these links. Siri then runs the shortcut by its name.

| Link | What it does |
|---|---|
| `playfin://resume` | Goes on with the last title started |
| `playfin://playpause` | Pauses, or plays again |
| `playfin://play?title=Sintel` | Plays a title of your library |
| `playfin://pause?minutes=30` | Pauses in 30 minutes |

## Privacy

Playfin only talks to your own Jellyfin server, and to your request server (Seerr) if you give its address. There are no analytics. One exception: the pictures of the titles that your library does not have (posters, backgrounds, actors) come from TMDB (themoviedb.org), unless your request server keeps them. The titles given to Spotlight stay on your Mac, and you can turn that off. Your login token is stored in a file of the app's folder that only your macOS account can read, left out of backups, and never appears in logs or diagnostic exports.

## Building from source

Playfin has two parts: a core written in Rust (`core/`) that handles the server, the cache and the downloads, and a SwiftUI app (`macos/`) on top of it. The two are connected with UniFFI.

```bash
brew install xcodegen swiftlint gitleaks
rustup target add aarch64-apple-darwin x86_64-apple-darwin
scripts/build-xcframework.sh   # builds the Rust core and generates the Xcode project
scripts/test-all.sh            # runs all tests and checks
scripts/package-release.sh     # builds the final app in build/Release
```

The reasons behind the main technical choices are written down in [`docs/decisions/`](docs/decisions/).

## Contributing

Bug reports and ideas are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) to get started.

## Licence

Playfin is released under the [Mozilla Public License 2.0](LICENSE). It includes mpv and FFmpeg (LGPL build). The full list of third-party components is in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) and in the app under Settings → About.

### Artwork in the screenshots

The screenshots show the real app with a demo library made of free films and books:

- *Sintel*, *Tears of Steel* and *Big Buck Bunny*: © Blender Foundation, [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/), from [studio.blender.org](https://studio.blender.org/films/).
- *Cosmos Laundromat* (poster by Andy Goralczyk) and *Sprite Fright*: © Blender Foundation / Blender Studio, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- The posters and stills of the older films, and the cover of *Dracula* (1897), are listed as public domain on Wikimedia Commons.

The images were cropped and resized. Their authors do not endorse Playfin.
