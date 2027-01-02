# 0019 — Checks, heavier as a release comes closer

Date: 2027-01-01. Decided by the maintainer: not every test at every commit.

| Step | When | What | Time here |
|---|---|---|---|
| `scripts/check.sh quick` | each commit | style, secrets, addresses | 3 s |
| `scripts/check.sh normal` | a feature is finished | + every usual test, core and app, translations; then a review by Gemini of what the branch adds to `dev` | 1 min, or the time of the review |
| `scripts/check.sh dev` | before a branch goes into `dev` | + the tests against a real Jellyfin server (0018) | 2 min, or the time of the review |
| `scripts/check.sh release X.Y.Z` | on `dev`, before `scripts/release.sh` | + a review by Gemini of all that is new since `main`, the app as published, and the questions of `docs/release-checklist.md` | a person |

- Each step does the former ones again. `main` only moves with a release: `dev` holds exactly what is not published yet.
- The real server comes at the entrance of `dev`, not at the end: it is fast, and a defect is easier to correct just after it was made.
- The clicks (0018) are only asked for big versions (`X.Y.0`). They are not automatic: Claude drives Playfin Test.
- `dev` and `release` remember the **files** that passed, in `.git/playfin-checks`: a merge that changes nothing does not ask for them again, and one changed line does. `release.sh` refuses to publish files that did not pass for this version.
- The last questions need a keyboard: a script or an agent cannot answer them.
- GitHub runs the usual tests on `dev` and `main`. The real server and the clicks stay on this Mac.

## The review by Gemini

`scripts/review.sh dev` or `main`, called by the steps above. Another model reads what the author has just written.

- It runs beside the tests. It took from 1 to 5 minutes for small changes (2027-01-01).
- It gets a copy of the **committed** files, and nothing else of the Mac. It changes nothing.
- The same changes are reviewed once. Documentation alone is not reviewed. A merge into `dev` is not reviewed again, but everything is read a second time, together, before it goes into `main`.
- It also gets what was asked for (`.reviews/request-BRANCH.md`), and says for each point whether it is done: a point forgotten is a defect.
- Only high and medium defects count, and they stop the step. Each one is checked in the code first, because Gemini can be wrong. Then either it is fixed, or `scripts/review.sh dev answer "WHY"` answers. Both ask for a new review, with the former reports (`.reviews/`): Gemini judges the answer.
- After three reviews in a row with defects, it stops: the maintainer decides. Only a person, in a Terminal, can `accept` a defect.
- No network, no quota or no `agy`: `normal` says ⚠️ and goes on, `dev` and `release` do not pass.

## From a request to dev

The maintainer gives a list, and finds the result in `dev` with an app to try. Claude does the steps between, written in `.claude/skills/pipeline/SKILL.md`; the scripts refuse to skip the checks.

- `scripts/land.sh` ends the work of a branch: the `dev` step, the review against what was asked for, the app built, and only then `dev` moves to the branch. It pushes nothing.
- The app to try, `build/Release/nouvelle-version`, is never replaced while it is open: `scripts/land.sh app`, once it is closed.

## A test that fails once

- It is tried a second time. If it passes, the step passes and **says so** (⚠️): it can hide a real defect.
- `SoundDeviceTests.testAnotherDeviceAtTheEndOfAVideo` asked mpv all the time whether its sound was closed, and could miss it. It now counts what mpv announces (2027-01-01: 28 passes out of 28, four at the same time).
- The same test, once repaired, still failed one time in six: this was the app. Opening the sound again at the wrong moment froze mpv (`docs/pitfalls.md`). A ⚠️ is worth a look.
- Not explained: `Playback4KTests.test4KPlaybackThroughMPVPlayerView` (once) had not opened its file after 8 seconds. To look at again if it comes back.
