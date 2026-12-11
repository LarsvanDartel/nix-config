import json
import sys

from mcstatus import JavaServer

try:
    server = JavaServer("127.0.0.1", int(sys.argv[1]), timeout=3)
    status = server.status()
    print(json.dumps({
        "online": status.players.online,
        "max": status.players.max,
        "sample": [p.name for p in (status.players.sample or [])],
    }))
except Exception:
    # A server that is up as a unit but still loading its world refuses
    # the connection, which is a state to report rather than an error.
    print("null")
