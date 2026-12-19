# _tile-traccar — forwards Tile tracker fixes to Traccar's OsmAnd decoder; the client UUID persists so Tile sees no new sign-ins.
"""Forward Tile tracker locations to Traccar's OsmAnd endpoint."""

import asyncio
import json
import logging
import os
import sys
import time
import uuid as uuidlib
from datetime import timezone
from pathlib import Path
from urllib.parse import urlencode

from aiohttp import ClientError, ClientSession
from pytile.api import async_login
from pytile.errors import InvalidAuthError

EMAIL = os.environ["TILE_EMAIL"]
# The Secret is a mounted file, not an environment variable that /proc would expose.
PASSWORD = Path(os.environ["TILE_PASSWORD_FILE"]).read_text().strip()
ENDPOINT = os.environ["TRACCAR_ENDPOINT"]
INTERVAL = float(os.environ["POLL_INTERVAL"])
DISCOVERY_INTERVAL = float(os.environ["DISCOVERY_INTERVAL"])
IGNORED = set(json.loads(os.environ["IGNORED_TILES"]))
MAX_AGE = float(os.environ["MAX_AGE"])
CLIENT_UUID_FILE = Path(os.environ["CLIENT_UUID_FILE"])

logging.basicConfig(format="%(message)s", level=logging.INFO, stream=sys.stdout)
LOGGER = logging.getLogger("tile-traccar")


def client_uuid() -> str:
    """Return this machine's Tile client id, minting one on first run.

    Tile treats an unknown client id as a new device signing in — mail to
    the account holder each time — so it has to outlive the process.
    """
    try:
        return CLIENT_UUID_FILE.read_text().strip()
    except FileNotFoundError:
        value = str(uuidlib.uuid4())
        CLIENT_UUID_FILE.write_text(value)
        return value


async def report(session: ClientSession, tile) -> None:
    """POST one Tile's last known fix to Traccar."""
    # pytile returns a naive UTC datetime; Traccar gets epoch seconds.
    timestamp = tile.last_timestamp.replace(tzinfo=timezone.utc)
    params = {
        "id": tile.uuid,
        "lat": tile.latitude,
        "lon": tile.longitude,
        "timestamp": int(timestamp.timestamp()),
    }
    if tile.altitude is not None:
        params["altitude"] = tile.altitude
    if tile.accuracy is not None:
        params["accuracy"] = tile.accuracy

    async with session.post(f"{ENDPOINT}/?{urlencode(params)}") as resp:
        if resp.status != 200:
            # Traccar answers 400 for an id without a device until one is created with the tag's uuid
            # as its identifier; say so, with the uuid.
            LOGGER.warning(
                "Traccar refused %s (%s) with HTTP %s: %s",
                tile.name,
                tile.uuid,
                resp.status,
                (await resp.text()).strip(),
            )
        else:
            LOGGER.info(
                "%s (%s) at %s, %s", tile.name, tile.uuid, tile.latitude, tile.longitude
            )


async def main() -> None:
    async with ClientSession() as session:
        api = await async_login(EMAIL, PASSWORD, session, client_uuid=client_uuid())
        LOGGER.info("Authenticated to Tile; polling every %ss", INTERVAL)

        tiles: dict = {}
        # Force discovery on the first pass.
        since_discovery = DISCOVERY_INTERVAL
        # uuid -> the timestamp last forwarded, so a fix is written once.
        reported: dict[str, int] = {}
        # uuid -> whether it was last seen as stale, to say so once.
        stale: dict[str, bool] = {}

        while True:
            if since_discovery >= DISCOVERY_INTERVAL:
                tiles = await api.async_get_tiles()
                since_discovery = 0.0
                LOGGER.debug("Discovered %d tile(s)", len(tiles))
            else:
                # One request per tag, no account enumeration; the discovery pass picks up new tags.
                await asyncio.gather(
                    *(tile.async_update() for tile in tiles.values()),
                    return_exceptions=True,
                )

            for uuid, tile in tiles.items():
                if uuid in IGNORED or tile.last_timestamp is None:
                    continue
                if tile.latitude is None or tile.longitude is None:
                    continue
                stamp = int(tile.last_timestamp.replace(tzinfo=timezone.utc).timestamp())

                # A tag's fix stands until a phone with the Tile app passes again; past MAX_AGE it is no longer
                # evidence of where the tag is, so stop restating it (Traccar keeps showing the last one).
                age = time.time() - stamp
                if MAX_AGE and age > MAX_AGE:
                    if not stale.get(uuid):
                        LOGGER.info(
                            "%s (%s) last seen %.0f min ago; holding off",
                            tile.name,
                            tile.uuid,
                            age / 60,
                        )
                        stale[uuid] = True
                    continue
                if stale.pop(uuid, False):
                    LOGGER.info("%s (%s) is being seen again", tile.name, tile.uuid)

                if reported.get(uuid) == stamp:
                    continue
                try:
                    await report(session, tile)
                except ClientError as err:
                    LOGGER.warning("Could not reach Traccar: %s", err)
                    continue
                reported[uuid] = stamp

            await asyncio.sleep(INTERVAL)
            since_discovery += INTERVAL


try:
    asyncio.run(main())
except InvalidAuthError:
    # Nothing a retry fixes, so fail loudly rather than spin.
    LOGGER.error("Tile rejected the account in TILE_EMAIL")
    sys.exit(1)
