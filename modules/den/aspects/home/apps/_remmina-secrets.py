# _remmina-secrets.py — seeds Remmina service-PC passwords into the keyring.
# argv[1] is a JSON object: service PC → sops password file + profile path.
import json
import pathlib
import sys

import secretstorage

pcs = json.loads(sys.argv[1])

collection = secretstorage.get_default_collection(secretstorage.dbus_init())
if collection is None or collection.is_locked():
    raise SystemExit("default keyring collection missing or locked")
for pc, paths in pcs.items():
    password = pathlib.Path(paths["secret"]).read_bytes().rstrip(b"\n")
    collection.create_item(
        f"Remmina: {pc} - password",
        {
            "xdg:schema": "org.remmina.Password",
            "filename": paths["profile"],
            "key": "password",
        },
        password,
    )
