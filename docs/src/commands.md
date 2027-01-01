# Commands

```bash
nix fmt                      # treefmt: alejandra + deadnix + shfmt
nix flake check              # everything, incl. deploy-activate (slow: embeds every host's closure)
nixidy switch .#prod         # in the dev shell: render the k8s applications into manifests/prod, then `git add manifests` (see Kubernetes)
nix build .#checks.x86_64-linux.k8s-manifests   # fails when manifests/prod is stale; fetches charts, so local only
nix run .#write-tack [-- <pin|group>]   # render .tack/pins.toml from tack.inputs and update pins (see Pins)
nix run .#secrets -- check --root ~/nix-secrets   # nix-secrets against the key manifest: missing, orphaned, misplaced keys (see Secrets)
nix run .#secrets -- generate [--dry-run]         # create the missing keys the manifest declares (--root defaults to $NIX_SECRETS or ~/nix-secrets)
nix build .#docs             # this book, with the topology diagrams; `mdbook serve docs` in the devshell for a live preview (without them)
nix build .#topology.x86_64-linux.config.output   # the nix-topology diagrams alone (main.svg, network.svg)

nix build .#nixosConfigurations.<host>.config.system.build.toplevel   # build without switching
nh os switch                 # local voyager switch (also: nh os boot / nh os test)
deploy                       # in the dev shell: endeavour + gaia (magic rollback); `deploy .#pioneer` or `.#telstar` for a Pi, `deploy .` for all
nix run .#update-blocklists  # refresh vendored unbound blocklists, then commit
nix run .#vulnix-fleet [-- <host>…]   # CVE scan of each host's runtime closure (see Deployment → Vulnerability scans)
nix run .#tmux              # wrapped programs carry their own config: also .#yazi .#oh-my-posh .#zathura .#foot

sudo nix run nixpkgs#nixos-facter -- -o modules/den/hosts/_facter/<host>.facter.json   # on the host

nix build .#installer-iso    # cosmos installer ISO (see Installing a host)
nix build .#telstar-image    # telstar's disk image for its first boot (see Hosts → telstar)
nix build .#termux-ssh       # panther's Termux SSH bundle (see Networking & SSH → The phone)
nix run .#install-host -- keygen <host> <dir>                                 # new SSH host key + post-quantum sops age key
nix run .#install-host -- install <host> <ip> --host-key <key> --age-key <key> [--copy-persist …]   # nixos-anywhere install
```

## Testing & QA

- No test framework, no coverage expectations. Verification = the change evaluates and builds (`nix build .#nixosConfigurations.<host>...`); `deploy` builds every server before it activates any, but skips `nix flake check`: run that before pushing.
- `nix flake check` covers treefmt, pre-commit hooks, deploy-rs checks (`deploy-activate` is slow; endeavour and gaia only), `check-pins`, `k8s-manifests`, the docs build and the default-shell build.
- CI on the spindle is deliberately fast-feedback: the cheap checks (`treefmt`, `pre-commit`, `check-pins`, `default-shell`, `docs`) through `.tangled/ci.nix` (the secrets stub) with `--option abort-on-warn true`. A first step builds the top-level patched pins (`_patched` minus `_nested`): the docs' topology evaluates every host, and a patched pin's tree (such as jellarr) exists only where tack built it, so the guest has to build it first. `_nested` is skipped because it fetches every pin, the SSH-only nix-secrets included, and ignores the stub. The microVM substitutes only through the spindle's read proxy, whose upstreams are cache.nixos.org and attic (`pipelines.nixCache` in `services/tangled.nix`); a run that wants to build thousands of derivations means an upstream is missing there. Pipeline pages on tangled.org fetch from the spindle in the browser, so `server.corsOrigins` must list `https://tangled.org`.
- Practical smoke checks when debugging publishing/ingress: `curl -I` against the public name (probes DNS → edge TLS → netbird-proxy → app); the Deploy pipeline dashboard's "Running commit" shows which server runs what.

## Proving a refactor is a no-op

`system.configurationRevision` is stamped from the git rev (`core/revision.nix`), so every commit changes every toplevel drvPath. To prove a refactor is a no-op, compare with it pinned:

```bash
nix eval --raw <ref>#nixosConfigurations.<h> --apply 'c: (c.extendModules {modules = [({lib, ...}: {system.configurationRevision = lib.mkForce "pinned";})];}).config.system.build.toplevel.drvPath'
```
