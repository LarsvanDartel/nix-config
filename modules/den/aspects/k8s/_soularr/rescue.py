# rescue — grabs releases Lidarr finds but cannot parse, and imports the ones it blocks on a close match.
import html
import os
import re
import sys
import time
import unicodedata
from datetime import datetime, timedelta, timezone

import requests

API = "http://lidarr.lidarr.svc/api/v1/"
DRY_RUN = bool(os.environ.get("DRY_RUN"))
# Titles release names spell differently; MusicBrainz has no alias for them.
ALIASES = {
    "<|°_°|>": ["Robot Face", "<I°_°I>"],
    "+": ["Plus"],
    "×": ["Multiply", "x"],
    "÷": ["Divide"],
    "=": ["Equals"],
    "−": ["Subtract"],
}
QUALITIES = ("FLAC", "FLAC 24bit", "MP3-320")
PARSE_REJECTIONS = ("Unable to parse", "Unknown Artist", "Wrong album")
# What may follow the album title; anything else makes it a different release.
TERMINATORS = re.compile(
    r"(19|20)\d\d|flac|mp3|web|cd|lp|vinyl|deluxe|expanded|remaster(ed)?|anniversary|edition|special|"
    r"japan(ese)?|bonus|reissue|16bit|24bit|24|320(kbps)?|cbr|v0|by|\d+th|ep|pop"
)
UNWANTED = re.compile(r"\b(dsd\d*|sacd|surround|5\.1|quadraphonic|instrumentals?|karaoke|tribute|live at)\b", re.I)
# A single or maxi-CD carries the album's name too.
SINGLE = re.compile(r"\b(cdm|cds|vls|single)\b", re.I)
MAX_BYTES = 3 * 10**9
# A dead torrent is dropped after a day, so one seeder is worth a try.
MIN_SEEDERS = 1

session = requests.Session()
session.headers["X-Api-Key"] = os.environ["LIDARR_API_KEY"]


def api(method, path, **kwargs):
    response = session.request(method, API + path, timeout=300, **kwargs)
    response.raise_for_status()
    return response.json() if response.content else None


def words(text):
    """Lower-case words, ignoring accents, dash and quote styles and HTML entities."""
    text = unicodedata.normalize("NFKD", html.unescape(html.unescape(text)))
    text = "".join(c for c in text if not unicodedata.combining(c)).lower()
    text = re.sub(r"['’‘`´]", "", text).replace("&", " and ")
    text = re.sub(r"\b(part|pt|vol)(\d)", r"\1 \2", text)
    return re.findall(r"[^\W_]+", text)


def unbracketed(text):
    return re.sub(r"[\(\[\{][^\)\]\}]*[\)\]\}]", " ", html.unescape(html.unescape(text)))


def names(title):
    """The word lists a release name may spell this album title with."""
    spellings = [unbracketed(title), *ALIASES.get(title, [])]
    return [w for w in map(words, spellings) if w]


def matches(release_title, artist, title):
    text = words(unbracketed(release_title).replace("_", " "))
    artist_words = words(artist)
    for start in range(len(text) - len(artist_words) + 1):
        if text[start : start + len(artist_words)] != artist_words:
            continue
        # Only a year may precede the artist or sit between artist and album.
        if not all(re.fullmatch(r"(19|20)\d\d", w) for w in text[:start]):
            return False
        rest = text[start + len(artist_words) :]
        while rest and re.fullmatch(r"(19|20)\d\d", rest[0]):
            rest = rest[1:]
        for name in names(title):
            tail = rest[len(name) :]
            if rest[: len(name)] == name and (not tail or TERMINATORS.fullmatch(tail[0])):
                return True
    return False


def usable(release, album, seen):
    quality = release["quality"]["quality"]["name"]
    torrent = release["protocol"].lower().startswith("torrent")
    if release["title"] in seen or quality not in QUALITIES or release["size"] > MAX_BYTES:
        return False
    if UNWANTED.search(release["title"]) and not UNWANTED.search(album["title"]):
        return False
    if album["albumType"] != "Single" and SINGLE.search(release["title"].replace("_", " ")):
        return False
    # Usenet is off for the trial in configarr.nix; a parse rejection would otherwise overrule that.
    if not torrent or (release.get("seeders") or 0) < MIN_SEEDERS:
        return False
    # Lidarr's own approval stands; otherwise only parsing may be overruled, and our match decides.
    rejections = release.get("rejections", [])
    if release.get("approved"):
        return True
    if not any(r.startswith(PARSE_REJECTIONS) for r in rejections):
        return False
    return matches(release["title"], album["artist"]["artistName"], album["title"])


