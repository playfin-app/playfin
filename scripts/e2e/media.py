#!/usr/bin/env python3
"""Makes the media of the test server with ffmpeg: small, free of rights, with everything Playfin has to deal with.

Usage: media.py <folder>. Long enough for a position to be kept: Jellyfin forgets the one of a video under 300 seconds.
"""
import pathlib
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from xml.sax.saxutils import escape

OUT = pathlib.Path(sys.argv[1]).resolve()
TMP = pathlib.Path(tempfile.mkdtemp(prefix="playfin-media-"))


def ff(*args):
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *map(str, args)], check=True)


def folder(*parts):
    path = OUT.joinpath(*parts)
    path.mkdir(parents=True, exist_ok=True)
    return path


def subtitles(name, text, seconds, shift=0.0):
    """One line every 5 seconds, which says its own time: a delay can be seen."""
    def stamp(s):
        ms = int(round(s * 1000))
        return f"{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02},{ms % 1000:03}"
    path = TMP / f"{name}.srt"
    lines = [f"{i + 1}\n{stamp(t + shift)} --> {stamp(t + shift + 4)}\n{text} {t // 60}:{t % 60:02}\n"
             for i, t in enumerate(range(0, seconds - 5, 5))]
    path.write_text("\n".join(lines), encoding="utf-8")
    return path


def chapters(name, titles, seconds):
    path = TMP / f"{name}.txt"
    step = seconds * 1000 // len(titles)
    path.write_text(";FFMETADATA1\n" + "".join(
        f"[CHAPTER]\nTIMEBASE=1/1000\nSTART={i * step}\nEND={(i + 1) * step}\ntitle={t}\n" for i, t in enumerate(titles)))
    return path


def picture(path, colours, size):
    ff("-f", "lavfi", "-i", f"gradients=s={size}:c0={colours[0]}:c1={colours[1]}:x0=0:y0=0:x1=300:y1=400:d=1", "-frames:v", 1, "-update", 1, path)


def nfo(path, kind, **values):
    body = "".join(f"  <{k}>{escape(str(v))}</{k}>\n" for k, vs in values.items() for v in (vs if isinstance(vs, list) else [vs]))
    path.write_text(f'<?xml version="1.0" encoding="utf-8"?>\n<{kind}>\n{body}  <lockdata>true</lockdata>\n</{kind}>\n', encoding="utf-8")


# A picture that changes all the time, with its own clock.
FILM = 600
base, small, short = TMP / "film.mp4", TMP / "small.mp4", TMP / "short.mp4"


def video(path, size, seconds, rate):
    ff("-f", "lavfi", "-i", f"testsrc2=s={size}:r=12:d={seconds}", "-c:v", "libx264", "-preset", "veryfast", "-b:v", rate, "-g", 24,
       "-pix_fmt", "yuv420p", path)


with ThreadPoolExecutor() as pool:
    list(pool.map(lambda a: video(*a), [(base, "1920x1080", FILM, "900k"), (small, "640x360", FILM, "200k"), (short, "640x360", 360, "150k")]))

sound = {}
for name, layout, tone, seconds, codec in [
    ("fr", "stereo", 330, FILM, ["aac", "-b:a", "64k"]), ("en", "5.1", 440, FILM, ["ac3", "-b:a", "192k"]),
    ("comment", "stereo", 220, FILM, ["aac", "-b:a", "64k"]), ("short", "stereo", 300, 360, ["aac", "-b:a", "64k"]),
    ("song", "stereo", 523, 8, ["aac", "-b:a", "64k"]), ("part", "mono", 260, 420, ["aac", "-b:a", "32k"]),
    ("book", "mono", 200, 1200, ["aac", "-b:a", "32k"])]:
    sound[name] = TMP / f"{name}.{'ac3' if codec[0] == 'ac3' else 'm4a'}"
    ff("-f", "lavfi", "-i", f"sine=f={tone}:d={seconds},volume=0.1,aformat=channel_layouts={layout}", "-c:a", *codec, sound[name])

# ---- The film with everything: two versions, three sounds, subtitles inside and beside.
home = folder("Films", "Grand Voyage (2021)")
fr, en, sdh = subtitles("fr", "Français", FILM), subtitles("en", "English", FILM), subtitles("sdh", "[door] English", FILM)
late = subtitles("fr-CA", "Québec en retard", FILM, shift=1.5)
marks = chapters("film", ["Departure", "The crossing", "The storm", "Arrival"], FILM)
for picture_file, label in [(base, "1080p"), (small, "360p")]:
    ff("-i", picture_file, "-i", sound["fr"], "-i", sound["en"], "-i", sound["comment"], "-i", fr, "-i", en, "-i", sdh, "-i", marks,
       "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map", "3:a", "-map", "4", "-map", "5", "-map", "6", "-map_chapters", 7, "-c", "copy", "-c:s", "srt",
       "-metadata:s:a:0", "language=fre", "-metadata:s:a:1", "language=eng", "-metadata:s:a:2", "language=eng", "-metadata:s:a:2", "title=Commentary",
       "-metadata:s:s:0", "language=fre", "-metadata:s:s:1", "language=eng", "-metadata:s:s:2", "language=eng", "-metadata:s:s:2", "title=English SDH",
       "-disposition:s:2", "hearing_impaired", home / f"Grand Voyage (2021) - {label}.mkv")
    shutil.copy(late, home / f"Grand Voyage (2021) - {label}.Québec.fr-CA.srt")
nfo(home / "movie.nfo", "movie", title="Grand Voyage", year=2021, plot="Two versions, three sound tracks, four subtitles and chapters.",
    genre=["Adventure", "Drama"], rating=7.8, mpaa="PG")
