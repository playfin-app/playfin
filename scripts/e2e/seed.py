#!/usr/bin/env python3
"""Fills a new test server: accounts, libraries, scan. Usage: seed.py <address> <media folder>"""
import json
import pathlib
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ADDRESS, MEDIA = sys.argv[1], pathlib.Path(sys.argv[2])
ACCOUNTS = json.loads((pathlib.Path(__file__).parent / "accounts.json").read_text())
token = None


def call(method, path, body=None, **query):
    if query:
        path += "?" + urllib.parse.urlencode(query, doseq=True)
    who = 'MediaBrowser Client="Playfin tests", Device="Mac", DeviceId="playfin-e2e-seed", Version="1"' + (f', Token="{token}"' if token else "")
    request = urllib.request.Request(ADDRESS + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                     headers={"Authorization": who, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            data = answer.read()
    except urllib.error.HTTPError as error:
        sys.exit(f"{method} {path}: {error.code} {error.read()[:300]!r}")
    return json.loads(data) if data else None


admin = ACCOUNTS["admin"]
call("POST", "/Startup/Configuration", {"ServerName": "Playfin Tests", "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"})
call("GET", "/Startup/User")
call("POST", "/Startup/User", {"Name": admin["name"], "Password": admin["password"]})
call("POST", "/Startup/RemoteAccess", {"EnableRemoteAccess": False, "EnableAutomaticPortMapping": False})
call("POST", "/Startup/Complete")
token = call("POST", "/Users/AuthenticateByName", {"Username": admin["name"], "Pw": admin["password"]})["AccessToken"]

for key in ("viewer", "friend"):
    user = call("POST", "/Users/New", {"Name": ACCOUNTS[key]["name"], "Password": ACCOUNTS[key]["password"]})
    if key == "viewer":
        policy = user["Policy"] | {"EnableContentDownloading": False, "EnableCollectionManagement": False}
        call("POST", f"/Users/{user['Id']}/Policy", policy)

# Only what media.py wrote is used. (Jellyfin still asks MusicBrainz about the two invented authors: no option of a library stops it.)
TYPES = ["Movie", "Series", "Season", "Episode", "MusicArtist", "MusicAlbum", "Audio", "Book", "AudioBook", "Person"]
for name, kind in [("Films", "movies"), ("Series", "tvshows"), ("Music", "music"), ("Books", "books"), ("Empty", "movies")]:
    options = {"Enabled": True, "PathInfos": [{"Path": str(MEDIA / name)}], "EnableRealtimeMonitor": False, "SaveLocalMetadata": False,
               "EnableTrickplayImageExtraction": kind == "movies", "ExtractTrickplayImagesDuringLibraryScan": kind == "movies",
               "TypeOptions": [{"Type": t, "MetadataFetchers": [], "ImageFetchers": []} for t in TYPES]}
    call("POST", "/Library/VirtualFolders", {"LibraryOptions": options}, name=name, collectionType=kind, refreshLibrary="false")
call("POST", "/Library/Refresh")

expected = {"MovieCount": 32, "SeriesCount": 1, "EpisodeCount": 8, "SongCount": 121}
deadline = time.time() + 300
while True:
    time.sleep(1)
    counts = call("GET", "/Items/Counts")
    scan = next(t for t in call("GET", "/ScheduledTasks") if t["Key"] == "RefreshLibrary")
    if scan["State"] == "Idle" and scan.get("LastExecutionResult"):
        break
    if time.time() > deadline:
        sys.exit(f"the scan does not end: {counts}")
wrong = {k: (counts.get(k), v) for k, v in expected.items() if counts.get(k) != v}
if wrong:
    sys.exit(f"not what was expected (found, expected): {wrong}")
print("server filled:", {k: v for k, v in counts.items() if v})
