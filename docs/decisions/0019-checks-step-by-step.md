# 0019 — Checks, heavier as a release comes closer

Date: 2027-01-01. Decided by the maintainer: not every test at every commit.

| Step | When | What | Time here |
|---|---|---|---|
| `scripts/check.sh quick` | each commit | style, secrets, addresses | 3 s |
| `scripts/check.sh normal` | a feature is finished | + every usual test, core and app, translations | 1 min |
| `scripts/check.sh dev` | before a branch goes into `dev` | + the tests against a real Jellyfin server (0018) | 2 min |
| `scripts/check.sh release X.Y.Z` | on `dev`, before `scripts/release.sh` | + the app as published, and the questions of `docs/release-checklist.md` | a person |

- Each step does the former ones again. `main` only moves with a release: `dev` holds exactly what is not published yet.
- The real server comes at the entrance of `dev`, not at the end: it is fast, and a defect is easier to correct just after it was made.
- The clicks (0018) are only asked for big versions (`X.Y.0`). They are not automatic: Claude drives Playfin Test.
- `dev` and `release` remember the **files** that passed, in `.git/playfin-checks`: a merge that changes nothing does not ask for them again, and one changed line does. `release.sh` refuses to publish files that did not pass for this version.
- The last questions need a keyboard: a script or an agent cannot answer them.
- GitHub runs the usual tests on `dev` and `main`. The real server and the clicks stay on this Mac.

## A test that fails once

- It is tried a second time. If it passes, the step passes and **says so** (⚠️): it can hide a real defect.
- Two cases are known and not explained (2027-01-01): `SoundDeviceTests.testAnotherDeviceAtTheEndOfAVideo` (three failures, then more than 35 passes) and `Playback4KTests.test4KPlaybackThroughMPVPlayerView` (one). Each time, the player had not opened its sound or its file after 8 seconds. Suspected, not proven: the sound service of macOS, when several players open together. To look at again if they come back.
