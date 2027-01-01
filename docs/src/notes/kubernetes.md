# kubernetes

Why endeavour's app services run on k3s the way they do, and what was looked at and left out. The operating page is [Kubernetes](../kubernetes.md).

## GEWIS/infra

GEWIS keeps NixOS hosts, OpenTofu roots and Flux layers in one repository. Its cluster is Talos, with plain YAML plus HelmRelease, and it syncs in layers, `sealed-secrets → controllers → config → services → apps`, with wait and prune per layer. Hosts use sops; the cluster uses sealed-secrets (sealing key pinned from sops) and OpenBao with External Secrets for generated credentials. Data sits in one shared CNPG cluster with roles provisioned by tofu; a `critical-apps` PriorityClass and ValidatingAdmissionPolicy host limits add policy. Its working rule is to derive every value from one source and to change the docs in the same commit.

Taken here: the layer ordering (as Argo sync waves), the PriorityClass, the one-source discipline. Not taken: the secret tiers. GEWIS needs them because its cluster has no host secret store; here sops-nix already runs on the node, so rendering Secrets from it is less machinery.

## Kubernetes on Nix

- `services.kubernetes` is legacy: certmgr restarts the apiserver (nixpkgs #434442). NixOS with `services.k3s` is the norm.
- Bootstrapping k3s with `services.k3s.manifests`/`autoDeployCharts` and sops-nix templates for secrets is the documented pattern, used by rorosen/k3s-nix (by an author of the module) and by a Talos→NixOS migration write-up (geoffdavis.com).
- Manifest generators: nixidy (typed, Argo-coupled, Helm, templates, typed CRDs at eval time with `fromChartCRDModule`), kubenix (work in progress), easykubenix (new).
- Prior art: sini/nix-config (den + k3s + nixidy in one repository), kid/home-ops (kanidm + Envoy Gateway + nixidy), arnarg/cluster (a k8s-only repository), leierx/homelab, and truxnell, who went back to NixOS + podman.
- One repository: the fleet shares host facts, kanidm-provision and netbird-service quirks, and has one operator. Rendered manifests live in `manifests/prod/` (nixidy's monorepo strategy), so `git diff` shows exactly what Argo will apply.

## Better than one-for-one

|area|one-for-one port|chosen|why|
|---|---|---|---|
|auth gates|oauth2-proxy + nginx `auth_request` per app (also kanidm's k8s example, on the archived ingress-nginx)|native OIDC in apps; an Envoy `SecurityPolicy` OIDC for microbin; the NetBird gate for apps without users|no proxy pods, cookie secrets or nginx snippets|
|exposure|a NodePort per app|one Envoy NodePort routed by Host; NodePorts only for L4 and host helpers|a new or test hostname is a route, not a port|
|secrets|sealed-secrets / External Secrets|sops-nix templates → `services.k3s.manifests`|one secret store, no sealing tooling; the same value kanidm reads|
|database credentials|hand-made roles|a CNPG `Cluster` per app with `bootstrap.initdb`; CNPG generates `<cluster>-app`|nothing to generate or copy|
|download VPN|VPN-Confinement netns + AppArmor allowances|gluetun as a native sidecar|a self-contained pod|
|minecraft-control|port the systemctl/FIFO UI|mc-router scaling 0↔1|players start the server by joining|
|minecraft backup|restic stops the server nightly|mc-backup sidecar (rcon `save-off`, tar)|no downtime|
|modpack install|nix-minecraft store links|itzg installs the packwiz pack from packs.lvdar.nl|the server installs exactly what is served|
|flaresolverr|loopback sidecar|ClusterIP Service|shared, never exposed outside the cluster|
|arr API keys|copied out of `config.xml` by a script|Servarr env `<APP>__AUTH__APIKEY` from sops|one source for radarr/sonarr, lingarr and transcode|
|jellyfin proxy trust|host oneshot rewriting KnownProxies on each proxy restart|trust the pod CIDR|Envoy is the hop|
|metrics/logs|host tails `/var/log/pods`|Alloy DaemonSet with k8s labels, ServiceMonitors, remote-write to the host|labels; the charts' monitors work|

Rejected after checking:

- **NetBird k8s operator** (v0.9 beta): no auth settings or pass-host-header, and HTTPRoutes never get status.
- **Kaniop**: cannot manage an external kanidm.
- **OpenCloud's official chart**: archived.
- **LibreChat's chart**: depends on the broken Bitnami MongoDB.
- **FerretDB**: no transactions.
- **VolSync**: no snapshots on local volumes.
- **ZIMs as image volumes**: stored twice.
- **Renovate**: no knot support.
- **Moving firefly**: the importer patch and a remote-user guard bug.

## Envoy Gateway

It is the one entry inside k3s. It passes TLS through by SNI to each app: public names from gaia on `endeavour:8121`, mesh-only ones from mesh devices on :443. netbird-proxy only forwards raw TCP and UDP.

1. New and test hostnames need no ports or firewall changes.
2. It routes TLS by SNI without opening it, so every app keeps its own key.
3. It is GA and Gateway-API-native, replacing both the archived ingress-nginx and k3s's Traefik.

Group gating stays in kanidm: without the client's scope map, kanidm issues no token.

## Why kanidm stays on NixOS

- It could run in k3s: Kaniop deploys a `Kanidm` CR. But Kaniop is pre-1.0, has needed breaking migrations, has lagged kanidm releases, and cannot adopt the existing instance.
- It would invert dependencies. kanidm is the IdP for NetBird's control plane, netbird-proxy's gates, `kanidm-unixd` logins on endeavour (remote and contest desktop) and every app. A broken cluster would lock out the tools needed to repair it.
- Provisioning already works from den aspects (`kanidm-provision`); Kaniop would duplicate it as CRs.

## Projects noted, not adopted

|tech|note|
|---|---|
|k3s native nix-snapshotter|a future path for nixpkgs-built images|
|Gateway API TCPRoute/UDPRoute|L4 stays on NodePorts|
|OpenEBS zfs-localpv|static PVs on existing paths are simpler|
|External Secrets generators|only if app-internal secrets should be generated in-cluster later|
|KubeVirt, Kata/gVisor, Kyverno, Spegel, VictoriaMetrics|not needed on one node|

## Pod network

Cilium replaced flannel for its network policies (per namespace, with an audit mode) and for Hubble, which shows who talks to whom. Around it:

- **kube-proxy stays.** `kubeProxyReplacement`, `bpf.masquerade`, the host firewall and WireGuard each handle packets in BPF programs on the node's interfaces. kube-proxy replacement would then take a NodePort packet before NetBird's forward filter sees it, and the mesh ACL would no longer decide who reaches which NodePort.
- **`devices` names `eno1`.** Without it Cilium detects its interfaces itself and also attaches a program to `wt0`, even with kube-proxy kept. `bpftool net show dev wt0` must list no program.
- **k3s installs it, not Argo CD.** Argo's own pods need a pod network first. The install job runs on the host network (`bootstrap`). For the same reason the chart's ServiceMonitors stay off: their CRD comes from Argo.
- **Dual-stack, Services single-stack.** Pods have an IPv4 and a private IPv6 address (`podPrefix6`), masqueraded on `eno1`. Services stay IPv4, so Envoy, the sidecars' trusted ranges and the NodePorts do not change. Most programs still choose IPv4 from a private IPv6 address (RFC 6724); IPv6 serves destinations that have nothing else. `internet` leaves out the apps' own addresses, which live on endeavour: a pod would reach every port there. The public policies cannot name the home's prefix, so a firewall rule in `services/k3s.nix` keeps pods out of it.
- **Changing the pod or Service ranges of a live cluster**: k3s adds a second family to the Service range by itself, but a node keeps its pod range for life. After the deploy, `k3s kubectl delete node endeavour` and a restart of k3s register it again; every pod is then recreated.
- **Multus without its DaemonSet.** Its binary and the CNI plugins come from nixpkgs, linked into `/opt/cni/bin`. With flannel off, k3s leaves containerd's CNI paths at their defaults, `/etc/cni/net.d` and `/opt/cni/bin`.
- **unbound answers from the address it was asked on** (`interface-automatic`). Pods query the node's LAN address, but the route back to a pod prefers `cilium_host`'s address, and a resolver drops an answer from an address it did not ask.

## Platform choices

- **GPU**: squat's generic-device-plugin through its upstream chart, which pins the DaemonSet to `kube-system`. Upstream tags images by commit only, so the tag is a commit. The render node is offered by its PCI path and mounted at `/dev/dri/renderD128` in the pod, so probe order on the host never matters.
- **Sync waves**: `10` the prometheus-operator CRDs (every chart with a ServiceMonitor or PodMonitor needs them), `20` controllers, `30` config, `40` shared services, `50` apps. Every Application syncs server-side (client-side apply's last-applied annotation overflows on the Gateway API and CNPG CRDs) and retries five times with backoff, so a resource whose CRD lands in the same wave converges.
- **Charts' monitors**: nixidy renders charts offline, so `.Capabilities` has no `monitoring.coreos.com/v1`; `helm.extraOpts` passes it as `--api-versions`. The argo-cd chart is installed by k3s before those CRDs exist, so its ServiceMonitor is a separate object in `k8s.monitoring`.
- **Images that need a writable directory owned by their own user** (librechat's `uploads` and `images`) get it as a static volume of its own, owned by the app's host uid, as upstream's compose file mounts them.
- **pds** reads secrets only from its environment, so `pds/env` is split into one sops key per variable (`pds/{jwt-secret,admin-password,plc-rotation-key}`). A pds test instance keeps `PDS_HOSTNAME=pds.lvdar.nl`, its DID's domain, and must never be written to: it holds the same rotation key and would fork the repository. The image has no `pdsadmin` (upstream's is a host script fetching subcommands at run time); administration is the `com.atproto.admin.*` XRPC with `admin` and `pds/admin-password` as basic auth, e.g. `curl -u admin:… -X POST -H 'Content-Type: application/json' -d '{"useCount":1}' https://pds.lvdar.nl/xrpc/com.atproto.server.createInviteCode`.
- **Static volumes**: a PV's `local.path` and a PVC's `volumeName` are immutable, and the test-to-live switch changes the path. Both carry a hash of the path in their name, so the switch creates new ones and Argo prunes the old pair; the data stays (`Retain`).
- **Database dumps** all land in `/persist/var/backup/cnpg/<app>.dump`: one directory exists before any app does, and a local PV needs its path to exist. The dump job runs as root in its user namespace to write the root-only directory.
- **Mesh traffic to NodePorts**: NetBird marks a packet its ACL allows with `0x1bd20` in prerouting and its forward filter drops anything from `wt0` without exactly that mark. kube-router's network policy rules clear bit `0x10000` and set `0x20000`, and kube-proxy's masquerade sets `0x4000`, so a NodePort reached over the mesh needs k3s's network policy controller off (`--disable-network-policy`) and `externalTrafficPolicy: Local`. The mesh ACL then still decides who reaches which NodePort.
- **AppArmor**: k3s's containerd loads `cri-containerd.apparmor.d` itself, so core's `aa-remove-unknown` keeps it, as it keeps podman's `containers-default-*`. apparmor.d's `containerd` profile was already disabled on endeavour; `containerd-shim-runc-v2` is in no coverage list.

## Custom code

The migration deletes:

- **minecraft-control**: ~680 lines (module, web UI, `players.py`, webhook and path-unit scripts).
- **arr VPN and download clients**: VPN-Confinement netns (~200), `arr/_lib.nix` (~117), and the hand-rolled sabnzbd, transmission, seerr, bazarr, lingarr and prowlarr units (~850).
- **Local packages**: `modules/pkgs/lingarr.nix` with `_lingarr/deps.json`, and `modules/pkgs/suwayomi-server.nix`.
- **Glue scripts**: taskchampion's client-id wrapper, librechat's mongodb-ce binary override, jellyfin's `preStart` (KnownProxies rewrite, Google Cast receiver seeding), microbin's singleton oauth2-proxy and nginx allow-list, opencloud's config-seed unit, and transcode's sabnzbd hook.
- **netbird client**: the `proxyAllow` option and its `nginx-allow.conf` writer, whose only user was minecraft-control.

What remains, and why nothing replaces it yet:

|piece|lines|why it stays|replace when|
|---|---|---|---|
|`netbird/_reconcile.sh` + `_api.sh` + desired-state JSON|~385|the official `netbirdio/netbird` OpenTofu provider (v0.0.x) covers groups, policies, account settings, nameservers and reverse-proxy services, but its `access_restrictions` has no `crowdsec_mode`, which `netbird/default.nix` sets|the provider gains `crowdsec_mode`; then terranix + an OpenTofu unit on gaia replace the script|
|`_firefly-classify.py`|780|no Firefly III categoriser does the reimbursement matching and CSV review (closest: FireflyIII-AI-Categorizer, categories only)|—|
|`_transcode.py`|622|in-place AV1 on the host GPU with arr unmonitor and free-space guards; Tdarr is closed-source freemium and only refreshes the arr apps|—|
|`_holiday-calendar.py`, `_birthday-calendar.py`|535|Stalwart has no ICS subscriptions or birthday calendar (requested on its forum); vdirsyncer cannot merge feeds or derive carnival|Stalwart ships ICS subscriptions|
|`services/_stalwart/`|~1040|vendored nixpkgs PR #552103, still open; guarded by `lib.warnIf`|the PR merges|
|`deploy-drift`|98|push deploys; comin would mean pull mode|—|
|`install-host.sh`, `fleet-dns`, `coding-agents` wrapper|—|bespoke, and outside this migration|—|

## Stayed on NixOS

An app stays on NixOS when its upstream image or chart cannot express something it relies on; no patches, overlays or glue scripts make it fit. Planned to stay from the start: kanidm, firefly and everything host-bound ([Kubernetes](../kubernetes.md#what-stays-on-nixos)). Apps that were meant to move and stayed are listed here with the reason.

- **kavita**: its proxy trust cannot be expressed. Kavita reads only `config/appsettings.json` (it clears every other configuration source, environment included), and its forwarded-headers trust is `KnownProxies` there, exact IP addresses with no CIDR. Envoy's pod address changes, so `X-Forwarded-Proto` would be ignored and the OIDC redirect would go out as `http://`, which kanidm rejects. Fixing it means writing `appsettings.json` from an init container or pinning a pod address, both workarounds.

## TLS ends in the app

gaia is a rented server, and it decrypted all web traffic, kanidm logins included. It now reads only the hostname of the passed-through names.

- kanidm behind gaia's nginx did not achieve that: gaia opened its TLS too and re-encrypted it.
- Each app has its own key, never the `*.lvdar.nl` wildcard: the wildcard's key in every pod would let one hacked app pose as all others, and browsers would reuse connections across apps.
- The limit: gaia still carries the traffic and holds a Cloudflare token, so a compromised gaia could get its own certificate and impersonate a site. That would show in public certificate logs.
- Mesh-only, because only the operator uses them: Argo CD, Grafana, Firefly, Paperless, Taskwarrior sync and the apps that had the NetBird gate. The others stay public: they are shared, their phone apps connect from any network, or services call them. Vaultwarden too, as a password may be needed to get NetBird itself working.
- NetBird's access rules work per port and every mesh-only app shares :443, hence a login in front of the ones that have none.
- gaia's firewall bouncer is what keeps banned addresses out of passed-through names. The login page's brute force protection is kanidm's own: gaia no longer sees those requests.
