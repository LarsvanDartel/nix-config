# transcode — re-encodes video to AV1 on the GPU in place: the library nightly, or a sabnzbd download before import; configured via environment by services/transcode.nix.

import json
import logging
import os
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib import error, request

FFMPEG = os.environ["FFMPEG"]
FFPROBE = os.environ["FFPROBE"]
DEVICE = os.environ["DEVICE"]
LIBRARIES = [Path(p) for p in json.loads(os.environ["LIBRARIES"])]
SKIP_CODECS = {c.lower() for c in json.loads(os.environ["SKIP_CODECS"])}
ARRS = json.loads(os.environ["ARRS"])
MIN_SIZE = int(os.environ["MIN_SIZE_MIB"]) * 1024 * 1024
MIN_FREE = int(os.environ["MIN_FREE_GIB"]) * 1024 ** 3
MIN_SAVING = float(os.environ["MIN_SAVING"])
MAX_PER_RUN = int(os.environ["MAX_PER_RUN"])
PARALLEL = int(os.environ["PARALLEL"])
QUALITY = os.environ["QUALITY"]
DRY_RUN = os.environ["DRY_RUN"] == "1"
UNMONITOR = os.environ["UNMONITOR"] == "1"
STATE_FILE = Path(os.environ["STATE_FILE"])
IMPORT_DIR = Path(os.environ["IMPORT_DIR"])

SUFFIXES = {".mkv", ".mp4", ".m4v", ".avi", ".mov", ".ts", ".wmv", ".mpg"}

# Skip files touched recently: an arr import may still be moving them in.
SETTLE = 600

LOGGER = logging.getLogger("transcode")


def run(argv, **kw):
    return subprocess.run(argv, capture_output=True, text=True, **kw)


def probe(path):
    """ffprobe -> (video codec, duration, n_audio, n_subs), or None."""
    res = run([
        FFPROBE, "-v", "error", "-print_format", "json",
        "-show_format", "-show_streams", str(path),
    ])
    if res.returncode != 0:
        LOGGER.warning("%s: ffprobe failed: %s", path, res.stderr.strip()[:200])
        return None
    try:
        data = json.loads(res.stdout)
    except json.JSONDecodeError:
        return None

    streams = data.get("streams", [])
    video = [s for s in streams if s.get("codec_type") == "video"]
    if not video:
        return None
    try:
        duration = float(data.get("format", {}).get("duration", 0.0))
    except (TypeError, ValueError):
        duration = 0.0
    return {
        "codec": (video[0].get("codec_name") or "").lower(),
        "duration": duration,
        "audio": len([s for s in streams if s.get("codec_type") == "audio"]),
        "subs": len([s for s in streams if s.get("codec_type") == "subtitle"]),
    }


def load_state():
    try:
        return json.loads(STATE_FILE.read_text())
    except (OSError, json.JSONDecodeError):
        return {}


def save_state(state):
    tmp = STATE_FILE.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=1, sort_keys=True))
    os.replace(tmp, STATE_FILE)


def identity(st):
    """What makes a state entry stale: the file changed underneath us."""
    return f"{st.st_size}:{st.st_mtime_ns}"


def vaapi_works():
    """Encode two seconds of test pattern. Cheap, and unambiguous."""
    res = run([
        FFMPEG, "-hide_banner", "-loglevel", "error",
        "-init_hw_device", f"vaapi=va:{DEVICE}",
        "-f", "lavfi", "-i", "testsrc=size=640x480:rate=25:duration=2",
        "-vf", "format=nv12,hwupload", "-c:v", "av1_vaapi",
        "-f", "null", "-",
    ])
    if res.returncode != 0:
        LOGGER.error("VAAPI unusable, nothing will be encoded: %s",
                     res.stderr.strip()[:400])
        return False
    return True


def free_bytes(path):
    st = os.statvfs(path)
    return st.f_bavail * st.f_frsize