picture(home / "poster.jpg", ("0x1d3557", "0xe63946"), "400x600")
picture(home / "backdrop.jpg", ("0x1d3557", "0xe63946"), "1280x720")

# ---- Ordinary films, and the titles that break a layout.
LONG = "The Extraordinary and Quite Endless Adventures of a Very Small Title That Kept Growing Until Nobody Could Read It on One Line"
films = [("L'Été où Zoé a ri", 2019, ["Comedy"], 6.4), (LONG, 2018, ["Comedy", "Family"], 5.1), ("Ça & là : œuvre n° 7", 2017, ["Drama"], 8.2), ("東京の夜", 2016, ["Drama"], 7.0),
         ("A", 2015, ["Thriller"], 4.9), ("1984 bis", 1984, ["Science Fiction"], 7.7), ("No Year", None, [], None)]
films += [(f"Plain Film {n:02}", 1990 + n, [["Action", "Comedy", "Horror"][n % 3]], 5 + n % 5) for n in range(1, 24)]


def film(entry):
    number, (title, year, genres, rating) = entry
    name = "".join(c for c in title if c not in '/:\\')[:80].strip()
    place = folder("Films", f"{name} ({year})" if year else name)
    ff("-i", short, "-i", sound["short"], "-c", "copy", place / f"{place.name}.mp4")
    values = dict(title=title, plot="A short film made for the tests.", genre=genres)
    if year: values["year"] = year
    if rating: values["rating"] = rating
    nfo(place / "movie.nfo", "movie", **values)
    if number % 4: # some have no picture
        picture(place / "poster.jpg", (f"0x{(number * 47) % 200 + 30:02x}5070", f"0x20{(number * 31) % 200 + 30:02x}90"), "400x600")


with ThreadPoolExecutor() as pool:
    list(pool.map(film, enumerate(films)))
# A file that cannot be played.
broken = folder("Films", "Broken File (2001)")
(broken / "Broken File (2001).mp4").write_bytes(b"not a video " * 5000)
nfo(broken / "movie.nfo", "movie", title="Broken File", year=2001, plot="This file cannot be played.")

# ---- A series of two seasons.
show = folder("Series", "Les Saisons (2020)")
nfo(show / "tvshow.nfo", "tvshow", title="Les Saisons", year=2020, plot="A series of two seasons.", genre="Drama")
picture(show / "poster.jpg", ("0x2a9d8f", "0xe9c46a"), "400x600")
for season, count in [(1, 5), (2, 3)]:
    for n in range(1, count + 1):
        place = folder("Series", show.name, f"Season {season:02}") / f"Les Saisons S{season:02}E{n:02}.mkv"
        ff("-i", short, "-i", sound["short"], "-i", subtitles(f"s{season}e{n}", f"S{season}E{n}", 360), "-map", "0:v", "-map", "1:a", "-map", "2", "-c", "copy", "-c:s", "srt",
           "-metadata:s:a:0", "language=fre", "-metadata:s:s:0", "language=eng", place)
        nfo(place.with_suffix(".nfo"), "episodedetails", title=f"Chapter {['One', 'Two', 'Three', 'Four', 'Five'][n - 1]}", season=season, episode=n, plot=f"Episode {n} of season {season}.")

# ---- Music: an album whose numbers go beyond 99, and a short one with lyrics.
album = folder("Music", "The Counters", "One Hundred and Twenty")


def song(n):
    ff("-i", sound["song"], "-c", "copy", "-metadata", f"title=Song number {n}", "-metadata", "artist=The Counters", "-metadata", "album_artist=The Counters",
       "-metadata", "album=One Hundred and Twenty", "-metadata", f"track={n}/120", "-metadata", "genre=Pop", "-metadata", "date=2022", album / f"{n:03} - Song number {n}.m4a")


with ThreadPoolExecutor() as pool:
    list(pool.map(song, range(1, 121)))
picture(album / "folder.jpg", ("0x6a4c93", "0xff595e"), "500x500")
other = folder("Music", "Élodie Ñandú", "Paroles")
ff("-i", sound["short"], "-c", "copy", "-metadata", "title=Chanson avec paroles", "-metadata", "artist=Élodie Ñandú", "-metadata", "album_artist=Élodie Ñandú", "-metadata", "album=Paroles",
   "-metadata", "track=1", "-metadata", "genre=Chanson", other / "01 - Chanson avec paroles.m4a")
(other / "01 - Chanson avec paroles.lrc").write_text("".join(f"[{t // 60:02}:{t % 60:02}.00]Ligne à {t // 60}:{t % 60:02}\n" for t in range(0, 350, 7)), encoding="utf-8")

# ---- Audiobooks: in several files, and in one with chapters.
parts = folder("Books", "Ana Author", "Book in Parts")
for n in range(1, 5):
    ff("-i", sound["part"], "-c", "copy", "-metadata", f"title=Part {n}", "-metadata", "album=Book in Parts", "-metadata", "artist=Ana Author", "-metadata", "album_artist=Ana Author", "-metadata", f"track={n}", parts / f"{n:02} - Part {n}.m4a")
single = folder("Books", "Ben Writer", "Book with Chapters")
ff("-i", sound["book"], "-i", chapters("book", [f"Chapter {n}" for n in range(1, 13)], 1200), "-map", "0:a", "-map_chapters", 1, "-c", "copy", "-metadata", "title=Book with Chapters",
   "-metadata", "album=Book with Chapters", "-metadata", "artist=Ben Writer", "-metadata", "album_artist=Ben Writer", "-f", "mp4", single / "Book with Chapters.m4b")

folder("Empty")
shutil.rmtree(TMP)
print("media ready:", sum(1 for p in OUT.rglob("*") if p.is_file()), "files")
