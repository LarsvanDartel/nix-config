# Deployment

The servers are deployed by hand from voyager with deploy-rs. Pushing to `main` deploys only endeavour's cluster workloads: Argo CD syncs `manifests/prod` from `main` within minutes ([Kubernetes](kubernetes.md)); hosts, including k3s and the Secrets it applies, still change only with `deploy`. A bare `deploy` covers the servers whose `deployByDefault` fact is true (endeavour, gaia); pioneer is deployed on its own, because copying a closure to its SD card takes far longer than everything else.

```bash
git pull                             # main is what the fleet should run
nix run .#write-tack && git commit -qm "chore(pins): update pins" .tack && deploy && git push
deploy .#pioneer                     # one host, from a clean tree; `deploy .` for every server
```

Commit before deploying: a host records the revision it was built from, and a dirty tree records `<parent>-dirty`, which never matches `main` and keeps `DeployBehind` firing until the next clean deploy.

- `deploy` is deploy-rs from the `deploy-rs` pin, not `nix run github:serokell/deploy-rs`: the nodes' `activate` is built from the same input, and a CLI of another version may not match it. It passes `--skip-checks`: deploy-rs's pre-deploy `nix flake check` evaluated every host and rebuilt every check, so run that yourself before a push. An eval warning still stops the deploy, since deploy-rs evaluates under the flake's abort-on-warn. It builds every closure on voyager (offloaded to endeavour, see below) except endeavour's own, which endeavour builds in place (`remoteBuild`) instead of copying it to voyager and back; gaia fetches what it can from attic (`--substitute-on-destination`, deploy-rs's default). It then activates the hosts one at a time. A host that does not confirm within the timeout rolls back, and so do the hosts that already succeeded in the same run.
- On a terminal, `deploy` pipes its nix output through rom: the wrapper forwards `--log-format internal-json` to deploy-rs's eval, check and build calls (the same `--` extras you pass yourself, plus it), which rom's pipe mode draws; the final `nix copy` to the target runs in plain format and passes through as text. Redirect or pipe `deploy`'s stderr and it runs plain deploy-rs instead. rom mode propagates deploy-rs's exit status, not rom's.
- **Magic rollback rolls back on any failed activation.** A oneshot that fails during `switch-to-configuration` undoes the whole deploy: keep units that cannot succeed yet out of `multi-user.target` (see the comments in `services/netbird/default.nix` and `services/ntfy.nix`).
- The deploy goes over SSH to `deployAddress:2222` as root, with voyager's device key (or the YubiKey break-glass). gaia's address is `mail.lvdar.nl`, not the mesh name, so a broken mesh or netbird-proxy can still be fixed from voyager. Nothing on the fleet pulls or holds a credential for another host.
- **Being behind is an alert, not a deploy.** Each server's node-exporter reports the revision it was built from (`nixos_configuration_info`) and its nixpkgs commit time; endeavour's `services.deploy-drift` reports the head of `main` from the knot's repository on disk (`nix_config_main_info`). Prometheus sends two fleet-wide alerts to ntfy, repeating every 12 h until resolved:
  - `DeployBehind`: a default-deployed server has run something other than `main` for an hour, either pushed but not deployed, or deployed from an unpushed or dirty tree. pioneer is left out: it trails `main` after every push.
  - `NixpkgsStale`: a server's nixpkgs is more than a week old, so it is time for the update line above. This one covers pioneer too, and is its reminder to run `deploy .#pioneer`.
- **The knot runs on endeavour** (knot2, `services.tangled`; a repo `did:plc:abcdef…` lives at `/tank/knot/repos/plc/ab/cdef…`) and is published through gaia. Deploys do not depend on it; pulls and pushes do. If pushes are refused, check the pusher's `org.tangled.key.sshKey` record on their PDS (knot2 caches keys for an hour). knot2 serves git and XRPC but no repository pages: its only HTML is `/`, the static `services/_tangled/homepage.html`, which links to tangled.org and the blog post about the setup.
- **Cluster drift is an alert too**: `ArgoAppOutOfSync` (an application differs from `main` for an hour) and `ArgoAppUnhealthy` (unhealthy for 30 minutes), with `KubePodNotReady`, `KubeContainerRestarting` and `KubeMetricsAbsent` beside them. A change touching both sides (a new app with a Secret) converges once both the push and the deploy happened, in either order.
- voyager switches itself with `nh os switch`; it is not a deploy-rs node.
- **The blog bypasses all of this**: `k8s.site` polls its own content repository every 60 s and recompiles when it moves, so publishing a post is a push, not a deploy (it is live within a minute). Only the site's *code* arrives through the flake input.

## Vulnerability scans

`nix run .#vulnix-fleet [-- <host>…]` (`modules/meta/vulnix.nix`) checks every host, or only the hosts you name, against the NVD with [vulnix](https://github.com/nix-community/vulnix). Run it on voyager after a pin update. It builds each host's toplevel, the same closure `deploy` builds, and scans its runtime closure. Exit 0 means nothing new was found, 2 means there are findings that are not whitelisted, and 3 means a build or scan failed. vulnix crashing (an NVD fetch answering 503) or rejecting the whitelist counts as a failed scan, not as a clean or a dirty one.

- **Only where the flake is evaluated.** vulnix reads each store path's `.drv`, and deploy-rs copies outputs only, so a scan on a deployed host finds nothing. Paths without a local `.drv` (fetched sources, some fixed-output paths) are skipped silently.
- The NVD copy lives in `~/.cache/vulnix` (about 200 MB, persisted on voyager). The first fetch takes a few minutes; later runs fetch only what changed.
- **Matching is by name and version, never vendor**, so expect false positives: a product of another project with the same name matches (Jenkins' `git` plugin, MediaWiki's `cargo`), and so does a derivation whose name splits into a bogus version (`dbus-1`, `polkit-1.pam`). After the whitelist, voyager reports about 55 packages and 1000 CVEs, three quarters of them ffmpeg. A CVE is not reported when a patch whose filename names it is applied (`CVE-2024-1234.patch`); vulnix-fleet patches vulnix to also read `patches` from `__structuredAttrs` derivations, which stock 1.12.5 ignores.
- **Most real findings are older nixpkgs**: pins opted out of `all_follow` ([pins](pins.md#conventions)) bring their own, so tangled's spindle image and knot, the site and the contest desktop's genix environment carry older glibc, openssl or unbound than the hosts. Those are fixed upstream in the pin, not with a whitelist entry; own repos get theirs from `lock-update` ([pins](pins.md#own-repositories-locks)).
- **Triage** goes into `modules/meta/_vulnix-whitelist.toml` ([syntax](https://github.com/nix-community/vulnix/blob/master/doc/vulnix-whitelist.5.md)). Prefer a package name without a version, plus the exact `cve` list, so a version bump does not bring the entry back and a new CVE still does. Pin the version (`["perl-5.42.3"]`) only when an older copy elsewhere in the fleet is really affected by the same CVE. Give an accepted risk an `until` date, and a pending upstream fix its `issue_url`. Do not whitelist a whole package without a `cve` list.

```toml
["libfoo"]
cve = ["CVE-2026-12345"]
until = "2027-03-01"
issue_url = "https://github.com/NixOS/nixpkgs/issues/<n>"
comment = "the NVD range covers the packaged version, which already carries the fix"
```

## Remote builds

endeavour is voyager's nix remote builder (`services.remote-builder` on endeavour, `services.remote-builder.client` on voyager), and the fleet's only aarch64 emulator.

- **What is offloaded:** every build. A client has `max-jobs = 0`, so it builds nothing itself. Activation must not build either: home-manager runs with `useUserPackages`, so a switch that drops Wi-Fi (a NetworkManager restart) can't strand it; endeavour takes up to 8 jobs at once (`maxJobs = 8`), and is the only host that can run `aarch64-linux` builds (binfmt QEMU). Outputs are copied back and voyager's attic watch-store pushes them.
- **Transport:** `ssh-ng://nix-ssh@endeavour.nb.lvdar.nl`, port 2222, over the mesh's IPv6 first. The client authenticates with its own SSH host key (root-only, persisted, no extra secret); endeavour's host key is pinned by core.ssh. endeavour authorizes each client's key with `from="<client mesh IPs>"` as defence in depth. The `nix-ssh` user is a trusted user there, so a client is root-equivalent on endeavour's daemon.
- **Who is a client:** any host including `.client`. It emits its `meshAddress`, `meshAddress6` and `sshHostKey` facts on the `nix-builder-client` quirk, which endeavour collects; nothing names the client. All three must be set (asserted).
- **Off the mesh, or endeavour down:** the connection times out after 5 s and builds fail. Build locally for that run with `--max-jobs auto` (`nh os switch -- --max-jobs auto`); aarch64 builds still need endeavour.
- **telstar**: `deploy .#telstar`, from the home LAN only, since it is not in the mesh. Its aarch64 closure is built on endeavour too.
- **pioneer**: `deploy .#pioneer` builds its aarch64 closure on endeavour and pushes it to the Pi. Its 16G card is tight; `nix-collect-garbage` there if a copy runs out of space.
- Checks on voyager: `cat /etc/nix/machines`, and `sudo nix store info --store 'ssh-ng://nix-ssh@endeavour.nb.lvdar.nl?ssh-key=/persist/etc/ssh/ssh_host_ed25519_key'` (the key must be named: it lives only in `/etc/nix/machines`, and without it root's ssh offers its own keys and is refused).
