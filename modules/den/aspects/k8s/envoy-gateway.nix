# k8s.envoy-gateway — Envoy Gateway and Gateway `edge`, the cluster's TLS entry, on endeavour's k3s.
{den, ...}: let
  charts = import ./_nixidy/charts.nix;
  edge = import ./_edge.nix;
  namespace = "envoy-gateway-system";
in {
  den.aspects.k8s.envoy-gateway = {
    includes = [den.aspects.services.k3s];

    nixos.cosmos.k8s.isolation.envoy-gateway = {
      inherit namespace;
      # Mesh only: gaia's connections carry a PROXY header a LAN device could forge.
      overlay.tcp = [8443 8444];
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

          # gaia dials 8121 over the mesh; mesh devices use endeavour's :443.
          envoyProxies.edge.spec.provider = {
            type = "Kubernetes";
            kubernetes.envoyService = {
              type = "NodePort";
              externalTrafficPolicy = "Local";
              patch = {
                type = "StrategicMerge";
                value.spec.ports = [
                  {
                    port = 8443;
                    nodePort = edge.tlsPort;
                  }
                  {
                    port = 8444;
                    nodePort = 443;
                  }
                ];
              };
            };
          };

          gateways.edge.spec = {
            gatewayClassName = "envoy";
            listeners = [
              # gaia's visitors, passed through unopened to the app's own TLS.
              {
                name = "tls";
                port = 8443;
                protocol = "TLS";
                tls.mode = "Passthrough";
                allowedRoutes.namespaces.from = "All";
              }
              # Mesh devices, straight to endeavour's :443.
              {
                name = "mesh";
                port = 8444;
                protocol = "TLS";
                tls.mode = "Passthrough";
                allowedRoutes.namespaces.from = "All";
              }
            ];
          };

          clientTrafficPolicies.edge-tls.spec = {
            targetRefs = [
              {
                group = "gateway.networking.k8s.io";
                kind = "Gateway";
                name = "edge";
                sectionName = "tls";
              }
            ];
            proxyProtocol = {};
          };
        };
      };
    };
  };
}
