# Kubernetes

endeavour runs a single-node k3s for its app workloads; everything host-bound stays on NixOS, and gaia and pioneer are plain NixOS. The apps are den aspects next to the host aspects, rendered by [nixidy](https://github.com/arnarg/nixidy) into `manifests/prod/` and synced from `main` by Argo CD. Why it is built this way, and what was rejected: [notes](notes/kubernetes.md).

```mermaid
flowchart LR
  inet((internet)) --> sni[gaia nginx<br/>reads the hostname only]
  sni -- "TLS passthrough: endeavour:8121" --> envoy[Envoy Gateway 'edge']
  dev((mesh device)) -- "TLS, mesh :443" --> envoy
  gaia -- "L4" --> np[mesh NodePorts]
  envoy --> pods[app pods, a namespace per app]
  np --> pods
  hosth[host helpers: timers, transcode] -- "helper NodePorts / files" --> pods
  pods -- static local PVs --> host[(existing /persist/var/lib/*, /tank/*)]
  pods --> pg[(a CNPG Cluster per app<br/>local-path /tank/k8s)]
  sops[nix-secrets] -- "SopsSecret, decrypted by the operator" --> secrets[Secrets]
  main[knot: main, manifests/prod] -- pull --> argo[Argo CD] --> pods
  alloy[Alloy DaemonSet] -- remote-write / push --> hostobs[(host Prometheus + Loki)]
```

## Pieces

|where|what|
|---|---|
|`services/k3s.nix`|k3s itself, the `cosmos.k8s.*` options, Argo CD (a k3s auto-deploy chart) with its kanidm login and route, the kanidm login to the API server (client `kubernetes`), the root Application `apps`, the `cosmos.k8s.secrets` (SopsSecret rendering) and `cosmos.k8s.isolation` ([Network isolation](#network-isolation)) options, and the image registry's mirror and seed unit (`cosmos.k8s.images`)|
|`k8s/cilium.nix`|the pod network: Cilium (a k3s auto-deploy chart), the Multus CNI config that calls it, Hubble|
|`k8s/registry.nix`|zot, the OCI registry for config-built images and the apps' CI pushes ([Images](#images-built-from-the-flake)), public at `registry.lvdar.nl`; nothing is anonymous. Its web UI and search sign in with the htpasswd accounts or through kanidm (client `registry`, group `registry-users`; `lvdar` reads via the `reader` policy); the session cookie keys are the `session-keys.json` secret key|
|`k8s/*.nix`|one aspect per application set: the platform (`envoy-gateway`, `cnpg`, `gpu`, `monitoring`, `cluster-config`) and, later, each app. Each sets `cosmos.k8s.applications.<name>` to a nixidy application module|
|`k8s/_nixidy/`|the nixidy environment: target (`target.nix`), chart pins (`charts.nix`), typed CRDs, the `webApp` template (`web-app.nix`), a pod's own LAN address (`lan-interface.nix`), the network policies (`isolation.nix`), node facts (`node.nix`)|
|`k8s/cert-manager.nix`|certificates for the apps that end their own TLS ([TLS in the app](#tls-in-the-app))|
|`k8s/_edge.nix`|the gateway port and the `tls-passthrough`, mesh-DNS, gate-pod and `kanidm-provision` shapes of k8s apps|
|`modules/meta/nixidy.nix`|`nixidyEnvs.x86_64-linux.prod`, the `nixidy` CLI in the dev shell, `checks.k8s-manifests`|
|`manifests/prod/`|the rendered manifests Argo applies; generated, never edited|

## Changing the cluster

1. Edit the k8s aspect (or `_nixidy/`).
2. In the dev shell: `nixidy switch .#prod`, then `git add manifests`. `git diff manifests` is exactly what Argo will apply.
3. Build endeavour (and gaia when a published or mesh-only name changed), commit, then push `main`: Argo syncs within minutes. A host-side change (a NixOS unit, a Secret, a quirk) still needs `deploy`.

`nix build .#checks.x86_64-linux.k8s-manifests` fails when `manifests/prod` is stale. It needs network access to fetch the charts, so it runs locally, not in CI.

**Images and charts** are upstream with explicit version tags, bumped by hand like other literals, next to the routine `write-tack` update. Own apps are the exception: they are built from the flake or by their own repository's CI, see [Images built from the flake](#images-built-from-the-flake). A chart bump means a new `version` and `chartHash` in `_nixidy/charts.nix` (build once with the old hash; nix prints the new one). Upstream images are outside vulnix.

## Design

- **HTTP**: every app ends its own TLS ([TLS in the app](#tls-in-the-app)). Gateway `edge` (namespace `envoy-gateway-system`) only passes connections through by SNI: listener `tls` (NodePort 8121) from gaia, listener `mesh` (endeavour's :443) from mesh devices. Envoy's Service uses `externalTrafficPolicy: Local`, set through the `EnvoyProxy` resource.
- **NodePorts** bind only to mesh and LAN addresses (`nodeport-addresses=100.64.0.0/10,192.168.2.0/24`), range `1024-32767`, always set explicitly. They carry L4 (minecraft) and host helpers on an app's old port. A NodePort shadows a host listener on the same port on those addresses: the registry is on 5500 because kavita holds 5000. One reached over the mesh must be `externalTrafficPolicy: Local`, and k3s runs without its network policy controller (Cilium enforces policies instead): NetBird's forward filter drops a mesh packet whose ACL mark kube-proxy or kube-router changed ([notes](notes/kubernetes.md#platform-choices)).
- **Pod network**: Cilium, with kube-proxy kept ([why](notes/kubernetes.md#pod-network)). containerd reads `/etc/cni/net.d/00-multus.conf`: Multus calls Cilium for every pod and adds further interfaces only where a pod's annotation asks for them. Policies are enforced: a violation is dropped and logged with the verdict `DROPPED`. Hubble records the flows. `hubble.lvdar.nl` (mesh-only) draws them per namespace, the Grafana dashboard "Cluster network" counts them by verdict, and on the command line: `kubectl -n kube-system port-forward svc/hubble-relay 4245:80`, then `hubble observe` in the dev shell. Dropped flows are also in `/run/cilium/hubble/events*.log` on endeavour, in RAM.
- **Client IP**: gaia sends a PROXY header on 8121, which is why the LAN cannot reach it; mesh devices connect to :443 without one. Apps trust `10.42.0.0/16`, where their sidecar or gate pod is.
- **State stays in place**: static `local` PVs (storageClass `static`, `Retain`, node affinity `endeavour`) on the existing paths, so restic and sanoid are unchanged. Media and download paths are mounted at the same path in the container, because the arr apps and download clients store absolute paths. CNPG uses k3s's local-path provisioner under `/tank/k8s`.
- **Host helpers** of an app stay in its k8s aspect's `nixos` block and reach the app through a helper NodePort on its old port, or through its files.
- **Namespaces**: one per app, labelled `pod-security.kubernetes.io/enforce: baseline`; `privileged` only where a pod needs host access (`monitoring` for Alloy's hostPath; `downloads` for gluetun's tun device; later `opencloud`). The device plugin runs in `kube-system`.
- **Pods** run with `hostUsers: false` except GPU pods and the few that need host privileges.
- **Media app settings**: `k8s/configarr.nix` holds the settings of Sonarr, Radarr, Lidarr, Prowlarr and Seerr (TRaSH profiles, custom formats, download clients, indexers, naming) for [Configarr](https://configarr.de), and Bazarr's for [aldoborrero/configarr](https://github.com/aldoborrero/configarr). Two hourly CronJobs in namespace `configarr` apply them and delete unmanaged custom formats, quality profiles, download clients and Prowlarr resources, so a change made in an app's UI is reverted within the hour. `dryRun = true` makes both report without writing; run one by hand with `k3s kubectl -n configarr create job <name> --from=cronjob/configarr` (or `cronjob/bazarr`). Per-series data such as a series' quality profile is not covered.
- **Torrents-only trial**: until 2027-01-31 the delay profiles in `k8s/configarr.nix` and the Lidarr rescue job refuse usenet, and Knaben, Nyaa and The Pirate Bay are also read over RSS. SABnzbd, its secrets and the NZBgeek indexer stay as the way back. Home Assistant sends a reminder on 24 and 30 January (`usenet-trial-reminder.yaml`).
- **DNS**: pods resolve through CoreDNS, which forwards to unbound on the node's LAN address (`192.168.2.101`, reserved in the KPN Box). The exception is the `downloads` pod, whose lookups go to its gluetun sidecar and through the tunnel.
- **Soulseek**: `slskd` is a third client in the `downloads` pod, and `k8s/soularr.nix` (namespace `soularr`) searches it every ten minutes for releases Lidarr is missing (FLAC or MP3 320), moves them to `/tank/media/soulseek/downloads` and has Lidarr import them. slskd shares nothing and has no inbound port (the VPN forwards one, which transmission holds), so peers without an open port are unreachable and some refuse a user who shares nothing. Neither has a web route; the account is created by slskd's first login, from the sops keys `slskd/soulseek-*`.
- **Lidarr rescue**: Lidarr rejects release names that spell a title differently from MusicBrainz (`Voulez-Vous` for `Voulez‐vous`, `Divide` for `÷`). The nightly `lidarr-rescue` CronJob (`k8s/_soularr/rescue.py`, namespace `soularr`) grabs those for albums without files, manually imports downloads Lidarr blocked although every file maps to a track, and blocklists torrents with no progress after a day. A title release names never spell goes into its `ALIASES`; its log lists albums with results it would not take (`nothing …`). Run it by hand with `kubectl create job --from=cronjob/lidarr-rescue -n soularr rescue-now`.
- **Downloads**: sabnzbd and transmission share one pod (one WireGuard key allows one session) with gluetun as a native sidecar. The clients start once gluetun's startup probe passes, and its firewall blocks everything outside the tunnel except the pod and service CIDRs. sabnzbd and transmission each have a route (`sabnzbd.lvdar.nl`, `transmission.lvdar.nl`), both served by the `gate` pod in front of it; the *arrs reach `sabnzbd.downloads.svc:6336` and `transmission.downloads.svc:9091`. gluetun's built-in Proton NAT-PMP forwarding assigns a peer port on every connect and a hook in the `gluetun-hooks` ConfigMap sets it in transmission over RPC; the WireGuard key must have been generated with NAT-PMP on a P2P server. Both clients' settings are declared in `k8s/downloads.nix` and applied by the images' `/custom-cont-init.d` hook on every start: transmission's `settings.json` is overwritten whole from the `transmission-settings` ConfigMap, and the declared `sabnzbd.ini` keys plus the `sabnzbd-secrets` credentials are merged over the live file with nixpkgs' `config_merge.py` (undeclared keys keep their runtime value). Transmission stops seeding at ratio 5, and the *arrs' "Remove Completed" then deletes the stopped torrent and its data. Verify the tunnel with `k3s kubectl -n downloads exec deploy/sabnzbd -c gluetun -- wget -qO- https://ipinfo.io/ip`, which prints the VPN's address, not the host's.
- **CrowdSec**: `k8s/_crowdsec.nix` feeds a container's logs from Loki to endeavour's crowdsec agent, and gaia's bouncers enforce the bans: 4 hours, plus 4 for every earlier ban in the last week, up to a week. The TLS sidecars' access logs cover scans of every app; Home Assistant's and Jellyfin's own logs cover their password logins. An app that takes passwords itself and logs the client address imports the module with its [hub](https://app.crowdsec.net/hub) collection. `CrowdsecNotReadingTlsLogs` fires when their lines stop arriving.
- **Smart home**: `k8s/home-assistant.nix` runs Home Assistant (`hass.lvdar.nl`, and `http://192.168.2.104:8123` at home) and the Matter server in one pod with a [LAN interface](#lan-interfaces), because mDNS and Thread's IPv6 do not cross the pod network. The dashboard `telstar-screen` with its card `_home-assistant/telstar.js`, `kiosk.js` (hides the header and sidebar for `?kiosk`) and `rest_command.telstar_sleep` are declared there for [telstar](hosts.md#telstar). So are the template sensors for bedroom and outdoor absolute humidity and the mean CO2 over sleep mode, the `rest` sensors for outdoor air, wind and rain, and the `command_line` sensors that read the files of `services.telstar-feed`: the pod cannot reach its own host, since its LAN interface hangs off the host's. The automations are in `k8s/_home-assistant/automations/`, one file each: the UI shows them but cannot edit them, and a change restarts Home Assistant. One made in the UI still works and is kept in `/config/automations.yaml`; to declare it, move it to a new file there with its `id`, which keeps its entity and history, and after the sync remove it from `/config/automations.yaml` by hand (deleting it in the UI also removes the declared one's entity). The Matter server's API has no login, so it listens on the pod's `127.0.0.1:5580` only. Home Assistant's HTTP settings (trusted proxies, the ban after 10 failed logins) are written into its storage on every start, so a change to them in the UI lasts until the next restart; YAML for them is deprecated and dropped after five minutes. Its three custom integrations come from an image built from the flake, mounted read-only at `/config/custom_components` instead of installed with HACS: `auth_oidc` (from nixpkgs), the kanidm login, `adaptive_lighting` (from nixpkgs), brightness and colour that follow the time of day, set up in the UI, and `ikea_bilresa` (the pin `ha-ikea-bilresa`, a fixed release because it runs with all of Home Assistant's rights), live dimming with the IKEA scroll wheel, set up in the UI. Group `home-assistant-users` may log in and `home-assistant-admins` makes an administrator, but the role is read only when a first login creates the user, and removing someone from the group does not end their sessions: delete the user in Home Assistant too. A first kanidm login takes over the local account with the same username, skipping its second factor. The local password login stays, and is the only one that works on the LAN address. Everyone but an administrator sees and controls only the devices in the `sharedAreas` of `k8s/home-assistant.nix`; Home Assistant has no setting for this, so a replacement for its `system_policies.py` is mounted over the original. Devices in other areas or in none are hidden, but their names and, through a hand-written template request, their states can still be read. To add a person, as `idm_admin`: `kanidm person create <name> "<Display Name>"`, `kanidm group add-members home-assistant-users <name>` and `kanidm person credential create-reset-token <name>`, which prints the link where they set their password. `k8s/zigbee2mqtt.nix` runs Zigbee2MQTT and its Mosquitto broker (`mosquitto.zigbee2mqtt.svc:1883`, user `mqtt`). Both use the MR5U ([the home LAN](networking.md#the-home-lan)): radio 1 is the Zigbee coordinator on channel 25 (`:6638`), radio 2 the Thread border router on channel 15 (REST API on `:8080`). Never change either channel after pairing. In Home Assistant, skip the MR5U's `zigbee_firmware_2` update: it takes radio 2 out of border router mode and Thread goes down until **Mode > Radio 2 > Thread+OTBR running on device** is set again. To pair a Thread device without a phone, use voyager's Bluetooth: run `kubectl -n home-assistant port-forward deploy/home-assistant 5580` and `nix run nixpkgs#python3Packages.matter-ble-proxy -- --server ws://localhost:5580/ble`, then **Commission node > Commission new Thread device** at `http://localhost:5580`, with the device within two metres. `kaku_light` (`k8s/_kaku-light/`) adds KlikAanKlikUit dimmers as lights with 16 levels, sent through a `radio_frequency` transmitter (an ESPHome RF proxy). Add one per dimmer in the UI with the remote's device ID and channel; it cannot read the dimmer, so its state is assumed. The entry's Reconfigure menu item moves a light to another transmitter.
- **Find Hub trackers**: `k8s/find-hub.nix` runs [GoogleFindMyToolsWebUi](https://github.com/P6g9YHK6/GoogleFindMyToolsWebUi) (`find-hub.lvdar.nl`), which reads the Google account's tracker locations and posts them to Traccar's OsmAnd port in the cluster, each tracker to the Traccar device of the same identifier. The Google sign-in and the per-tracker schedules are set up in its UI and live in `/persist/var/lib/find-hub`, encrypted with the sops key `find-hub/secrets-key`. It uploads each tracker's upcoming IDs daily, about two days ahead: off longer than that, and the network stops reporting them. To ring a tag from Traccar, send its device the command "Arm alarm" ("Disarm alarm" stops it). That is a patched sender (`pkgs/traccar-find-hub-ring.nix`), used by a device with the attributes `command.sender` = `findHub` and `command.findHub.url` = `http://find-hub.find-hub.svc/devices/<id of the tag in the bridge>`.
- **Music**: `k8s/music-assistant.nix` runs Music Assistant (`music.lvdar.nl`, mesh-only, behind the shared login and its own) with a [LAN interface](#lan-interfaces), because Cast devices are found through mDNS. It plays Spotify and `/tank/media/library/music` (read-only, at `/media/music`) on the Cast devices in the house, which fetch the audio from port 8099 on its LAN address. An init container writes that port, the address and the UI's URL into its settings on every start: left to itself it may publish its pod address. The address is also set as the stream server's bind address, which Spotify Connect's go-librespot backend needs to announce its speakers on the LAN. The Soloist backend takes no address and announces the pod's, which no Spotify app can reach (go-librespot is deprecated and Spotify may refuse it). It does answer on the LAN address, so a new Soloist speaker is paired once: announce its port (`avahi-browse -rt _spotify-connect._tcp`) again at `192.168.2.105` for a few minutes, with the image's Python `zeroconf`, and pick it in Spotify from the home network. From then on it shows up through that Spotify account, and only there. A second init container patches Music Assistant so that `showQueue` in the URL opens the player with its queue, for [telstar's screen](hosts.md#telstar), and so that playing or refreshing Spotify's daylist fetches its songs anew; without it an earlier fetch plays. A queue that is already filled does not change. Signing in from Home Assistant or to Spotify sends the browser to `http://192.168.2.105:8095`, which the whole home LAN can reach. The mobile app cannot pass the NetBird gate, so NodePort 8095 opens it on the mesh: with NetBird connected, point the app at `endeavour.nb.lvdar.nl`, port 8095, TLS off. Pairing Spotify's player uses a random TCP port on the same LAN address.

### Network isolation

Every namespace has one CiliumNetworkPolicy, `isolation`, that denies whatever is not listed, both ways. Pods of one namespace talk freely; everything across its boundary is declared in the app's aspect under `cosmos.k8s.isolation.<application>` (option descriptions in `services/k3s.nix`):

```nix
cosmos.k8s.isolation.seerr = {
  edge = [port];              # Envoy may reach it
  to.sonarr = [8989];         # seerr may reach sonarr, which opens that port for seerr
  mail = true;                # gaia's mail relay
  internet = true;            # public addresses only
};
```

- **Ports are container ports**, not a Service's: Cilium translates a ClusterIP before it applies policy.
- **A connection between apps is declared once, on the client.** The server's side is derived from it.
- **New apps fail closed**: evaluation throws when an application's namespace has no entry, or when `to` names a namespace without one.
- **`kube-system` has no policy** (Cilium, CoreDNS, the storage provisioner), endeavour itself always reaches its pods (kubelet, host timers), and `lan0` is [not policed](#lan-interfaces).
- **Every pod may send ICMP "unreachable" to kube-dns** (`10.43.0.10`): a resolver that stopped waiting rejects the late reply, which would otherwise count as a drop and fire `KubePolicyDrop`.
- **A pod reaches endeavour on its LAN address** (`cosmos.k8s.lanAddress`). The `host` class does not match the mesh address: Cilium only knows the addresses on `eno1` as the host, so a connection to `100.68.151.172` is dropped.
- **Debugging a blocked app**: setting `policyAuditMode = true` in `k8s/cilium.nix` and deploying endeavour lets violations pass again, logged with the verdict `AUDIT`. This lists both kinds (IPv6 and IGMP noise from the pod network, which Cilium drops in either mode, shows up too):

  ```bash
  ssh -p 2222 root@endeavour.nb.lvdar.nl 'cat /run/cilium/hubble/events*.log' | jq -r '.flow | select(.verdict=="AUDIT" or .drop_reason_desc=="POLICY_DENIED") | [.traffic_direction, (.source.namespace // .IP.source), (.destination.namespace // .IP.destination), (.l4.TCP.destination_port // .l4.UDP.destination_port // "-")] | @tsv' | sort | uniq -c | sort -rn
  ```

### TLS in the app

gaia only reads the hostname of a visitor's connection; the app's own pod decrypts it. gaia's nginx hands the connection to endeavour's NodePort 8121, Envoy's listener `tls` passes it through unopened, and an nginx sidecar in the pod ends TLS and forwards to the app over the pod's own address. PROXY protocol carries the visitor's address at both hops.

An app opts in with three declarations:

- `cosmos.k8s.tls.<application>.<deployment>.upstreams."<name>" = <port>;` renders the sidecar, a `<deployment>-tls` certificate naming exactly these hosts, a Service and a TLSRoute (`_nixidy/tls-sidecar.nix`). `selector` is needed when a chart labels its pods differently, and `login` puts an oauth2-proxy with a kanidm client in front.
- `tls-passthrough = {host, ...}: _edge.passthrough host ["<name>"];` sends the name from gaia; a build fails if a mesh-only record has the same name.
- `isolation` opens `edge` on 8443, never the app's own port.

`k8s.cert-manager` issues the certificates from Let's Encrypt by DNS-01 with the Cloudflare token, and renews them; each sidecar reloads every six hours. Every app has its own key, never the wildcard: one hacked pod could otherwise pose as all the others. Let's Encrypt allows five certificates a week for the same names, so never delete a `-tls` Secret to retry. Scans are found in the sidecars' access logs (CrowdSec's `nginx` collection).

#### Mesh-only apps

`exposure = "mesh"` routes the name to listener `mesh` (endeavour's :443), without PROXY protocol. Such an app has no `tls-passthrough`; `mesh-dns-record = _edge.meshDns ["<name>"];` makes the fleet's resolvers answer the name with endeavour's mesh IPv4 address. Off the mesh the public wildcard still leads to gaia, which has nothing to serve there.

An app with its own login sets `login = "own"` and keeps the sidecar (Paperless; Firefly, whose sidecar forwards to its oauth2-proxy). An app without one gets a **gate pod**: `cosmos.k8s.tls.<application>.gate = _edge.gate {"<name>" = "<service>.<namespace>.svc:<port>";};`, `cosmos.k8s.secrets.<application>.mesh-oidc = _edge.gateSecret "<application>";` and `kanidm-provision = _edge.meshOrigin ["<label>"] {};`. The pod holds nginx and oauth2-proxy with the kanidm client `mesh-apps` (group `mesh-users`). It is separate so that a login that cannot reach kanidm never makes the app itself unready.

Two more don't use a sidecar: Argo CD serves its own certificate (`argocd-server-tls`), and endeavour's nginx ends Grafana's TLS on port 8124, which a Service and EndpointSlice in `envoy-gateway-system` point Envoy at.

### LAN interfaces

A pod that must be on the home LAN gets a second interface, `lan0`, beside Cilium's `eth0`: a macvlan on endeavour's `eno1` with its own MAC and a fixed address. `k8s/_nixidy/lan-interface.nix` renders it as a pod annotation, which Multus reads, and a `NetworkAttachmentDefinition`. The address is set in the pod, not by DHCP; the reservation in the KPN Box ([the home LAN](networking.md#the-home-lan)) only keeps it free.

- **Cilium does not police `lan0`.** Every port the pod listens on is open to the whole LAN, so a service without a login has to stay on the pod's loopback.
- **The pod and endeavour cannot reach each other over the LAN** (`192.168.2.101`), as macvlan never passes traffic to its own host. In-cluster Service names do work. For the same reason a NodePort of such a pod works over the mesh, but not for clients on the LAN: the pod answers those through `lan0`.
- **The internet stays on `eth0`.** `lan0` has no default route, IPv6 included; it does accept the Thread border router's route.

### Sync waves

|wave|applications|
|---|---|
|10|`prometheus-operator-crds`, `multus` (the CRD of the LAN interfaces)|
|20|`envoy-gateway`, `cnpg`, `gpu`, `kube-state-metrics`|
|30|`edge`, `cluster-config` (PriorityClass `critical-apps`), `alloy` (+ the argocd ServiceMonitor), `argocd` (Argo's certificate and TLSRoute), `hubble` (its gate pod and ServiceMonitor)|
|20|also `registry` (the apps' images are pulled from it)|
|40|shared services (flaresolverr)|
|50|apps (the default)|

### Auth

|apps|gate|
|---|---|
|immich, paperless, vaultwarden, librechat, opencloud, jellyfin, home-assistant|the app's native OIDC/SSO (existing kanidm clients)|
|microbin|an oauth2-proxy sidecar; public read routes open|
|suwayomi, prowlarr, radarr, sonarr, lidarr, bazarr, lingarr, sabnzbd, transmission, zigbee2mqtt, music-assistant, hubble, find-hub|mesh-only, a gate pod with the kanidm client `mesh-apps`|
|Argo CD|its own OIDC login against kanidm (group `argocd-admins`)|
|taskchampion (NodePort 10222 only), seerr, pds, tino, typstnique, undertow, site, minecraft-packs|their own auth, or none (public)|
|kiwix (devdocs)|an oauth2-proxy sidecar; kanidm's scope map is the group gate|
|DOMjudge|an oauth2-proxy sidecar in the domserver pod (kanidm login); `/api/` is open, as the judgehosts and contest tools authenticate themselves|
|Firefly, Paperless, Grafana|mesh-only, and their own logins|


## Secrets

sops-nix is the only secret store. An app declares its Secret by namespace and name:

```nix
cosmos.k8s.secrets.<ns>.<secret>.data.<k8sKey> = {
  key = "<app>/<name>";
  file = "common";   # or "host" (the default): hosts/endeavour
};
```

A key with no value yet can declare `generate` on its `cosmos.k8s.secrets` entry; `nix run .#secrets -- generate` creates it ([Adding a secret](secrets.md#adding-a-secret)).

`nixidy switch .#prod` renders each declaration as a `SopsSecret` (`isindir.github.com/v1alpha3`, sync-wave `-1`) in `manifests/prod/<ns>/SopsSecret-<secret>.yaml`. The `sops-secrets` postprocessor (`_nixidy/sops-secret.py`) substitutes the `template` placeholders from nix-secrets and encrypts the values to the cluster's age recipients (`_nixidy/sops-recipients.nix`). It reuses the committed file when plaintext and recipients are unchanged, so a no-op switch leaves the tree byte-identical. Argo applies the SopsSecret, and the `sops-secrets` application's operator creates the Secret. The operator's own age key is still a k3s auto-deploy manifest (`secret-sops-secrets-operator-age-key.yaml`) and is the only Secret that comes from sops-nix. A changed value needs `nixidy switch .#prod`, `git add manifests`, commit and push, then `k3s kubectl -n <ns> rollout restart deploy/<app>`, because a pod reads env-sourced Secret values only at start. `checks.k8s-manifests` compares the SopsSecret file set and every other manifest, but not the encrypted SopsSecret contents, so a stale value is not caught there. OAuth client secrets stay in sops because kanidm on the host reads the same value. CNPG generates every database credential (`<app>-db-app`) and Envoy its OIDC cookie keys.

Removing a Secret's declaration removes its SopsSecret from `manifests/prod`, and Argo prunes it on the next sync: retire an app's Secret only together with the app.

## Adding an app

An app `X` moves in two merges, each pushed and deployed. The arr apps, `downloads` and minecraft have side effects outside the cluster and go live directly, with a revert as rollback.

An app built from the flake ([Images](#images-built-from-the-flake)) skips the test merge: it goes straight to live on its existing host path, with a revert as rollback, and the cutover is `systemctl stop <old units>`, `deploy .#endeavour`, then `nixidy switch .#prod`, `git add manifests`, commit and push.

**Test merge**: `modules/den/aspects/k8s/X.nix` (header `# k8s.X — <description>, on endeavour's k3s.`) with a top-level `stage = "test";` from which everything stage-dependent derives; `services.X` stays included.

1. A test instance is mesh-only: `mesh-dns-record = _edge.meshDns [(_edge.testDomain "X")];`, a `cosmos.k8s.tls` entry for that name ([Mesh-only apps](#mesh-only-apps)), and for apps with their own kanidm client `kanidm-provision` with the client's `originUrl` on the test domain.
2. `cosmos.k8s.applications.X`: the upstream chart, or `templates.webApp.X`. Hostnames, external URLs and redirects are the real domains in `live` and `_edge.testDomain` in `test`. Volumes are the prod path in `live` and `/tank/k8s-test/X/<volume>` in `test`; media is the prod path in both, read-only in test. Secrets come from `envFrom`/`secretKeyRef` on Secret `X`.
3. `cosmos.k8s.secrets.X.X.data` maps the sops keys, and `cosmos.k8s.isolation.X` lists the traffic that may cross the namespace's boundary ([Network isolation](#network-isolation)).
4. Ownership: `stat -c '%u %g' <prod path>` on endeavour is the uid/gid to run as (`runAs`, or `PUID`/`PGID` on linuxserver images); pin it and keep the host's `users.users.X` declaring that uid, so NixOS never hands it to another user; add `supplementalGroups = [987]` (`media`) for `/tank/media`. An image that cannot run as an arbitrary uid keeps the app on NixOS.
5. Include `k8s.X` in endeavour.
6. After the pods start: `journalctl -b -g 'apparmor="DENIED"'` on endeavour. A pod binary that matches a host AppArmor profile runs under it ([AppArmor](apparmor.md#traps)); add a denied profile to endeavour's `disabledProfiles`.
7. After deploy, seed the copy: `systemctl stop <units> && mkdir -p /tank/k8s-test/X && cp -a <prod path> /tank/k8s-test/X/<volume> && systemctl start <units> && k3s kubectl -n X rollout restart deploy/X`. CNPG apps also restore a dump: `sudo -u postgres pg_dump -Fc X > /root/X.dump`, scale `deploy/X` to 0, `k3s kubectl -n X exec -i X-db-1 -- pg_restore -U postgres --clean --if-exists --no-owner --role=X -d X < /root/X.dump`, scale back to 1, `rm /root/X.dump`.

**Live merge**: `stage = "live";`.

1. Quirks: `tls-passthrough` for a public name or `mesh-dns-record` for a mesh-only one, with the matching `cosmos.k8s.tls` entry; the host aspect's `kanidm-provision` block unchanged. `netbird-service` is only for raw TCP and UDP.
2. Host-level `cosmos.services.X.*` overrides move into the k8s aspect or go.
3. Host helpers and helper NodePorts.
4. `services.X` leaves endeavour's includes; `services/X.nix` and any `_`-file only it used are deleted.
5. Before push: `systemctl stop <units>` (CNPG apps also dump). After deploy: the CNPG restore; once the live checks pass, `rm -rf /tank/k8s-test/X`.

Rollback is `git revert` of the merge, `nixidy switch .#prod`, commit, push, `deploy`: the NixOS service returns on its untouched data.

**Retiring an app**: delete its aspect and its includes, `nixidy switch .#prod`, commit, push, `deploy`. Argo prunes the Application but leaves what it deployed running (no resources finalizer): then `k3s kubectl delete ns X`, `k3s kubectl delete pv <its Retain PVs>`, and remove its host path.

## Images built from the flake

Own apps (tino and its minutes watcher, seerr, kiwix, the DOMjudge job tools) have no upstream image. An aspect sets `cosmos.k8s.images.<name> = pkgs.dockerTools.streamLayeredImage {…}` in its `nixos` block and reads the reference from `config.cosmos.k8s.imageRefs.<name>` (`registry.k3s.internal:5500/<name>:<store hash>`), so a changed input changes the tag. The `k8s-registry-seed` unit pushes each image to zot (`k8s.registry`, a NodePort 5500 on the node's mesh/LAN address, reads need the `reader` account from sops; pushes come from the `pusher` account or a repository's spindle OIDC token, bound by `cosmos.k8s.registry.publishers`) after `k3s.service` and on every deploy that changes an image. containerd pulls through the mirror in `/etc/rancher/k3s/registries.yaml` (a sops template carrying the reader credentials), which maps the non-resolving name `registry.k3s.internal:5500` to `http://<nodeAddress>:5500`; if a pull refuses it, set `cosmos.k8s.registry.host` to the literal `<nodeAddress>:5500`.

site, typstnique, undertow and minecraft-packs (the modpacks repo) are built by their own repository's CI instead: `.tangled/workflows/image.yml` runs on the spindle on every push to `main` and pushes `registry.lvdar.nl/<name>:<commit>`, signed in with the spindle's OIDC token. zot accepts the push only from `refs/heads/main` and only for the repository DID listed for that image in `publishers` (`k8s/registry.nix`). nix-config pins the repo (`type = "fetch"`, or the modpacks flake) and sets `cosmos.k8s.ciImages.<name>` to the pin's locked commit (`k8s/_pin-rev.nix` reads `.tack/pins.lock.json`: a fetch pin's input is only a path); evaluation fails for an image without a publisher. The tag must exist before Argo needs it: after `write-tack -- own`, check that every moved pin's pipeline has pushed (`curl -u reader:… https://registry.lvdar.nl/v2/<name>/tags/list`) before pushing `main`.

The rendered manifests contain the tag, so every `write-tack` that moves an input an image uses needs `nixidy switch .#prod` and `git add manifests` afterwards (`checks.k8s-manifests` flags a stale tree). The order for such a change is: `deploy .#endeavour` (the seed unit pushes the new image), then push `main`. The registry itself is the one image that comes from outside (`ghcr.io/project-zot`), and its data is `/tank/registry`, not backed up: the seed unit repopulates the config-built images, and a CI-built one comes back by rerunning its repository's pipeline.

## Operating

- **Argo UI**: `https://argocd.lvdar.nl`, logging in with kanidm (public client `argocd`, PKCE). Members of the kanidm group `argocd-admins` get Argo's `role:admin` through the `argocd_roles` claim; nobody else gets a token. The local `admin` account is off: with kanidm down, use `k3s kubectl` as root on endeavour (`ssh -p 2222 root@endeavour.nb.lvdar.nl`). Argo itself is installed by k3s (`services/k3s.nix`), its certificate and TLSRoute by the nixidy application `argocd`.
- **kubectl**: on voyager, `kubectl` (home.kubectl) logs in through kanidm with kubelogin: the first call opens the browser (public client `kubernetes`, PKCE, `localhost:8000`). Members of the kanidm group `kubernetes-admins` are `cluster-admin` through the `kubernetes_groups` claim and a ClusterRoleBinding on `oidc:cluster-admin`; the API server is `endeavour.nb.lvdar.nl:6443` over the mesh. The dev shell has `kubectl`, `kubelogin-oidc`, `k9s`, `stern`, `helm`, `argocd`, `kubectl-cnpg` and `kubeconform`. The cluster CA is committed (`home/cli/_kube/endeavour-ca.crt`): after a restore from backup k3s gets a new one, so refetch `/var/lib/rancher/k3s/server/tls/server-ca.crt`. Break-glass with kanidm down: `k3s kubectl …` as root on endeavour (`ssh -p 2222 root@endeavour.nb.lvdar.nl`). If k3s ever fails to start because the OIDC issuer is unreachable, drop the `oidc-*` flags from `services/k3s.nix` and use the admin kubeconfig (`/etc/rancher/k3s/k3s.yaml`, with `server` set to `https://endeavour.nb.lvdar.nl:6443`).
- **Debugging a route**: `curl -I https://<domain>`. To skip gaia's split for a public app, on gaia: `curl --haproxy-protocol --resolve <domain>:8121:100.68.151.172 https://<domain>:8121/`. A mesh-only name must resolve to `100.68.151.172` (`getent hosts <name>`). The sidecar logs with `k3s kubectl -n X logs deploy/<name> -c tls` (`deploy/gate` for a gate pod), then `k3s kubectl -n X get pods,events,tlsroute,certificate`.
- **k9s**: on voyager, `home.k9s` sets the stylix skin, which follows the light/dark mode at the next launch, and these plugins:

  | View | Key | Action |
  |---|---|---|
  | pods | `Ctrl-Y` | stern on the filter, or on the selected pod |
  | containers | `Shift-D` | netshoot ephemeral debug container |
  | applications | `Shift-D` / `Shift-G` | Argo drift / conditions and last sync |
  | applications | `Shift-R` / `Shift-Z` | Argo refresh / sync |
  | `:pg` (CNPG clusters) | `i` / `l` / `p` / `Shift-R` | status / logs / psql / rolling restart |
- **Logs and metrics**: Loki `{job="kubernetes", namespace="X"}`; cluster metrics are in the host's Prometheus with the usual labels.
- **Alerts** (Prometheus group `kubernetes`): `KubePodNotReady`, `KubeContainerRestarting`, `ArgoAppOutOfSync`, `ArgoAppUnhealthy`, `KubeMetricsAbsent`, `KubePolicyDrop` (a network policy has blocked traffic for 10 minutes), `HubbleMetricsAbsent`. A reboot's crash burst while the CNPG databases start does not alert (restarts must continue for 15 minutes), nor do the pods the kubelet killed at shutdown or a ReplicaSet already replaced (such as a GPU pod rejected while the device plugin re-registers after a k3s restart); those stay listed as `Failed`/`Completed` until the controller manager deletes the oldest once there are more than 100 (`terminated-pod-gc-threshold` in `services/k3s.nix`; the upstream default is 12,500). That count includes finished CronJob pods, so a failed job's logs last until about a reboot's worth of newer pods has piled up.
- **Database dumps**: each CNPG app's `<app>-db-dump` CronJob writes `/persist/var/backup/cnpg/<app>.dump` at 01:30, which restic backs up.

## What stays on NixOS

- **Identity and bootstrap**: kanidm and kanidm-login, attic, the knot and spindle (Argo's git source), prometheus, grafana, loki, the host alloy, unbound (the pods' DNS), postgresql for attic.
- **Coupled or host-bound**: firefly importer (+ timers), transcode (nightly, GPU, in place on `/tank/media`), sanoid, smartd, zed, restic, ipmi.
- **Host roles**: remote-builder, coding-agents, the remote and contest desktops, ddns, the crowdsec agent, deploy-drift, cdrom, the netbird client and proxy target, nginx, the `services.arr` base.

Apps that were meant to move but stayed are listed in the [notes](notes/kubernetes.md#stayed-on-nixos).
