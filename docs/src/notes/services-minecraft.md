# k8s.minecraft

Source: `modules/den/aspects/k8s/minecraft.nix`. The Create server runs in k3s from itzg's `minecraft` chart, behind itzg's `mc-router` chart (namespace `minecraft`, both in one Argo application).

## Start on connect

mc-router is the only thing that listens on 25565 (NodePort, `externalTrafficPolicy: Local`). It reads the handshake's hostname, matches the Service annotation `mc-router.itzg.me/externalServerName: create.lvdar.nl` and proxies to the server's Service. The server is a StatefulSet at 0 replicas while nobody is on: a join scales it to 1, and 10 idle minutes (`autoScale.down.after`) scale it back to 0. Argo ignores `.spec.replicas` of the StatefulSet, or its self-heal would undo the router.

A modded start (loader install, ~150 mods, world load) takes minutes and the Java client gives up after 30 seconds. mc-router therefore kicks the first join with a message and keeps the server starting; the player rejoins when it is up. The server list shows an "asleep" line while it is at 0.

Voice chat (UDP 24454) is a NodePort straight to the server pod, with no router: it has endpoints only while the game server runs, which a player's game join has already ensured.

## Console and logs

```sh
k3s kubectl -n minecraft exec -it sts/create-minecraft -c create-minecraft -- rcon-cli
k3s kubectl -n minecraft logs sts/create-minecraft -c create-minecraft
k3s kubectl -n minecraft scale sts/create-minecraft --replicas=1   # start by hand; 0 stops it
```

Scaling by hand is overridden by mc-router's idle timer once nobody is connected. Whitelist and the rest of `server.properties` come from the chart's values in the aspect (the `WHITELIST` entries are UUIDs; the UUID is the identity, the name a mutable label). Changing them restarts the server on the next start; there is no deferred-restart switch any more, because an idle server is already stopped.

## Data directory

The worlds live on the array (`/tank/minecraft/create`, in the `tank/minecraft` dataset), not the system SSD: the realistic losses (a creeper in spawn, a bad WorldEdit, a whitelisted griefer) are undone by `zfs rollback` to an hourly snapshot, which btrfs on the SSD has no equivalent for. A static local PV mounts the directory at `/data`, so sanoid's snapshots are unchanged. The pod runs as uid 961 / gid 960, the `minecraft` user and group that the host still declares (pinned) so the files keep their owner.

Never add the directory to `cosmos.system.impermanence.persist`: `/tank` is outside the persist layer, and an entry bind-mounts `/persist` over the pool and silently moves the worlds back onto the SSD. k3s requires the `/tank/minecraft` mount (`RequiresMountsFor`), so a missing dataset cannot send the worlds to the wiped root.

## Backups

The chart's mc-backup sidecar tars `/data` (jars, caches and logs excluded) into `/tank/minecraft/backups`, the one path restic copies. It pauses saves over rcon (`save-off`, `save-all`), so the server never stops for it. It backs up two minutes after a start, every 24 hours while running, and once more on termination (`backupOnTerminate`: without it a session shorter than the interval would leave no backup). Tarballs older than seven days are pruned. The rcon password is the sops key `keys/minecraft/rcon-password`, shared by the server and the sidecar through the Secret `minecraft-rcon`.

Restore: stop the server (`scale --replicas=0`; mc-router would start it on a join, so do it with the gateway's port blocked or while nobody joins), extract the tarball over `/tank/minecraft/create`, scale back to 1. Old `hardcore` and `smp` directories next to `create` are no longer in restic; they are in the dataset snapshots.

## Modpack

The server installs the packwiz pack itself: `PACKWIZ_URL` is `https://packs.lvdar.nl/create/pack.toml`, the same revision `services.minecraft.packs` serves to players (the `modpacks` input). Every file is fetched against the hash in its `.pw.toml`. The loader is pinned with `NEOFORGE_VERSION`, hand-synced with `[versions]` in the pack's `pack.toml`; bump both together (the pack's `minecraft` version is the chart's `minecraftServer.version`). The Java image tag must match the Minecraft version (`-java21` for 1.21.1).
