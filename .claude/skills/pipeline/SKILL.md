---
name: pipeline
description: Takes what the maintainer wants in Playfin (features, defects, a list of remarks after trying the app) all the way to dev - branch, code, tests, real server, review by Gemini, merge, app to try. Use it each time the maintainer gives something to add or to fix in Playfin ("voici mes retours", "j'aimerais avoir…", "ça ne marche pas", a numbered list, screenshots), even without the word pipeline. Not for a question, nor for a release.
---

# From a request to dev

The maintainer gives a list, and finds everything in `dev`, with an app to try. They check by hand there, not before.
Merging into `dev` needs no other permission, as long as `scripts/land.sh` does it. Why it is so: `docs/decisions/0019`.

## 1. Understand

- One line per point. Read the code and `docs/pitfalls.md` before promising anything.
- Ask only what would change the result and cannot be found: all the questions at once, before starting. For the rest, take
  the usual choice and say so at the end.
- The list goes on growing while you work? Add the points to the request, or to the next branch if this one is nearly done.

## 2. Prepare

- A branch from `dev`: `feat/…`, `fix/…` or `chore/…`. Never work on `dev` itself.
- Write `.reviews/request-BRANCH.md` (`-` for `/`): every point, numbered, in the words of the maintainer, with their answers.
  Gemini compares the code with it. It leaves this Mac: no address, account, password or name of a person.
- A point that the maintainer puts off is marked "left for later". You never decide that alone.

## 3. One point at a time

1. See the defect happen first: a test that fails. For a feature, a test that says what it must do.
2. Write the code, then the smallest test that would have caught the defect. Check that the test fails without the code.
3. What can be seen is looked at: a rendering (`ScreenshotTests`) or Playfin Test (`scripts/e2e/app.sh`, decision 0018).
4. `scripts/check.sh quick`, then one commit per point.

## 4. Land

`scripts/land.sh`, outside the sandbox and in the background. It checks, reviews, builds, moves `dev`, and prepares the app.

- **A test fails**: find the cause. Never delete, loosen or skip a test to pass.
- **Gemini finds a defect**: check it in the code.
  - Right: fix it with a test, commit, `scripts/land.sh` again.
  - Wrong: `scripts/review.sh dev answer "WHY"`, with the proof, one answer for all
    the wrong ones. Gemini judges it.
- **The app is open**: it is not replaced. Say it, and run `scripts/land.sh app` once it is closed.

## 5. Stop and ask

- After three reviews in a row with defects. Never set `MAX_REVIEWS`, nor `accept` a defect: the maintainer does.
- When a point turns out to be another question, much bigger, or contrary to a decision in `docs/decisions/`.
- Before anything that deletes data of the maintainer, costs money, or adds a dependency.
- Always refused until now: changing mpv, the Accessibility permission, Docker.

When one point is stuck, finish the others in their own branch rather than keep everything waiting.

## 6. Tell

In simple, short French:

- for each point: what has changed, and how to try it in a few seconds;
- what was chosen without asking;
- what no test could check for real (a real Seerr, headphones, HDR…);
- a ⚠️ (a test that passed the second time only), and the answers given to Gemini.

Pushing, a pull request and a release are only done when asked.
