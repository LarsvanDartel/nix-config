# k8s-sops-secret — renders one SopsSecret: substitutes nix-secrets placeholders and encrypts the templates for the cluster.
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

import yaml

PLACEHOLDER = re.compile(r"<<sops:([^:>]+):([^>]+)>>")


def fail(msg):
    print(f"k8s-sops-secret: {msg}", file=sys.stderr)
    sys.exit(1)


def decrypt_json(path):
    out = subprocess.run(
        ["sops", "decrypt", "--output-type", "json", path],
        check=True,
        stdout=subprocess.PIPE,
        text=True,
    ).stdout
    return json.loads(out)


def reusable(target, doc, recipients):
    """Returns the existing encrypted file when it already holds doc for the same recipients."""
    try:
        out = subprocess.run(
            ["sops", "decrypt", "--input-type", "yaml", "--output-type", "json", target],
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        ).stdout
    except subprocess.CalledProcessError:
        return None
    # `sops decrypt` strips the metadata, so the recipients come from the encrypted file itself.
    with open(target) as f:
        text = f.read()
    meta = yaml.safe_load(text).get("sops")
    if meta is None or json.loads(out) != doc:
        return None
    if sorted(a["recipient"] for a in meta.get("age", [])) != sorted(recipients):
        return None
    return text


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", required=True, help="nix-secrets checkout")
    p.add_argument("--recipients", required=True, help="comma-separated age recipients")
    args = p.parse_args()
    recipients = [r for r in args.recipients.split(",") if r]

    doc = yaml.safe_load(sys.stdin)
    templates = doc.get("spec", {}).get("secretTemplates")
    if not templates:
        fail("input has no spec.secretTemplates")

    cache = {}

    def lookup(file, key):
        if file not in cache:
            cache[file] = decrypt_json(os.path.join(args.root, file))
        node = cache[file]
        for part in key.split("/"):
            if not isinstance(node, dict) or part not in node:
                fail(f"{file}: {key} missing; run nix run .#secrets -- generate")
            node = node[part]
        if not isinstance(node, str):
            fail(f"{file}: {key} is not a string")
        return node

    def substitute(value):
        return PLACEHOLDER.sub(lambda m: lookup(m.group(1), m.group(2)), value)

    for t in templates:
        for field in ("stringData", "data"):
            for k, v in (t.get(field) or {}).items():
                if isinstance(v, str):
                    t[field][k] = substitute(v)

    target = os.environ.get("TARGET_PATH")
    if target and os.path.exists(target):
        reused = reusable(target, doc, recipients)
        if reused is not None:
            sys.stdout.write(reused)
            return

    fd, tmp = tempfile.mkstemp(dir="/dev/shm", suffix=".yaml")
    try:
        with os.fdopen(fd, "w") as f:
            yaml.safe_dump(doc, f, sort_keys=False)
        subprocess.run(
            [
                "sops", "encrypt",
                "--age", ",".join(recipients),
                "--encrypted-suffix", "Templates",
                "--input-type", "yaml",
                "--output-type", "yaml",
                tmp,
            ],
            check=True,
            stdout=sys.stdout,
        )
    finally:
        os.unlink(tmp)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.exit(e.returncode or 1)
