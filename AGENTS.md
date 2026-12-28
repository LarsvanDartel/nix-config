# Repository Guidelines

lvdar's NixOS fleet config for five hosts (`voyager`, `endeavour`, `gaia`, `pioneer`, `telstar`), built on the dendritic pattern (`flake-parts` + `import-tree ./modules`). Hosts are assembled from composable aspects via [den](https://github.com/denful/den).

## Docs

The handbook is the mdBook in `docs/` (`nix build .#docs`). Read the relevant page before changing an area.

|page|topics|
|---|---|
|[`introduction.md`](docs/src/introduction.md)|what the repo is, where to start|
|[`hosts.md`](docs/src/hosts.md)|the five hosts and their roles, the topology diagrams, host facts, facter/disko/impermanence|
|[`architecture.md`](docs/src/architecture.md)|evaluation flow, den composition model, key directories, `_`-prefixed files, cross-host data (facts, quirks, literals)|
|[`pins.md`](docs/src/pins.md)|tack pins instead of flake inputs, `tack.inputs`, `write-tack`, groups, all_follow, tags, patches, keyless builds|
|[`deployment.md`](docs/src/deployment.md)|manual deploy-rs from voyager, DeployBehind/NixpkgsStale alerts, vulnix CVE scans and the whitelist, knot, the blog bypass|
|[`networking.md`](docs/src/networking.md)|NetBird mesh, publishing and gating services, `localVhosts`, `edgeTerminated`, SSH|
|[`kubernetes.md`](docs/src/kubernetes.md)|endeavour's k3s: nixidy, `manifests/prod` and `nixidy switch .#prod`, Argo CD, Envoy Gateway and the auth matrix, `cosmos.k8s.secrets`, sync waves, adding an app (test and live merges), what stays on NixOS|
|[`secrets.md`](docs/src/secrets.md)|sops-nix, adding a secret, the nix-secrets stub|
|[`apparmor.md`](docs/src/apparmor.md)|AppArmor with apparmor.d, complain/enforce state, per-host coverage lists, hand-written service profiles, log review, disabling a profile|
|[`conventions.md`](docs/src/conventions.md)|comment policy, code conventions, aspect and option shapes, priority discipline, wrapped programs, nvim/launchpad, tooling, important files|
|[`theming.md`](docs/src/theming.md)|the theme and its light/dark modes, the `theme` command, what switches live, adding a themed program|
|[`commands.md`](docs/src/commands.md)|development commands, testing & QA, the configurationRevision pinning trick|
|[`install.md`](docs/src/install.md)|installing a host|
|[`restore.md`](docs/src/restore.md)|restoring a host from backup|
|[`notes/`](docs/src/notes.md)|per-file rationale moved out of comments|

## Keeping docs in sync

- A change to anything a page describes updates that page in the same commit. This covers hosts and their roles, aspects that publish or gate services, deployment/CI flow, networking/SSH trust, secrets layout, install/restore steps, commands, and conventions.
- Adding or removing a host, flake app/package, or published service updates `hosts.md`, `commands.md`, or `networking.md` respectively.
- A new page needs a `SUMMARY.md` entry; `nix build .#checks.x86_64-linux.docs` must pass. CI runs it.
- This file keeps only agent rules and links. Explanations belong in `docs/`.

## Hard rules

- Inputs are tack pins: declare `tack.inputs.<name>` in the module that uses it, run `nix run .#write-tack -- <name>`, `git add .tack`; never edit `.tack/pins.toml` by hand ([pins](docs/src/pins.md)).
- k8s apps are den aspects in `modules/den/aspects/k8s/`; after changing one run `nixidy switch .#prod` in the dev shell and `git add manifests`; never edit `manifests/` by hand ([kubernetes](docs/src/kubernetes.md#changing-the-cluster)).
- `git add` new files before building ([conventions](docs/src/conventions.md#tooling)).
- `abort-on-warn`: any eval warning fails the build ([conventions](docs/src/conventions.md#tooling)).
- Keyless builds use `nix build -f .tangled/ci.nix --option abort-on-warn true <attr>` ([pins](docs/src/pins.md#keyless-builds)).
- `# deadnix: skip` on the line above den-dispatched lambda args such as `{host, ...}:` ([conventions](docs/src/conventions.md#tooling)).
- Never `mkForce` at the top level of an aspect body with facter; wrap it in an inner `imports` ([conventions](docs/src/conventions.md#code)).
- Never read config in a host aspect's top level ([conventions](docs/src/conventions.md#code)).
- Never `hasAspect` in an `includes` list ([conventions](docs/src/conventions.md#code)).
- `homeManager` on a host-scope aspect is dropped; use `provides.to-users` ([architecture](docs/src/architecture.md#composition-model)).
- Every file opens with one `# <name> — <what it is>` line; other comments are at most two lines and only stop a mistake; longer rationale goes to `docs/src/notes/` ([conventions](docs/src/conventions.md#comments)).
- Temporary fixes carry a `lib.warnIf` guard on the condition that obsoletes them ([conventions](docs/src/conventions.md#code)).
- Pangolin is decommissioned; do not reintroduce it ([hosts](docs/src/hosts.md)).
- Verification = `nix build .#nixosConfigurations.<host>.config.system.build.toplevel` ([commands](docs/src/commands.md#testing--qa)).
- `_`-prefixed files are not auto-imported ([architecture](docs/src/architecture.md#_-prefixed-files)).
- Commit messages are one short, clear conventional-commit line, lowercase, with no body and no names of people or user accounts ([conventions](docs/src/conventions.md#code)).
- Commit finished changes at the end of a session; do not leave verified work uncommitted.