def candidates(state):
    """Files worth encoding, largest first — biggest win per unit of risk."""
    found = []
    now = time.time()

    for library in LIBRARIES:
        for path in sorted(library.rglob("*")):
            if path.suffix.lower() not in SUFFIXES or not path.is_file():
                continue
            try:
                st = path.stat()
            except OSError:
                continue
            if st.st_size < MIN_SIZE or now - st.st_mtime < SETTLE:
                continue

            key = str(path)
            entry = state.get(key)
            if entry and entry.get("id") == identity(st):
                continue

            info = probe(path)
            if info is None:
                state[key] = {"id": identity(st), "status": "unreadable"}
                continue
            if info["codec"] in SKIP_CODECS:
                state[key] = {"id": identity(st), "status": "skip",
                              "codec": info["codec"]}
                continue

            found.append((st.st_size, path, info))

    found.sort(reverse=True, key=lambda t: t[0])
    return found


def encode(path, info):
    """Encode beside the original. Returns the temp path, or None."""
    tmp = path.with_name(path.name + ".transcode.mkv")
    argv = [
        FFMPEG, "-nostdin", "-y", "-hide_banner", "-loglevel", "error",
        "-init_hw_device", f"vaapi=va:{DEVICE}", "-filter_hw_device", "va",
        "-i", str(path),
        # Primary video stream only: a cover-art mjpeg stream would otherwise
        # hit the AV1 encoder.
        "-map", "0:v:0", "-map", "0:a?", "-map", "0:s?", "-map", "0:t?",
        "-map_chapters", "0",
        "-c", "copy",
        # -q:v, not -qp: av1_vaapi silently ignores `qp` (any value gave a
        # byte-identical bitrate); quality goes through global_quality.
        "-c:v", "av1_vaapi", "-vf", "format=nv12,hwupload",
        "-rc_mode", "CQP", "-q:v", QUALITY,
        str(tmp),
    ]
    started = time.time()
    res = run(argv)
    if res.returncode != 0:
        LOGGER.error("%s: encode failed: %s", path.name,
                     res.stderr.strip()[:400])
        tmp.unlink(missing_ok=True)
        return None
    LOGGER.info("%s: encoded in %.0f min", path.name,
                (time.time() - started) / 60)
    return tmp


def acceptable(tmp, info):
    """Refuse to replace anything with an output we cannot vouch for."""
    out = probe(tmp)
    if out is None:
        LOGGER.error("%s: output unreadable", tmp.name)
        return False
    if out["codec"] != "av1":
        LOGGER.error("%s: output is %s, not av1", tmp.name, out["codec"])
        return False
    if info["duration"] and abs(out["duration"] - info["duration"]) > 1.0:
        LOGGER.error("%s: duration %.1fs != source %.1fs",
                     tmp.name, out["duration"], info["duration"])
        return False
    if (out["audio"], out["subs"]) != (info["audio"], info["subs"]):
        LOGGER.error("%s: streams %da/%ds != source %da/%ds", tmp.name,
                     out["audio"], out["subs"], info["audio"], info["subs"])
        return False
    return True


def api(base, key, path, method="GET", body=None):
    req = request.Request(
        f"{base}/api/v3/{path}", method=method,
        headers={"X-Api-Key": key, "Content-Type": "application/json"},
        data=None if body is None else json.dumps(body).encode(),
    )
    with request.urlopen(req, timeout=60) as resp:
        raw = resp.read()
    return json.loads(raw) if raw else None


def api_key(name):
    """The arr's API key, handed over by systemd as a credential."""
    creds = Path(os.environ["CREDENTIALS_DIRECTORY"])
    plain = creds / f"{name}-api-key"
    if plain.exists():
        return plain.read_text().strip()
    return ET.fromstring((creds / f"{name}-config").read_text()).findtext("ApiKey")


def wait_for_command(base, key, command, timeout=180):
    """Block until an arr has finished a command it accepted.

    Rescan commands return once *queued*. With concurrent encodes, a second
    file from the same series would otherwise look up its episode mid-rescan,
    match nothing, and stay monitored — so sonarr re-acquires it.
    """
    if not isinstance(command, dict) or "id" not in command:
        return
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            status = api(base, key, f"command/{command['id']}")
        except (error.URLError, error.HTTPError):
            return
        if (status or {}).get("status") in ("completed", "failed", "aborted"):
            return
        time.sleep(2)
    LOGGER.warning("command %s still running after %ds, not waiting further",
                   command["id"], timeout)


def episode_file(base, key, series_id, path, tries=6, delay=5):
    """The arr's record of this file, retried while a rescan settles.

    Rescans may also be triggered externally (imports, scheduled scans).
    """
    for attempt in range(tries):
        files = api(base, key, f"episodefile?seriesId={series_id}")
        found = next((f for f in files if f.get("path") == str(path)), None)
        if found is not None:
            return found
        if attempt + 1 < tries:
            time.sleep(delay)
    return None


