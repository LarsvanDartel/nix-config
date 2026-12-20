# _secrets — generate missing sops keys from the manifest, or check nix-secrets against it.
import argparse
import base64
import getpass
import json
import os
import secrets
import shutil
import string
import subprocess
import sys
import tempfile
from graphlib import CycleError, TopologicalSorter

import yaml

ALNUM = string.ascii_letters + string.digits


def die(msg, code=1):
    print(msg, file=sys.stderr)
    sys.exit(code)


def run(cmd, **kwargs):
    r = subprocess.run(cmd, capture_output=True, text=True, **kwargs)
    if r.returncode != 0:
        die(f"{cmd[0]} {cmd[1]} failed: {r.stderr.strip()}")
    return r.stdout


def load_yaml(path):
    with open(path) as f:
        return yaml.safe_load(f) or {}


def leaves(data):
    """Slash-joined paths of the non-dict values; key names are plaintext in sops YAML, so no decryption."""
    out = set()

    def walk(node, prefix):
        if isinstance(node, dict):
            for k, v in node.items():
                walk(v, f"{prefix}/{k}" if prefix else str(k))
        else:
            out.add(prefix)

    walk({k: v for k, v in data.items() if k != "sops"}, "")
    return out


def json_path(key):
    return "".join(f'["{p}"]' for p in key.split("/"))


def load_manifest(path):
    with open(path) as f:
        return json.load(f)


def manifest_by_file(manifest):
    out = {}
    for e in manifest:
        out.setdefault(e["file"], []).append(e)
    return out


def sops_files(root):
    """Encrypted yaml files under hosts/ and users/, relative to root."""
    found = []
    for sub in ("hosts", "users"):
        for dirpath, _, files in os.walk(os.path.join(root, sub)):
            for fn in files:
                path = os.path.join(dirpath, fn)
                if fn.endswith(".yaml") and "sops" in load_yaml(path):
                    found.append(os.path.relpath(path, root))
    return sorted(found)


def orphans(root, manifest):
    expected = {f: {e["key"] for e in es} for f, es in manifest_by_file(manifest).items()}
    out = []
    for f in sops_files(root):
        present = leaves(load_yaml(os.path.join(root, f)))
        out += [(f, k) for k in sorted(present - expected.get(f, set()))]
    return out


def misplaced(entry):
    file, key, hosts = entry["file"], entry["key"], entry["hosts"]
    parts = file.split("/")
    if len(parts) != 3 or parts[0] != "hosts":
        return None
    host = parts[1]
    if host == "common":
        if len(hosts) < 2:
            return f"misplaced {file}: {key} (used only by {hosts[0]}; move it to hosts/{hosts[0]}/secrets.yaml)"
    elif hosts != [host]:
        return f"misplaced {file}: {key} (used by {', '.join(hosts)})"
    return None


def cmd_check(root, manifest):
    issues = []
    for file, entries in sorted(manifest_by_file(manifest).items()):
        path = os.path.join(root, file)
        present = leaves(load_yaml(path)) if os.path.exists(path) else set()
        for e in sorted(entries, key=lambda e: e["key"]):
            if e["key"] not in present:
                issues.append(f"missing {file}: {e['key']} (used by {', '.join(e['hosts'])})")
            m = misplaced(e)
            if m:
                issues.append(m)
    issues += [f"orphan {f}: {k}" for f, k in orphans(root, manifest)]
    for issue in issues:
        print(issue)
    if issues:
        sys.exit(1)
    print("secrets: ok")


def sops_extract(path, key):
    return run(["sops", "decrypt", "--extract", json_path(key), path])


