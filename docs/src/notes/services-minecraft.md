# services.minecraft

Source: `modules/den/aspects/services/minecraft.nix`.

## Data directory

The worlds live on the array (`/tank/minecraft`, its own ZFS dataset), not the system SSD: the realistic losses (a creeper in spawn, a bad WorldEdit, a whitelisted griefer) are undone by `zfs rollback` to an hourly snapshot, which btrfs on the SSD has no equivalent for. The working set is a few loaded region files behind the ARC, so the array's latency barely matters.

Never add it to `cosmos.system.impermanence.persist`: `/tank` is outside the persist layer, and an entry bind-mounts `/persist` over the pool and silently moves the worlds back onto the SSD. Upstream creates the `minecraft` user with `createHome`, so a missing dataset would otherwise yield worlds on the wiped root; `AssertPathIsMountPoint` fails the unit instead.

## Deferred restarts

`deferRestart` sets `restartIfChanged = false`, so a deploy writes the new unit while players stay connected; most of `server.properties` is read only at startup anyway, and the next restart is usually the nightly restic quiesce. Upstream's `enableReload` is not the tool for this: its reload runs ExecStopPost and ExecStartPre, deleting and recreating the managed files (the mods symlink included) under a live JVM. Left on, every later edit to the server silently does not take effect.

## Modpacks

Packs come from the packwiz `modpacks` input: every file is fetched against the hash in its `.pw.toml` at build time, and packs.lvdar.nl serves players the same revision. `mods/` is a read-only store symlink so mods cannot drift on the host; every other top-level entry goes through upstream's writable `files`, because mods rewrite their configs at startup and crash on a read-only one.