def rename(entry, key, owner_id, file_id):
    """Have the arr rename a file to its naming format, which now says AV1.

    Through the arr, never os.rename: it would lose track of the file. Only
    after the rescan, which is what updates the codec the template reads.
    Returns the new path.
    """
    owner, files = (("movieId", "moviefile") if entry["kind"] == "movie"
                    else ("seriesId", "episodefile"))
    cmd = api(entry["url"], key, "command", "POST",
              {"name": "RenameFiles", owner: owner_id, "files": [file_id]})
    wait_for_command(entry["url"], key, cmd)
    return Path(api(entry["url"], key, f"{files}/{file_id}")["path"])


def notify_arr(path):
    """Unmonitor the item, rescan it, then rename the file. Returns the new
    path, or None if the arr did not rename it.

    Order matters: rescanning while monitored can make the arr treat the new
    file as a downgrade and re-download the original, forever.
    """
    entry = next((a for a in ARRS
                  if str(path).startswith(a["library"] + "/")), None)
    if entry is None:
        return None
    key = api_key(entry["name"])
    if not key:
        LOGGER.warning("%s: no api key, not notifying", entry["name"])
        return None

    try:
        if entry["kind"] == "movie":
            movies = api(entry["url"], key, "movie")
            movie = next((m for m in movies
                          if (m.get("movieFile") or {}).get("path") == str(path)),
                         None)
            if movie is None:
                LOGGER.warning("radarr does not know %s", path)
                return None
            movie["monitored"] = False
            api(entry["url"], key, f"movie/{movie['id']}", "PUT", movie)
            cmd = api(entry["url"], key, "command", "POST",
                      {"name": "RefreshMovie", "movieIds": [movie["id"]]})
            wait_for_command(entry["url"], key, cmd)
            LOGGER.info("radarr: unmonitored and rescanned %s", movie["title"])
            return rename(entry, key, movie["id"], movie["movieFile"]["id"])
        else:
            all_series = api(entry["url"], key, "series")
            series = next((s for s in all_series
                           if str(path).startswith(s["path"] + "/")), None)
            if series is None:
                LOGGER.warning("sonarr does not know %s", path)
                return None
            ef = episode_file(entry["url"], key, series["id"], path)
            episodes = api(entry["url"], key,
                           f"episode?seriesId={series['id']}")
            # The episode, never the series: unmonitoring the series
            # would stop every future episode from being downloaded.
            ids = [e["id"] for e in episodes
                   if ef and e.get("episodeFileId") == ef["id"]]
            if ids:
                api(entry["url"], key, "episode/monitor", "PUT",
                    {"episodeIds": ids, "monitored": False})
            else:
                # Loud: the file is already replaced, and sonarr may read the AV1 copy as a downgrade
                # and re-download the original.
                LOGGER.warning("%s: sonarr has no episode for this file, "
                               "left monitored", path.name)
            cmd = api(entry["url"], key, "command", "POST",
                      {"name": "RescanSeries", "seriesId": series["id"]})
            wait_for_command(entry["url"], key, cmd)
            LOGGER.info("sonarr: unmonitored %d episode(s) of %s",
                        len(ids), series["title"])
            return rename(entry, key, series["id"], ef["id"]) if ef else None
    except (error.URLError, error.HTTPError, ET.ParseError, OSError) as exc:
        LOGGER.warning("%s: could not notify: %s", entry["name"], exc)
        return None


class Budget:
    """Free-space bookkeeping shared by the encode threads.

    Each in-flight encode reserves its full source size even though statvfs
    already reflects bytes written so far — a deliberate double-count, erring
    safe on a pool shared with opencloud and download scratch.
    """

    def __init__(self):
        self.lock = threading.Lock()
        self.reserved = 0
        self.stopped = False

    def claim(self, path, size):
        with self.lock:
            if self.stopped:
                return False
            free = free_bytes(path.parent)
            if free - self.reserved - size < MIN_FREE:
                LOGGER.warning("stopping: %.0f GiB free, need headroom for %s",
                               free / 1024 ** 3, path.name)
                # Sticky: stop the run rather than carry on with small files.
                self.stopped = True
                return False
            self.reserved += size
            return True

    def release(self, size):
        with self.lock:
            self.reserved -= size


