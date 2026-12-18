#!/usr/bin/env python3
# 20-remote-user — trusts REMOTE_USER on DOMjudge's web UI firewall.
import yaml

path = "/opt/domjudge/domserver/webapp/config/packages/security.yaml"
with open(path) as f:
    security = yaml.safe_load(f)
# Safe only because the oauth2-proxy sidecar's Service is the only routed way in and sets the header.
security["security"]["firewalls"]["main"]["remote_user"] = {"provider": "domjudge_db_provider"}
# Firewalls match in order: sorting keys would put main (^/) before metrics.
with open(path, "w") as f:
    yaml.safe_dump(security, f, sort_keys=False)