def preference(release):
    return (
        release["protocol"].lower().startswith("usenet"),
        release["quality"]["quality"]["name"] != "MP3-320",
        release.get("seeders") or 0,
    )


def queue():
    return api("GET", "queue?pageSize=1000")["records"]


def drop_stalled(records):
    """Removes torrents without any progress after a day, so another source gets a turn."""
    cutoff = datetime.now(timezone.utc) - timedelta(days=1)
    for item in records:
        added = item.get("added")
        if (
            item["protocol"].lower().startswith("torrent")
            and item["status"] in ("queued", "downloading", "warning")
            and item.get("sizeleft", 0) == item.get("size", 0)
            and added
            and datetime.fromisoformat(added.replace("Z", "+00:00")) < cutoff
        ):
            print("stalled", item["title"])
            if not DRY_RUN:
                api("DELETE", f"queue/{item['id']}?removeFromClient=true&blocklist=true")


def import_blocked(records, albums):
    """Manually imports finished downloads of still-empty albums when every file maps to a track."""
    for item in records:
        album = albums.get(item.get("albumId"))
        if (
            item.get("trackedDownloadState") not in ("importFailed", "importBlocked")
            or not album
            or album["statistics"]["trackFileCount"]
            or UNWANTED.search(item["title"])
        ):
            continue
        files = api(
            "GET",
            "manualimport",
            params={
                "folder": item["outputPath"],
                "downloadId": item["downloadId"],
                "artistId": item["artistId"],
                "filterExistingFiles": False,
                "replaceExistingFiles": True,
            },
        )
        tracks = [t["id"] for f in files for t in f.get("tracks", [])]
        complete = files and all(
            f.get("tracks") and f.get("album", {}).get("id") == album["id"] and f.get("albumReleaseId") for f in files
        )
        if not complete or len(tracks) != len(set(tracks)):
            print("needs a look", item["title"])
            continue
        print("import", item["title"], len(files), "files")
        if DRY_RUN:
            continue
        api(
            "POST",
            "command",
            json={
                "name": "ManualImport",
                "importMode": "auto",
                "replaceExistingFiles": False,
                "files": [
                    {
                        "path": f["path"],
                        "artistId": item["artistId"],
                        "albumId": album["id"],
                        "albumReleaseId": f["albumReleaseId"],
                        "trackIds": [t["id"] for t in f["tracks"]],
                        "quality": f["quality"],
                        "downloadId": item["downloadId"],
                        "disableReleaseSwitching": False,
                    }
                    for f in files
                ],
            },
        )


def grab_missing(albums, records):
    queued = {item.get("albumId") for item in records}
    missing = [
        a for a in albums.values() if a["monitored"] and not a["statistics"]["trackFileCount"] and a["id"] not in queued
    ]
    print(len(missing), "albums missing")
    grabbed = 0
    for album in missing:
        label = f"{album['artist']['artistName']} - {album['title']}"
        try:
            # A release grabbed before either failed or was removed: never take it again.
            history = api("GET", "history", params={"albumId": album["id"], "pageSize": 100})["records"]
            seen = {h["sourceTitle"] for h in history if h["eventType"] == "grabbed"}
            results = api("GET", "release", params={"albumId": album["id"]})
            found = [r for r in results if usable(r, album, seen)]
            if not found:
                # The log is where a missing alias or terminator shows up.
                close = [r["title"] for r in results if r["quality"]["quality"]["name"] in QUALITIES]
                print("nothing", label, f"({len(results)} results)", close[:4])
                continue
            best = max(found, key=preference)
            print("grab", label, "<-", best["title"], f"({best['quality']['quality']['name']}, seeders {best.get('seeders')})")
            grabbed += 1
            if not DRY_RUN:
                body = {"guid": best["guid"], "indexerId": best["indexerId"], "albumId": album["id"], "artistId": album["artistId"]}
                api("POST", "release", json=body)
        except requests.RequestException as error:
            print("failed", label, error, file=sys.stderr)
        time.sleep(5)
    print("grabbed", grabbed)


def main():
    albums = {a["id"]: a for a in api("GET", "album")}
    records = queue()
    drop_stalled(records)
    import_blocked(records, albums)
    grab_missing(albums, queue())


if __name__ == "__main__":
    main()