def run_script(key, spec, path):
    base = "/dev/shm" if os.path.isdir("/dev/shm") else None
    deps = tempfile.mkdtemp(prefix="secrets-deps.", dir=base)
    try:
        for dep in spec["dependencies"]:
            with open(os.path.join(deps, dep.replace("/", "__")), "w") as f:
                f.write(sops_extract(path, dep))
        r = subprocess.run(
            ["bash", "-euo", "pipefail", "-c", spec["script"]],
            env={**os.environ, "deps": deps},
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
        )
        if r.returncode != 0:
            die(f"script for {key} failed: {r.stderr.strip()}")
        return r.stdout
    finally:
        shutil.rmtree(deps, ignore_errors=True)


def prompt_value(file, key, spec):
    if not sys.stdin.isatty():
        die(f"prompt needs a terminal: {key}")
    description = spec.get("description") if spec else ""
    answer = getpass.getpass(f"{file}: {key}{' — ' + description if description else ''}: ")
    if answer.startswith("@file:"):
        with open(answer[len("@file:") :]) as f:
            answer = f.read()
    if answer == "":
        die(f"empty answer for {key}")
    return answer


def produce(key, file, spec, path):
    rule = spec["rule"] if spec else "prompt"
    n = spec["length"] if spec else 32
    if rule == "alnum":
        return "".join(secrets.choice(ALNUM) for _ in range(n))
    if rule == "hex":
        return secrets.token_hex(n)
    if rule == "base64":
        return base64.b64encode(secrets.token_bytes(n)).decode()
    if rule == "script":
        return run_script(key, spec, path)
    return prompt_value(file, key, spec)


def cmd_generate(root, dry_run, manifest):
    if not os.path.exists(os.path.join(root, ".sops.yaml")):
        die(f"not a nix-secrets clone: {root}", 2)
    status = 0
    generated = False
    for file, entries in sorted(manifest_by_file(manifest).items()):
        path = os.path.join(root, file)
        if not os.path.exists(path):
            print(f"missing file {file}: create it with sops first")
            status = 1
            continue
        present = leaves(load_yaml(path))
        missing = {e["key"]: e for e in entries if e["key"] not in present}
        graph = {
            k: [d for d in ((e["generate"] or {}).get("dependencies", [])) if d in missing]
            for k, e in missing.items()
        }
        try:
            order = list(TopologicalSorter(graph).static_order())
        except CycleError as err:
            die(f"secrets: {file}: dependency cycle: {err.args[1]}")
        for key in order:
            spec = missing[key]["generate"]
            rule = spec["rule"] if spec else "prompt"
            if dry_run:
                print(f"would generate {file}: {key} ({rule})")
                continue
            value = produce(key, file, spec, path)
            if value.endswith("\n"):
                value = value[:-1]
            run(["sops", "set", path, json_path(key), json.dumps(value)])
            print(f"generated {file}: {key} ({rule})")
            generated = True
    for f, k in orphans(root, manifest):
        print(f"orphan {f}: {k} — remove with: sops unset {os.path.join(root, f)} '{json_path(k)}'")
    if generated:
        print(f'next: git -C {root} commit -am "generate missing sops keys" && git -C {root} push && nix run .#write-tack -- nix-secrets')
    return status


def main():
    p = argparse.ArgumentParser(prog="secrets", description="Check nix-secrets against the key manifest, or generate its missing keys.")
    p.add_argument("--manifest", required=True, help="the key manifest (secrets-manifest.json)")
    sub = p.add_subparsers(dest="command", required=True)
    chk = sub.add_parser("check", help="report missing, orphaned and misplaced keys")
    chk.add_argument("--root", required=True)
    gen = sub.add_parser("generate", help="create the keys the manifest declares but the sops files lack")
    gen.add_argument("--root", default=os.environ.get("NIX_SECRETS") or os.path.expanduser("~/nix-secrets"))
    gen.add_argument("--dry-run", action="store_true")
    args = p.parse_args()
    manifest = load_manifest(args.manifest)
    if args.command == "check":
        cmd_check(args.root, manifest)
    else:
        sys.exit(cmd_generate(args.root, args.dry_run, manifest))


if __name__ == "__main__":
    main()
