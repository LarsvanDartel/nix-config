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

```bash
nix run .#write-tack                  # render pins.toml, then update every pin except frozen ones
nix run .#write-tack -- <pin|group>   # one pin or group; naming a frozen pin moves and refreezes it
tack look [<pin|group>]               # in the dev shell: upstream drift, without writing the lock
tack undo                             # roll back the last update (tack redo reapplies it)
tack dedup                            # duplicate sources across the tree, with all_follow advice
```

`write-tack` runs the `tack` binary from the `tack` pin. If the lock is lost, bootstrap with `nix run github:manic-systems/tack -- update`.

tack asks the GitHub API about every `github:` pin. Unauthenticated, that is 60 requests an hour, which is less than one full update. Export `GITHUB_TOKEN` (a token with no scopes is enough), or set `TACK_NIX_CONF_TOKENS=1` to reuse nix.conf's `access-tokens`.

## Conventions

- **Groups**: `own` (repos lvdar.nl controls, moved after a push to them), `system`, `desktop`, `services`, `infra` (flake machinery). Every pin sets one.
- **all_follow**: every `nixpkgs` and `home-manager` in the tree follows ours, as do the shared dependencies `tack dedup` reported (flake-parts, rust-overlay, systems, …). Targets without a pin of their own are locked from the newest copy in the tree. So per-pin `follows` only covers other names. Rerun `tack dedup` after adding a pin. An opt-out is `exclude_follow` plus a comment on why: genix boots its contest system on its own pins, omp would be a ~45 min rebuild on any change, tangled's spindle microVM image needs tangled's own nixpkgs, and site and typstnique need the wasm-bindgen-cli their Cargo.lock names.
- **Tags**: lanzaboote and omp track their newest `v{version}` release tag, not a branch. omp is also `frozen`, so only `write-tack -- omp` moves it. tack itself tracks `main`, because releases lag the resolver fixes this tree needs.
- **Own repos** on the knot use the `knot:` shorturl over public HTTPS: keyless CI has no SSH credential.
- **Patches** go in `.tack/patches/<pin>/` and are listed in the pin's `patches`. A pin patch needs no `lib.warnIf` guard because it expires by itself: `tack update` fails once it no longer applies, and drops a pull-request URL patch once it lands. Patches to package sources stay as overlays (`modules/pkgs/`).

## Keyless builds

`--override-input` has nothing to override. `.tangled/ci.nix` evaluates `default.nix` with `tackOverrides.nix-secrets` set to the stub flake instead:

```bash
nix build -f .tangled/ci.nix --option abort-on-warn true checks.x86_64-linux.treefmt
```