def transcode_in_place(path, size, info):
    """Encode, vet, and swap the AV1 copy in if it earns it.

    Returns "done", "no-gain" or "failed"; the original is untouched unless "done".
    """
    tmp = encode(path, info)
    if tmp is None:
        return "failed"
    if not acceptable(tmp, info):
        tmp.unlink(missing_ok=True)
        return "failed"

    new_size = tmp.stat().st_size
    saving = 1 - new_size / size
    if saving < MIN_SAVING:
        tmp.unlink(missing_ok=True)
        LOGGER.info("%s: only %.0f%% smaller, keeping the original",
                    path.name, saving * 100)
        return "no-gain"

    links = path.stat().st_nlink
    if links > 1:
        # Likely a hardlink to seeding torrent data: renaming breaks the
        # link safely, but old blocks stay until the torrent is removed.
        LOGGER.info("%s: had %d links, space returns when the "
                    "torrent goes", path.name, links)

    os.chmod(tmp, 0o664)
    os.replace(tmp, path)
    LOGGER.info("%s: %.1f -> %.1f GiB (%.0f%% smaller)", path.name,
                size / 1024 ** 3, new_size / 1024 ** 3, saving * 100)
    return "done"


def process_one(size, path, info, state, state_lock, arr_lock, budget):
    """Encode one library file and, if it earns it, put it in place.

    Returns True if the verdict counts against MAX_PER_RUN (replaced or
    no-gain); a failed encode doesn't, so a run isn't spent on unopenable files.
    """

    def record(entry):
        with state_lock:
            state[str(path)] = entry
            save_state(state)

    if not budget.claim(path, size):
        return False

    try:
        verdict = transcode_in_place(path, size, info)
        if verdict == "failed":
            record({"id": identity(path.stat()), "status": "failed"})
            return False
        if verdict == "no-gain":
            record({"id": identity(path.stat()), "status": "no-gain",
                    "codec": info["codec"]})
            return True

        record({"id": identity(path.stat()), "status": "done",
                "codec": "av1", "was": info["codec"]})

        if UNMONITOR:
            # Serialised so sonarr never rescans one series twice at once.
            with arr_lock:
                renamed = notify_arr(path)
            if renamed and renamed != path:
                with state_lock:
                    state[str(renamed)] = state.pop(str(path))
                    save_state(state)
                LOGGER.info("%s: renamed to %s", path.name, renamed.name)
        return True
    finally:
        budget.release(size)


def request_import(nzo_id, category, index, path):
    """Queue one finished file for its arr: confined sabnzbd cannot reach it, so the
    transcode-import unit sends it. A symlink, so the request appears atomically.
    """
    (IMPORT_DIR / f"{category}.{nzo_id}.{index:04d}").symlink_to(path)


def wait_for_imports(nzo_id, timeout=3600):
    """Hold the job in post-processing until its files are imported, so the arr's
    own import of the folder never races a file still being moved.
    """
    deadline = time.time() + timeout
    while any(IMPORT_DIR.glob(f"*.{nzo_id}.*")):
        if time.time() > deadline:
            LOGGER.warning("imports still pending after %ds", timeout)
            return
        time.sleep(5)


def run_imports():
    """Hand each queued file to its arr; one that fails is left for the folder import."""
    for link in sorted(IMPORT_DIR.iterdir()):
        try:
            category, download_id, _ = link.name.split(".")
            entry = next(a for a in ARRS if a["name"] == category)
            key = api_key(entry["name"])
            scan = ("DownloadedMoviesScan" if entry["kind"] == "movie"
                    else "DownloadedEpisodesScan")
            cmd = api(entry["url"], key, "command", "POST",
                      {"name": scan, "path": os.readlink(link),
                       "downloadClientId": download_id, "importMode": "Move"})
            wait_for_command(entry["url"], key, cmd, timeout=1800)
            LOGGER.info("%s: import of %s finished", category, Path(os.readlink(link)).name)
        except (ValueError, StopIteration, error.URLError, error.HTTPError,
                ET.ParseError, OSError) as exc:
            LOGGER.warning("%s: import request failed: %s", link.name, exc)
        finally:
            link.unlink(missing_ok=True)
    return 0


