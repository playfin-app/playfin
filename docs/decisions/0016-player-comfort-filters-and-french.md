# 0016 — Comfort in the player, filters, and the interface in French

Date: 2026-12-31. Checked with the embedded mpv (0.41) and FFmpeg, small video files and fake servers. **Not yet tried on a real server.**

## Second subtitles

- mpv shows them at the top of the picture (`secondary-sid`). They are "selected" too in its list of tracks: only `main-selection` tells them from the first ones.
- Subtitles made of pictures (Blu-ray, DVD) keep their own place: not offered as second ones.
- They go away with the first ones (Off, C key), and come back with them. The two languages are remembered for the series.

## Picture of the video

- mpv's `screenshot` commands do not work here: they cannot read what the video chip has decoded, and the FFmpeg of the app writes no pictures. The current picture is drawn a second time by mpv, off the screen, at the size of the video, and macOS writes the PNG.
- On an HDR display the pixels are BT.2100 PQ: converted to ordinary colours, otherwise the picture looks grey elsewhere.
- Files go to Pictures ▸ Playfin and are never written over.

## Sleep timer and "Are you still watching?"

- The sound goes down for 10 seconds, then the playback is **paused**, not stopped: the position is kept. A key, a click or the mouse during these seconds cancels everything.
- "End" is the end of the video or of the song; the end of the chapter in an audiobook, where the sound goes down in half a second: after that, it is already the next chapter.
- mpv pauses at the end of a file (`keep-open`) and would open the next one paused. `pause` is removed **after** `loadfile`: before, the former file reaches its end again and pauses at once.
- The question comes after 4 videos started by themselves (setting). Only what happens in the player counts as a presence.
- Paused, the screen may turn off. Music never kept it on for a good reason: it only keeps the Mac awake now.

## Clearer voices and night mode

- The FFmpeg of the app has no compressor (`dynaudnorm`, `loudnorm`, `acompressor`, `dialoguenhance`) and mpv is not to be changed. What it has: volumes per channel (`pan`) and an equaliser.
- 5.1 and more: the centre channel, where films put the voices, is kept as it is and the others are lowered. Nothing is raised: a loud voice would crackle. The volume of the player makes up for it.
- Stereo: what both sides have in common is kept, their difference is lowered, and the frequencies of the words are brought out.
- Films only: music is played as it was made.
- Night mode lowers everything but the voices, the bass most of all, and asks the Dolby decoders to apply the reduction written in the sound by the studio (`ad-lavc-ac3drc`, `heavy_compr`). Other formats have nothing like it: it is less effective there.
- The filter is made for the channels of one file: it is removed before the next one, or that one could be silent.
- A sound changed on the way cannot be sent as it is to an amplifier: these settings replace the passthrough.

## Subtitles found on the web

- The server does the search, with its plugins and for the accounts allowed to (`EnableSubtitleManagement`). The app still only talks to the server.
- `POST …/RemoteSearch/Subtitles/{id}` answers 204 even when the download failed: the app waits until the file is listed with the video (20 seconds). It compares the files, not their addresses: a new one changes the numbers of the others. For the same reason, mpv is given the new address even when it has already opened it.

## Filters

- Years, rating and 4K are applied on the Mac, on lists that are already complete. The server has no filter for HDR: the films are described once per session, when it is asked for.
- If the server does not answer, the HDR filter is removed with a message: an empty grid would say that there are no such films.

## French

- This changes decision 0011: English is still the language of the code, of the tests and of the keys, and the interface also exists in French.
- `Text("…")` and `Button("…")` translate by themselves. Anything else goes through `tr("…")`. **Never** a name used by the server (`"Series"`, `"Primary"`) or saved in the preferences.
- No sentence made of pieces ("2 episode" + "s"): one text for each case.
- `scripts/check-translations.py` lists the texts without a French version, after a build.
