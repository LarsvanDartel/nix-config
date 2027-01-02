# isolation — renders cosmos.k8s.isolation into one default-deny CiliumNetworkPolicy per namespace, as application name -> YAML.
{
  lib,
  isolation,
}: let
  inherit (lib) attrValues concatMap filter mapAttrs mapAttrsToList optional;
  inherit (import ../../core/_networks.nix {}) appPrefix clusterDns4 clusterDns6 gaiaAddress4 gaiaPrefix6;

  entries = attrValues isolation;
  namespaces = map (e: e.namespace) entries;
  unknown = lib.unique (filter (ns: !(builtins.elem ns namespaces)) (concatMap (e: builtins.attrNames e.to) entries));

  # Container ports: Cilium translates a ClusterIP before it applies policy.
  ports = protocol:
    map (port: {
      port = toString port;
      inherit protocol;
    });
  toPorts = tcp: udp: [{ports = ports "TCP" tcp ++ ports "UDP" udp;}];

  inNamespace = ns: extra: [{matchLabels = {"k8s:io.kubernetes.pod.namespace" = ns;} // extra;}];
  # Not the entity `cluster`, which includes the host.
  everyPod = [
    {
      matchExpressions = [
        {
          key = "k8s:io.kubernetes.pod.namespace";
          operator = "Exists";
        }
      ];
    }
  ];

  publicInternet = [
    {
      cidr = "0.0.0.0/0";
      except = [
        "10.0.0.0/8"
        "100.64.0.0/10"
        "127.0.0.0/8"
        "169.254.0.0/16"
        "172.16.0.0/12"
        "192.168.0.0/16"
      ];
    }
  ];
  publicInternet6 = [
    {
      cidr = "::/0";
      except = [
        "::1/128"
        "64:ff9b::/96"
        "64:ff9b:1::/48"
        "fc00::/7"
        "fe80::/10"
        "ff00::/8"
        # endeavour itself, where a pod would reach every port and not just 443.
        appPrefix
      ];
    }
  ];
  meshAndLan = ["100.64.0.0/10" "192.168.2.0/24"];

  ingress = e: let
    clients = filter (c: c.to ? ${e.namespace}) entries;
  in
    [{fromEndpoints = [{}];}]
    ++ optional (e.edge != []) {
      fromEndpoints = inNamespace "envoy-gateway-system" {"k8s:app.kubernetes.io/name" = "envoy";};
      toPorts = toPorts e.edge [];
    }
    ++ optional (e.mesh.tcp != [] || e.mesh.udp != []) {
      fromCIDR = meshAndLan;
      toPorts = toPorts e.mesh.tcp e.mesh.udp;
    }
    ++ optional (e.overlay.tcp != []) {
      fromCIDR = ["100.64.0.0/10"];
      toPorts = toPorts e.overlay.tcp [];
    }
    ++ optional (e.scrape != []) {
      fromEndpoints = inNamespace "monitoring" {};
      toPorts = toPorts e.scrape [];
    }
    ++ lib.optionals e.postgres [
      {
        fromEndpoints = inNamespace "monitoring" {};
        toPorts = toPorts [9187] [];
      }
      {
        fromEndpoints = inNamespace "cnpg-system" {};
        toPorts = toPorts [8000] [];
      }
    ]
    ++ map (c: {
      fromEndpoints = inNamespace c.namespace {};
      toPorts = toPorts c.to.${e.namespace} [];
    })
    clients;

  egress = e:
    [
      {toEndpoints = [{}];}
      {
        toEndpoints = inNamespace "kube-system" {"k8s:k8s-app" = "kube-dns";};
        toPorts = toPorts [53] [53];
      }
      # A resolver rejects a DNS reply that comes after it stopped waiting, to kube-dns's Service addresses.
      {
        toCIDR = ["${clusterDns6}/128"];
        icmps = [
          {
            fields = [
              {
                family = "IPv6";
                type = 1;
              }
            ];
          }
        ];
      }
      {
        toCIDR = ["${clusterDns4}/32"];
        icmps = [
          {
            fields = [
              {
                family = "IPv4";
                type = 3;
              }
            ];
          }
        ];
      }
    ]
    ++ mapAttrsToList (ns: tcp: {
      toEndpoints = inNamespace ns {};
      toPorts = toPorts tcp [];
    })
    e.to
    ++ optional e.internet {toCIDRSet = publicInternet ++ lib.optionals e.internetIPv6 publicInternet6;}
    # gaia's public addresses and the apps' own: the fleet's names and kanidm.
    ++ optional (e.gaia || e.internet && e.internetIPv6) {
      toCIDR = ["${gaiaAddress4}/32" gaiaPrefix6];
      toPorts = toPorts [443] [];
    }
    # gaia's mesh address: its mail relay.
    ++ optional e.mail {
      toCIDR = ["100.68.38.155/32"];
      toPorts = toPorts [2525] [];
    }
    ++ optional e.mdns6 {
      toCIDR = ["ff02::fb/128"];
      toPorts = toPorts [] [5353];
    }
    ++ optional (e.kubeApi || e.postgres) {
      toEntities = ["host" "kube-apiserver"];
      toPorts = toPorts [6443] [];
    }
    ++ optional e.cluster {toEndpoints = everyPod;}
    ++ optional (e.host != []) {
      toEntities = ["host"];
      toPorts = toPorts e.host [];
    }
    ++ mapAttrsToList (address: tcp: {
      toCIDR = ["${address}/32"];
      toPorts = toPorts tcp [];
    })
    e.lan;
in {
  inherit namespaces;

  policies = lib.throwIf (unknown != []) "cosmos.k8s.isolation: `to` names namespaces without an entry: ${lib.concatStringsSep ", " unknown}" (
    mapAttrs (_: e:
      builtins.toJSON {
        apiVersion = "cilium.io/v2";
        kind = "CiliumNetworkPolicy";
        metadata = {
          name = "isolation";
          inherit (e) namespace;
        };
        spec = {
          endpointSelector = {};
          ingress = ingress e;
          egress = egress e;
        };
      })
    isolation
  );
}
