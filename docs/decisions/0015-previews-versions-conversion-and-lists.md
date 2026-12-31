# 0015 — Seek-bar previews, versions, conversion by the server, and lists

Date: 2026-12-30. Checked against the source of Jellyfin 12.4 and its API description, with fake servers. **Not yet tried on a real server.** (0014 is the webOS decision, on its own branch.)

## Seek-bar previews ("trickplay")

- `GET /Items?fields=Trickplay` describes the thumbnails, `/Videos/{id}/Trickplay/{width}/{sheet}.jpg` gives them by sheets of 100. The sheets need the access token: the core downloads them (`trickplay.rs`, `trickplay_sheet`).
- A sheet is downloaded when the mouse first passes over its part of the video. Three stay decoded (about 20 MB each), the others are kept as JPEG.
- Simulated on 2026-12-30 with a film of 100 minutes whose picture shows its own time, 600 thumbnails on 6 sheets and a server asking for the token: the right picture at 0:00, 24:25, 50:00, 1:13:08 and 1:39:51, about 50 ms after the mouse.

## Several files for one item

- A file is a "media source". The first of the list is the one played by default; another one is asked for with `mediaSourceId`.
- Every report carries the file played: since Jellyfin 12 the server keeps one position per file, and gives back the one of the file watched last. The app therefore resumes at the position of the item, whatever the file.
- The choice is remembered on this Mac, for each profile, and followed by the downloads. The chosen file is noted in the saved record of the item (`PlayfinSourceId`), not in a new column: older versions of the app can still open the database.

## Conversion by the server

- Direct play stays the rule. The server is asked (`POST /Items/{id}/PlaybackInfo`) only when the player really failed (cannot open, no picture, no sound) or when a quality was chosen. The list of codecs in `media_info.rs` does not decide: mpv reads formats that are not in it.
- Two attempts: the picture is copied when possible (light for the server), then everything is converted. Then a message.
- The stream is HLS (`hevc,h264` in `ts`). It has one sound track, so choosing another one asks for another stream. Its subtitles come separately, never burnt into the picture; DVD subtitles (VobSub) are not available.
- A converted stream has no chapter: those read in the file are kept, otherwise the server's (`fields=Chapters`). mpv does not know them, so the player jumps to their time.
- A quality only counts for the video it was chosen for. Kept for the following ones, it was forgotten, and everything played in low quality.
- While another stream opens, the player knows no position yet: the one asked for is kept. Without it, a second change of quality started the film again from zero.
- A file that could not be read stays marked as such while it is open: a change of quality never goes back to it.
- No sound: mpv is asked which formats it can decode (`decoder-list`). A Mac without a sound output has no sound either, and converting would change nothing.
- mpv numbers the files it is given. What it says about the former one can arrive after the next one was started: its number tells them apart.
- The server hears about a video with its first picture, not before: a file given up at once stayed "being watched".
- Changing profile stops the video before the server is left, so that the server is told to end its conversion. The last position goes to the profile that was watching.
- The address must be on the same server: the player sends the access token with every request. The reports carry `PlaySessionId`: they keep the conversion alive, and the stop report ends it. `DELETE /Videos/ActiveEncodings` ends those that never started.
- The address checks come from `feat/webos` (`core/src/client/playback.rs`): merging that branch will need the two files to be brought together.

## Playlists and collections

- The videos of a list follow one another through `videoQueue`, which then gives `upNext` and `previousEpisode`.
- Changes leave one at a time, then the list is read again from the server. An answer asked for before a change is ignored, and nothing is sent after a refused change: the order on screen was no longer the server's.
- A title can be twice in a playlist: the place clicked decides where it starts, not the title.
- A deleted playlist closes its own page, not the one in front.
- The server hides the "Playlists" library when it is empty: the libraries are read again after a deletion, as after the first playlist.
- Picture of a playlist: the server puts the covers together only once, with the first title added (four times the same), and never again. The app makes it itself from the first four different covers.
- Photo chosen by the user: the server only lets administrators change a picture. For the other accounts it is kept on this Mac (`PlaylistPhotos`). The server's own picture is exactly square, so a photo is never sent square (one pixel taller): every Mac tells them apart, with nothing to remember. Only an administrator is offered to remove one that is on the server.
- In a playlist, a click on a video opens its page; the button on its picture plays the list from there. A click on a song plays it, as in an album.
- The server deletes anything at `DELETE /Items/{id}`, films and their files included: `delete_playlist` first checks that the item is a playlist. It answers 401 when the user may not delete it, which must not be taken for an expired session (pitfall 1).
- Collections are common to every user: changing them needs `EnableCollectionManagement`.

## Pages opened from "More like this"

Going from one suggestion to the next replaces the page instead of adding one: "Back" leads to the title one started from. A page opened in another way (an actor) is added as usual. The replaced page is closed once hidden, or as soon as a swipe begins: the swipe would uncover it.

## Answers that come back late

The profile, the page or the video can change while the server answers. The client and the profile are noted before the request and compared after it: a late answer changes nothing. An expired session (401) is reported by the secondary requests too (lists, similar titles, extras, change of quality), instead of being shown as an empty answer.

## Episodes

- One rule everywhere (home, season, downloads, lists): a click on an episode opens its page, and the button on its picture plays it. In a season, the whole card used to play it: its page could not be reached.
- Under an episode, its whole season, open on the next one. Going from one to the next takes the place of the page, as for "More like this".
