# k8s.cilium — Cilium, the pod network, with Multus for pods that need a LAN interface, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
in {
  den.aspects.k8s.cilium = {
    includes = [den.aspects.services.k3s];

    # Gated: Hubble's UI has no login and shows every flow in the cluster.
    netbird-service = {host, ...}: {
      hubble.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["hubble"] (import ../services/_netbird-groups.nix "netbird-hubble");

    nixos = {pkgs, ...}: {
      # Installed by k3s, not Argo CD, whose own pods need the network first.
      services.k3s.autoDeployCharts.cilium = {
        repo = "https://helm.cilium.io/";
        name = "cilium";
        version = "1.20.6";
        hash = "sha256-9wOQctxbeOA4qmMn3rN/bnT5oKZZuaIRPpYWqrdQ1Go=";
        targetNamespace = "kube-system";
        createNamespace = false;
        # The install job runs on the host network: there is no pod network yet.
        extraFieldDefinitions.spec.bootstrap = true;
        # No ServiceMonitors here: on a fresh cluster their CRD does not exist yet and the install fails.
        values = {
          # Autodetection also picks wt0 and attaches BPF ahead of NetBird's filter.
          devices = "eno1";
          # Keep kube-proxy, iptables masquerading and no host firewall or WireGuard: each of those handles
          # packets before NetBird's ACLs. See docs/src/notes/kubernetes.md#pod-network.
          kubeProxyReplacement = "false";
          bpf.masquerade = false;
          enableIPv4Masquerade = true;
          routingMode = "native";
          ipv4NativeRoutingCIDR = "10.42.0.0/16";
          ipam.mode = "kubernetes";
          l7Proxy = false;
          envoy.enabled = false;
          sysctlfix.enabled = false;
          cgroup = {
            autoMount.enabled = false;
            hostRoot = "/sys/fs/cgroup";
          };
          cni = {
            customConf = true;
            exclusive = false;
          };
          policyAuditMode = false;
          rollOutCiliumPods = true;
          operator = {
            replicas = 1;
            rollOutPods = true;
          };
          hubble = {
            tls.auto.method = "cronJob";
            relay = {
              enabled = true;
              rollOutPods = true;
            };
            ui = {
              enabled = true;
              rollOutPods = true;
            };
            metrics.enabled = [
              "flow"
              "drop:labelsContext=source_namespace,destination_namespace"
              "policy:labelsContext=source_namespace,source_workload,destination_namespace,destination_workload"
            ];
            export.static = {
              enabled = true;
              allowList = [''{"verdict":["DROPPED","AUDIT"]}''];
              fileMaxSizeMb = 50;
            };
          };
        };
      };

      # The CRD behind k8s/_nixidy/lan-interface.nix.
      cosmos.k8s.applications.multus = {
        namespace = "kube-system";
        createNamespace = false;
        annotations."argocd.argoproj.io/sync-wave" = "10";
        yamls = [
          (builtins.readFile (pkgs.fetchurl {
            url = "https://raw.githubusercontent.com/k8snetworkplumbingwg/network-attachment-definition-client/v1.7.7/artifacts/networks-crd.yaml";
            hash = "sha256-LIOYfLw0wW57SZISN8ORUQCOkjkwTvLccWO5KTHvGIA=";
          }))
        ];
      };

      # What the chart cannot hold: k3s installs it before the Gateway API and Prometheus CRDs exist.
      cosmos.k8s.applications.hubble = {
        namespace = "kube-system";
        createNamespace = false;
        annotations."argocd.argoproj.io/sync-wave" = "30";
        resources = {
          httpRoutes.hubble.spec = {
            parentRefs = [edge.parentRef];
            hostnames = ["hubble.lvdar.nl"];
            rules = [
              {
                backendRefs = [
                  {
                    name = "hubble-ui";
                    port = 80;
                  }
                ];
                # The UI streams flows over one request; Envoy's 15 s default would cut it.
                timeouts.request = "0s";
              }
            ];
          };
          serviceMonitors.hubble.spec = {
            selector.matchLabels.k8s-app = "hubble";
            endpoints = [{port = "hubble-metrics";}];
          };
        };
      };

      # Multus calls Cilium for every pod and adds a second interface where a pod's annotation asks for one.
      environment.etc."cni/net.d/00-multus.conf".text = builtins.toJSON {
        cniVersion = "1.0.0";
        name = "multus-cni-network";
        type = "multus";
        kubeconfig = "/etc/rancher/k3s/k3s.yaml";
        cniDir = "/var/lib/cni/multus";
        binDir = "/opt/cni/bin";
        delegates = [
          {
            cniVersion = "1.0.0";
            name = "cilium";
            plugins = [
              {
                type = "cilium-cni";
                enable-debug = false;
                log-file = "/var/run/cilium/cilium-cni.log";
              }
            ];
          }
        ];
      };

      # A real directory of links: Cilium's init container copies its own plugin into it.
      systemd.tmpfiles.rules =
        [
          "d /opt/cni/bin 0755 root root -"
          "L+ /opt/cni/bin/multus - - - - ${pkgs.multus-cni}/bin/multus"
        ]
        ++ map (n: "L+ /opt/cni/bin/${n} - - - - ${pkgs.cni-plugins}/bin/${n}") ["macvlan" "static" "tuning"];

      boot = {
        kernelModules = ["macvlan"];
        # Pod routes point at cilium_host, so packets from lxc* fail a reverse-path check; globs reach later interfaces.
        kernel.sysctl = {
          "net.ipv4.conf.lxc*.rp_filter" = 0;
          "net.ipv4.conf.cilium_*.rp_filter" = 0;
        };
      };

      networking = {
        # dhcpcd would give them a 169.254 address.
        dhcpcd.denyInterfaces = ["lxc*" "cilium_*"];
        # Cilium's policy decides which pod reaches the host, not this firewall.
        firewall.trustedInterfaces = ["lxc+" "cilium_host" "cilium_net"];
      };

      # On 0.0.0.0 unbound would answer pods from cilium_host's address instead of the one they asked.
      services.unbound.settings.server.interface-automatic = true;
    };
  };
}
