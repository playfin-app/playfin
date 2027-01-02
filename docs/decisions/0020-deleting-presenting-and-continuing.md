# 0020 — Deleting from the server, presenting a missing title, next episodes

Date: 2027-01-01. Asked by the maintainer.

## Deleting from the server

- Jellyfin has one address to delete anything (`DELETE /Items/{id}`): a film with its files, but a whole library as well. The core only lets through a film, a series, a season, an episode, a video, a book, an album or a song (`is_deletable`), and reads the item again just before.
- A folder is allowed: this is what a book in several files is. The page of an author, which is a folder too, has no button: it would erase all their books.
- The button only shows when the server says `CanDelete` for this item and this account. It answers 401 to a refusal: this is not the end of the session.
- Always confirmed, with what goes away. Not while the title is being played. What was downloaded on this Mac stays.
- The title leaves every list at once (`onDeletion` for the pages already open), then everything is read again.

## Presenting a title that the library does not have

- Laid out like the page of a film, from the request server: `/movie/{id}` or `/tv/{id}`, then `/recommendations`, or `/similar` when there is none.
- The address of the trailer is made by the app from the YouTube key: the one of the answer could lead anywhere.
- The actors open nothing: the library may not know them.
- Similar titles that the library already has open there (`jellyfinMediaId`).

## Next episodes in "Continue watching"

- One card for a series: its episode in progress, otherwise the next one. `/Shows/NextUp` also gives the episode in progress.
- The server does not say when a series was last watched. The dates of the last 100 episodes played do: a next episode takes the place that its series has among the titles in progress.
- A series left for a year is no longer proposed, as on the pages of Jellyfin.
