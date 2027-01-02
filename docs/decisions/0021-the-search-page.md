# 0021 — The search page: what the library has, and apart, what it does not

Date: 2027-01-02. Asked by the maintainer, who chose between mock-ups.

## The page

- Tabs under the field: All, then one per library with a result, with the names and the order of the server. At the right, always there, "To add": what the request server (Seerr) finds and the library does not have. Before, it was under all the results.
- A menu at the left was tried first. No other page has one, and it takes the width of a poster from every row.
- Words and a line, not capsules: the navigation bar just above holds the same names.
- All: one row for a library, and one for its episodes. Nothing collapses: a row is short, and a tab shows a library alone.
- Never mixed: All has nothing to add in it. When the library has nothing, "To add" opens by itself; not offline, where nobody knows what the library has.
- A series of which seasons are missing is on both sides.

## The library

- One request per library, at the same time (under 0.2 s each), with the types that it holds. The artists are only asked for in the music: Jellyfin gives them for any `parentId`. One more for the collections and the playlists.
- Jellyfin looks for "2021" in the titles: "Dune 2021" found nothing. A year at the end of the text is sent apart (`years`), beside the text as it was typed, for "Blade Runner 2049".

## The request server

- Same text, same order and same number of results (three pages) as its site. A missing second or third page is not an error.
- People are left out: the app has no page for them.
- When its best result is a title that the library has while the library has found nothing, that title is shown ("Under another name"): Jellyfin only knows the names that it shows, TMDB knows those of every country.
- A film with the same name and the same year as a result of the library is not proposed: the request server only looks at the library from time to time.
