# display-layouts — lists, saves, applies, renames and deletes shikane display layouts, from the launcher or a shell.
import argparse
import json
import os
import re
import subprocess
import sys
import tomllib
from collections import Counter
from pathlib import Path

import tomli_w

SHIKANECTL = "@shikanectl@"
NOTIFY_SEND = "@notifySend@"
SYSTEMCTL = "@systemctl@"
LID_GUARD = "@lidGuard@"
REPO = Path("@repo@")

STATE = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
SAVED = STATE / "shikane/profiles"
SAVE_ENTRY = "Save current layout…\tName and store the current arrangement"


class Fail(Exception):
    pass


def run(*argv):
    return subprocess.run(argv, check=True, capture_output=True, text=True).stdout


def notify(summary, body):
    print(f"{summary}: {body}", file=sys.stderr)
    subprocess.run([NOTIFY_SEND, "-a", "Display layouts", summary, body], check=False)


def slug(name):
    return re.sub(r"[^A-Za-z0-9._-]", "_", name)


def saved():
    files = sorted(SAVED.glob("*.toml"), key=lambda f: f.stat().st_mtime, reverse=True)
    return [(f, p) for f in files for p in tomllib.loads(f.read_text())["profile"]]


def repo():
    return json.loads(REPO.read_text())


def searches(output):
    s = output["search"]
    return [s] if isinstance(s, str) else s


def displays(profile):
    return sorted(tuple(sorted(searches(o))) for o in profile["output"])


def describe(profile):
    names = []
    for o in profile["output"]:
        attrs = dict(s.split("=", 1) for s in searches(o) if s[1:2] == "=")
        name = " ".join(filter(None, [attrs.get("v"), attrs.get("m")]))
        names.append((name or ", ".join(searches(o))) + ("" if o["enable"] else " (off)"))
    return ", ".join(n if c == 1 else f"{n} ×{c}" for n, c in Counter(names).items())


def current():
    return tomllib.loads(run(SHIKANECTL, "export", "current"))["profile"][0]


def saved_file(name):
    for f, p in saved():
        if p["name"] == name:
            return f
    raise Fail(f"No saved layout named {name}")


def reload():
    run(SYSTEMCTL, "--user", "reload", "shikane.service")


def assemble():
    profiles = [p for _, p in saved()] + repo()
    for p in profiles:
        p["exec"] = [*p.get("exec", []), LID_GUARD]
    out = Path(os.environ["XDG_RUNTIME_DIR"]) / "shikane/config.toml"
    out.parent.mkdir(exist_ok=True)
    tmp = out.with_suffix(".tmp")
    tmp.write_text(tomli_w.dumps({"profile": profiles}))
    tmp.replace(out)


def save(name):
    name = name or describe(current())
    SAVED.mkdir(parents=True, exist_ok=True)
    text = run(SHIKANECTL, "export", name)
    path = SAVED / f"{slug(name)}.toml"
    tmp = path.with_suffix(".tmp")
    tmp.write_text(text)
    tmp.replace(path)
    reload()
    notify("Display layout saved", name)


def apply(name):
    candidates = [p for _, p in saved()] + repo()
    candidates = [p for p in candidates if p["name"] == name]
    if not candidates:
        raise Fail(f"No layout named {name}")
    if displays(current()) not in map(displays, candidates):
        raise Fail(f"{name} doesn't match the connected displays")
    # shikanectl exits 0 on errors, and a failed switch leaves the daemon restricted to that name.
    r = subprocess.run([SHIKANECTL, "switch", name], capture_output=True, text=True)
    if r.returncode or "ERROR" in r.stderr:
        reload()
        raise Fail(r.stderr.strip() or f"Could not apply {name}")
    notify("Display layout applied", name)


def rename(old, new):
    path = saved_file(old)
    target = SAVED / f"{slug(new)}.toml"
    if target != path and target.exists():
        raise Fail(f"A saved layout already uses {target.name}")
    data = tomllib.loads(path.read_text())
    for p in data["profile"]:
        if p["name"] == old:
            p["name"] = new
    st = path.stat()
    target.write_text(tomli_w.dumps(data))
    os.utime(target, (st.st_atime, st.st_mtime))
    if target != path:
        path.unlink()
    reload()
    notify("Display layout renamed", f"{old} → {new}")


def delete(name):
    saved_file(name).unlink()
    reload()
    notify("Display layout deleted", name)


def entries():
    here = displays(current())
    rows = [("saved", p) for _, p in saved()] + [("repo", p) for p in repo()]
    rows.sort(key=lambda r: displays(r[1]) != here)
    for source, p in rows:
        mark = "● " if displays(p) == here else ""
        yield source, p["name"], f"{mark}{p['name']}\t{source} · {describe(p)}"


def dmenu(prompt, lines=()):
    stdin = "".join(f"{line}\n" for line in lines)
    r = subprocess.run(["noctalia", "dmenu", "-p", prompt], input=stdin, capture_output=True, text=True)
    choice = r.stdout.strip()
    return choice if r.returncode == 0 and choice else None


def menu():
    rows = {line: (source, name) for source, name, line in entries()}
    choice = dmenu("Display layouts", [SAVE_ENTRY, *rows])
    if choice == SAVE_ENTRY:
        if name := dmenu("Name for the current layout"):
            save(name)
        return
    if choice not in rows:
        return
    source, name = rows[choice]
    if source == "repo":
        apply(name)
        return
    action = dmenu(name, ["Apply", "Rename…", "Delete"])
    if action == "Apply":
        apply(name)
    elif action == "Rename…":
        if new := dmenu(f"Rename {name} to"):
            rename(name, new)
    elif action == "Delete":
        delete(name)


def main():
    parser = argparse.ArgumentParser(prog="display-layouts")
    sub = parser.add_subparsers(dest="command")
    sub.add_parser("menu", help="pick an action in the noctalia launcher (default)")
    sub.add_parser("list", help="print every layout: name, source, displays")
    sub.add_parser("assemble", help="write shikane's runtime config")
    sub.add_parser("save", help="save the current arrangement").add_argument("name", nargs="?")
    sub.add_parser("apply", help="apply a layout matching the connected displays").add_argument("name")
    rn = sub.add_parser("rename", help="rename a saved layout")
    rn.add_argument("old")
    rn.add_argument("new")
    sub.add_parser("delete", help="delete a saved layout").add_argument("name")
    args = parser.parse_args()

    try:
        match args.command:
            case None | "menu":
                menu()
            case "list":
                for _, _, line in entries():
                    print(line)
            case "assemble":
                assemble()
            case "save":
                save(args.name)
            case "apply":
                apply(args.name)
            case "rename":
                rename(args.old, args.new)
            case "delete":
                delete(args.name)
    except (Fail, subprocess.CalledProcessError) as e:
        detail = e.stderr.strip() if isinstance(e, subprocess.CalledProcessError) else str(e)
        notify("Display layouts", detail or str(e))
        sys.exit(1)


main()
