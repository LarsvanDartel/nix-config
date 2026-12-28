# Pins

The inputs are [tack](https://github.com/manic-systems/tack) pins, not flake inputs. `flake.nix` declares no inputs and there is no `flake.lock`. Instead, `default.nix` imports the resolver in `.tack/` and hands its pins to `mkFlake`. `self` is built from the flake's own `sourceInfo`, so `self.rev`/`dirtyRev` still stamp `configurationRevision`.

|file|what|
|---|---|
|`.tack/pins.toml`|generated from the modules' `tack.*` options (`modules/meta/tack.nix`); `checks.check-pins` fails when it drifts from them|
|`.tack/pins.lock.json`|written by `tack update`; the only thing nix reads to fetch|
|`.tack/default.nix`|tack's resolver, owned by tack (treefmt and the comment policy skip `.tack/`)|
|`.tack/patches/<pin>/`|patches applied to a pin's source|
|`.tack/diffs/`|tack's combined diff per patched pin, hash-checked against the lock|

## Declaring a pin

In the module that uses it:

```nix
tack.inputs.jellarr = {
  url = "github:venkyr77/jellarr";
  patches = ["patches/jellarr/authorization-header.patch"];
  group = "services";
};
```

A pin takes any `[inputs.<name>]` key from tack's [pins.toml reference](https://docs.manic.systems/tack/pins-toml.html) unchanged: `type = "fetch"` for a non-flake, `follows`, `exclude_follow`, `tag`, `frozen`, `patches`. `tack.settings` holds the other tables (`[shorturls]`, `[all_follow]`). Then run `nix run .#write-tack -- <name>` and `git add .tack`.

A pin that a flake-level `imports` uses (like `inputs.den.flakeModule`) is forced while `write-tack` itself evaluates. Lock it first, then add the import.

## Updating

`write-tack` renders `pins.toml` from the `tack.*` options, syncs `.tack/default.nix` to its tack's resolver, then runs `tack update` with its arguments. The tack it runs is the locked one: a bump of the `tack` pin reaches the binary and resolver on the next run. Run it from anywhere in the repo.

```bash
nix run .#write-tack                         # every pin except frozen ones
nix run .#write-tack -- <pin|group> ...      # only these; naming a frozen pin moves it and keeps it frozen
nix run .#write-tack -- --exclude <pin|group>
```

In the dev shell, `tack` works on the lock directly:

```bash
tack look [-v] [<pin|group>]   # upstream drift without writing the lock; -v lists the commits
tack undo / tack redo          # step back and forth through lock changes
tack tree                      # the locked pins and their inputs, marking follows
tack dedup                     # duplicate sources in the tree, with all_follow advice
```

### The routine update

`NixpkgsStale` says it is time; [Deployment](deployment.md) has the one-liner.

1. `git pull`, then `nix run .#write-tack`.
2. Build: `nh os switch` on voyager, and `deploy` for the servers (it builds every closure before it activates any). Then `nix run .#vulnix-fleet` reports CVEs that have not been triaged yet ([Deployment](deployment.md#vulnerability-scans)).
3. A failing eval is usually an expiry guard firing (a `lib.warnIf` naming a file, what to check and what to delete; see [Conventions](conventions.md#code)): do what it says. A pin whose own lock breaks under our nixpkgs is fixed upstream if it's ours (launchpad), else opted out of `all_follow`. If the build breaks otherwise: `tack undo` restores the previous lock. Then retry with the culprit held back, `nix run .#write-tack -- --exclude <pin|group>`, or fix it.
4. Commit `.tack` (`chore(pins): update pins`), deploy, push.

### Other changes

|change|do|
|---|---|
|pushed to an own repo (launchpad, modpacks, wallpapers, …)|`nix run .#write-tack -- <pin>`, or `-- own` for all of them|
|new pin|declare it, `nix run .#write-tack -- <name>`, `git add .tack`, then `tack dedup` for new all_follow candidates|
|pin removed|delete its declaration and run `nix run .#write-tack -- <any pin>`: `tack update` drops lock entries for pins that are gone|
|pin option changed (`url`, `follows`, `patches`, …)|`nix run .#write-tack -- <name>`; `check-pins` fails until `pins.toml` is regenerated|
|patch stops applying|`tack update` fails for that pin: refresh the patch in `.tack/patches/<pin>/`, or drop it once upstream has the fix|
|lock lost|`nix run github:manic-systems/tack -- update`, since `write-tack` needs the lock to find tack|

`write-tack` and the dev shell set `TACK_NIX_CONF_TOKENS=1`, so tack uses nix.conf's GitHub `access-tokens`. Without a token, GitHub's 60 API requests an hour run out before one full update. voyager includes its token (`github/token`, a fine-grained token with public read-only access) from `/run/secrets/rendered/nix-access-tokens.conf`. Anywhere else, export `GITHUB_TOKEN`.

### Own repositories' locks

The `flake.lock` inside an own repo sets its dev shell and CI, and for the repos whose CI builds an app image (site, typstnique, undertow, modpacks, tile-traccar) what that image is built from. voyager's `home.lock-update` updates the repos in `cosmos.programs.lock-update.repos` (`hosts/voyager.nix`) every Monday, or at the next login after a missed slot: it clones each one, runs `nix flake update`, runs the repo's `checks` (default `nix flake check`), then commits `chore(deps): update flake.lock` and pushes with voyager's device key. A failing check pushes nothing, so a lock that breaks a build (site's wasm-bindgen-cli drifting from its `Cargo.lock`) stays for you to fix. Both outcomes are desktop notifications. The fleet picks the new commits up with the next `write-tack` (`-- own` for just these). Run it now with `systemctl --user start lock-update`; the log is `journalctl --user -u lock-update`.

## Conventions

- **Groups**: `own` (repos lvdar.nl controls, moved after a push to them), `system`, `desktop`, `services`, `infra` (flake machinery). Every pin sets one.
- **all_follow**: every `nixpkgs` and `home-manager` in the tree follows ours, as do the shared dependencies `tack dedup` reported (flake-parts, rust-overlay, systems, …). Targets without a pin of their own are locked from the newest copy in the tree. So per-pin `follows` only covers other names. Rerun `tack dedup` after adding a pin. An opt-out is `exclude_follow` plus a comment on why: the contest desktop builds genix's team environment on genix's own pins, tangled's spindle microVM image needs tangled's own nixpkgs, and site and typstnique need the wasm-bindgen-cli their Cargo.lock names.
- **Tags**: lanzaboote and omp track their newest `v{version}` release tag, not a branch. tack itself tracks `main`, because releases lag the resolver fixes this tree needs. It also carries a resolver patch, so after changing that patch run `write-tack -- tack` twice: the first run locks it, the second writes the patched `.tack/default.nix`.
- **Own repos** on the knot use the `knot:` shorturl over public HTTPS: keyless CI has no SSH credential.
- **Patches** go in `.tack/patches/<pin>/` and are listed in the pin's `patches`. A pin patch needs no `lib.warnIf` guard because it expires by itself: `tack update` fails once it no longer applies, and drops a pull-request URL patch once it lands. Patches to package sources stay as overlays (`modules/pkgs/`).

## Keyless builds

`--override-input` has nothing to override. `.tangled/ci.nix` evaluates `default.nix` with `tackOverrides.nix-secrets` set to the stub flake instead:

```bash
nix build -f .tangled/ci.nix --option abort-on-warn true checks.x86_64-linux.treefmt
```
