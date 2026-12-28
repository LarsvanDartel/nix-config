# k8s.envoy-gateway — Envoy Gateway and Gateway `edge`, the cluster's one HTTP entry, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
  edge = import ./_edge.nix;
  namespace = "envoy-gateway-system";
in {
  den.aspects.k8s.envoy-gateway = {
    includes = [den.aspects.services.k3s];

    # Every published k8s app's requests, so scans are banned at gaia's edge.
    nixos.imports = [
      (import ./_crowdsec.nix {
        inherit namespace;
        container = "envoy";
        collection = "yanis-kouidri/envoy";
        type = "envoy";
      })
    ];

    nixos.cosmos.k8s.isolation.envoy-gateway = {
      inherit namespace;
      mesh.tcp = [8080];
      kubeApi = true;
      gaia = true;
      cluster = true;
    };

    nixos.cosmos.k8s.applications = {
      envoy-gateway = {lib, ...}: {
        inherit namespace;
        annotations."argocd.argoproj.io/sync-wave" = "20";
        helm.releases.envoy-gateway.chart = lib.helm.downloadHelmChart charts.envoyGateway;
      };

      edge = {
        inherit namespace;
        createNamespace = false;
        annotations."argocd.argoproj.io/sync-wave" = "30";

        resources = {
          gatewayClasses.envoy.spec = {
            controllerName = "gateway.envoyproxy.io/gatewayclass-controller";
            parametersRef = {
              group = "gateway.envoyproxy.io";
              kind = "EnvoyProxy";
              name = "edge";
              inherit namespace;
            };
          };

          # netbird-proxy dials this NodePort over the mesh; the listener port inside is 8080.
          envoyProxies.edge.spec.provider = {
            type = "Kubernetes";
            kubernetes.envoyService = {
              type = "NodePort";
              externalTrafficPolicy = "Local";
              patch = {
                type = "StrategicMerge";
                value.spec.ports = [
                  {
                    port = 8080;
                    nodePort = edge.gatewayPort;
                  }
                ];
              };
            };
          };

          gateways.edge.spec = {
            gatewayClassName = "envoy";
            listeners = [
              {
                name = "http";
                port = 8080;
                protocol = "HTTP";
                allowedRoutes.namespaces.from = "All";
              }
            ];
          };

          # One trusted hop, netbird-proxy: only mesh and LAN reach the NodePort.
          clientTrafficPolicies.edge.spec = {
            targetRefs = [
              {
                group = "gateway.networking.k8s.io";
                kind = "Gateway";
                name = "edge";
              }
            ];
            clientIPDetection.xForwardedFor.numTrustedHops = 1;
          };
        };
      };
    };
  };
}