def inbox(folder):
    """sabnzbd post-processing: encode a finished download before the arr imports it, so
    the original never lands in the snapshotted library. Skipped files import as they are.
    Each file is imported as soon as it is done, not when the whole pack is.
    """
    if os.environ.get("SAB_PP_STATUS", "0") != "0":
        print("download failed, not encoding")
        return 0
    if not vaapi_works():
        print("no VA-API encoder, imported unencoded")
        return 0

    nzo_id = os.environ.get("SAB_NZO_ID", "")
    category = os.environ.get("SAB_CAT", "")
    per_file = bool(nzo_id) and any(a["name"] == category for a in ARRS)

    found = []
    for path in folder.rglob("*"):
        if path.suffix.lower() not in SUFFIXES or not path.is_file():
            continue
        size = path.stat().st_size
        if size < MIN_SIZE:
            continue
        info = probe(path)
        if info is None or info["codec"] in SKIP_CODECS:
            continue
        found.append((size, path, info))
    # Name order, so a season pack arrives E01 first.
    found.sort(key=lambda t: t[1])

    verdicts = []
    for index, (size, path, info) in enumerate(found):
        if DRY_RUN:
            LOGGER.info("would encode %s (%s, %.1f GiB)",
                        path, info["codec"], size / 1024 ** 3)
            continue
        if free_bytes(folder) - size < MIN_FREE:
            LOGGER.warning("%s: too little free space, imported unencoded",
                           path.name)
            verdicts.append("skipped")
        else:
            verdicts.append(transcode_in_place(path, size, info))
        if per_file:
            request_import(nzo_id, category, index, path)

    if per_file:
        wait_for_imports(nzo_id)

    # sabnzbd shows the last line in its history.
    summary = ", ".join(f"{verdicts.count(v)} {v}"
                        for v in ("done", "no-gain", "failed", "skipped")
                        if v in verdicts)
    print(f"AV1: {summary or 'nothing to encode'}")
    return 0




def main():
    logging.basicConfig(
        level=logging.INFO, stream=sys.stdout,
        format="%(levelname)s %(message)s",
    )

    if sys.argv[1:] == ["--imports"]:
        return run_imports()

    if len(sys.argv) > 1:
        # Never non-zero: with script_can_fail, sabnzbd fails the job and the arr blocklists it.
        try:
            return inbox(Path(sys.argv[1]))
        except Exception:
            LOGGER.exception("inbox encode failed, importing unencoded")
            return 0

    if not vaapi_works():
        # Exit clean: a failing unit makes deploy-rs roll back the deploy.
        # No software fallback: on these Broadwell cores it'd take days.
        return 0

    state = load_state()
    found = candidates(state)
    save_state(state)

    total = sum(size for size, _, _ in found)
    LOGGER.info("%d candidate(s), %.1f GiB", len(found), total / 1024 ** 3)

    if DRY_RUN:
        for size, path, info in found:
            LOGGER.info("would encode %s (%s, %.1f GiB)",
                        path, info["codec"], size / 1024 ** 3)
        LOGGER.info("dry run, nothing changed")
        return 0

    state_lock = threading.Lock()
    arr_lock = threading.Lock()
    budget = Budget()

    # `running` counts toward MAX_PER_RUN so threads can't collectively
    # overshoot it.
    progress = {"done": 0, "running": 0, "lock": threading.Lock()}
    queue = list(found)

    def worker():
        while True:
            with progress["lock"]:
                if budget.stopped or not queue:
                    return
                if progress["done"] + progress["running"] >= MAX_PER_RUN:
                    return
                size, path, info = queue.pop(0)
                progress["running"] += 1

            counted = False
            try:
                counted = process_one(size, path, info, state,
                                      state_lock, arr_lock, budget)
            except Exception:
                # One unhandled failure should cost one file, not the run.
                LOGGER.exception("%s: unhandled error", path.name)
            finally:
                with progress["lock"]:
                    progress["running"] -= 1
                    if counted:
                        progress["done"] += 1

    workers = [threading.Thread(target=worker, name=f"encode-{i}")
               for i in range(max(1, PARALLEL))]
    for t in workers:
        t.start()
    for t in workers:
        t.join()

    LOGGER.info("processed %d file(s) this run", progress["done"])
    return 0


if __name__ == "__main__":
    sys.exit(main())
