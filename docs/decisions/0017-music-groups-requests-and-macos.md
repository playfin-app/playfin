# 0017 — Music, watching together, requests, and more of macOS

Date: 2026-12-31. Checked against the sources of Jellyfin 12.4 and the description of the Seerr API, with fake servers and the real player. **Not yet tried on real servers.**

## Music

- Same volume: the gain measured by the server goes to `volume-gain` of mpv. It is never above 0 dB: the server does not tell the peaks of a song, and raising a quiet one could make them crackle. An album played alone keeps the differences wanted between its songs.
- Lyrics come from the server, which needs a plugin to find them. Without any, the app says which one to install; the administrator is told whether it is missing, turned off, or waiting for a restart (`/Plugins`). The same for the subtitles found online.
- Mix: a button beside the name of the music library, which plays the whole of it at random (or the genre chosen in its filters). It was on the pages of artists and albums, where it looked like their "Shuffle". The mix made by the server is only offered from a song.
- Repeat a song: mpv is at its end and paused. The jump to the beginning comes first, and `pause` is removed once `eof-reached` is false again (see 0016 for the same trap).
- The lyrics and the mixes come from the server. Lyrics without times are shown without following the song.

## Bookmarks

- Jellyfin has nothing like it: one file on this Mac for each profile, kept after a sign-out. A file that cannot be read is put aside, never written over.

## macOS

- One main window. The engine of the music lives in it: closing it stops the music, and a second one would play everything twice.
- A link or a title of Spotlight waits until the address of the server is chosen and the home has answered: the library shows sooner, from its copy, when the last address may belong to another server.
- Spotlight receives the titles once a day, all together, so that those removed from the server go away. Nothing changes if one library could not be read. A click opens the right profile first.
- **No App Intents.** They were written, then removed: without an Apple developer team, macOS does not recognise the app (`linkd`: "Unable to get teamId"), and an action that shows in Shortcuts but does not run is worse than none. The `playfin://` links do the same through "Open URLs". A web page can open them too: they never delete or change anything.

## Next episodes

- The choice is also on the Downloads screen: in the settings alone, nobody found it.
- A download of an episode also keeps its own picture (`thumb`): the poster and the background are those of the series, the same for all.
- On that screen, a series is one card. Its page only shows the episodes that are on this Mac, with their number and title.
- Off at first. Starts after two minutes, so that opening an episode by mistake costs nothing. An episode that the user deletes does not come back during the same session.

## Servers behind a gate (Cloudflare Access…)

- **No custom headers.** They were written, then removed: many precautions around secrets, for a case that nobody had. The last version with them is `488e50b`.
- What stays: a question asked of the server never follows a redirection to another one, and gets an error. The sign-in page of a hotel Wi-Fi would pass for a success, and the position of a video would be lost. A download does follow it (some servers keep their files elsewhere), and never takes a web page for the file.

## Requests (Seerr, Jellyseerr)

- This changes "Playfin only talks to your Jellyfin server": it also talks to the request server, whose address the user types, and to nothing else.
- The posters come from the request server when it keeps the pictures ("Enable Image Caching", off at first), otherwise from TMDB, as on its own pages. TMDB only gets the name of a picture: neither the account nor the session.
- Sign-in with Quick Connect: the request server gives a code, and the app approves it with the open account. No password to type. It gives that server access to the account, hence the sentence in the settings.
- The session is a cookie (`connect.sid`), kept like a token. The client follows no redirection, so that it cannot leave.
- A second address, for home or away. They are all asked at once which server they are; the local one is preferred, and waited for 0.8 s at most once the other has answered. Asked again after each change of network.
- **The session only goes to the right server.** On the network of a café, the same local address is someone else's device. Seerr gives its `vapidPublic` to anyone (`/settings/public`): a key made once per installation. Anything that does not have the same one is not given the cookie.
- An address that does not answer can still be added (the local one, from outside): it is checked before its first use. One where something else answers is refused.
- An expired session and a refusal are both a 403: `/auth/me` tells them apart. A 401 from there (often a proxy in front of it) says nothing of the Jellyfin session, which stays open.

## Watching together (SyncPlay)

- The server decides. What the user asks is sent to it, and it answers to everyone with a command and the time to carry it out. `PlayerController.groupControls` sends the buttons, the keys and the media keys that way.
- Clock: several exchanges (`/GetUtcTime`), the fastest one counts. Without it, a Mac a second ahead would start a second too early.
- To someone who joins a group that watches nothing, the server says "stop", then gives an empty queue. Neither closes the video that this person is watching, perhaps to share it.
- An item opens paused. `Ready` is only sent once its picture is on screen, at the right place.
- Every second, the position is read directly from mpv (the one on screen can be 250 ms old). Less than 0.12 s away: nothing. Up to 2.5 s: 8% faster or slower at most. More: a jump. Measured with two real players: less than 0.15 s between them.
- A network too slow for two seconds: the player pauses and says so, and everyone waits. This goes on apart from the commands: a pause asked by someone meanwhile must not make the others wait for ever. It then says that it is ready **paused**, because the server only sends the new start to everyone in that case.
- No group is asked for before its web socket has spoken, and one that was asked for is left whatever happens next: otherwise the account would stay in it on the server, and the others would wait for it.
- Closing the player is not leaving the group: the others go on, no longer wait for this Mac, and the next video opens again. The sleep timer leaves the group.
- A click on the picture does not pause in a group: a double click for the full screen would stop the film of everyone.
- Only videos: a group that plays music is not followed.
