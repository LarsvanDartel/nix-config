# k8s.prowlarr — indexer manager feeding the other *arrs their searches, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;

  # The owner of the state dir on the host; pinned now that no NixOS module declares it. The image's init drops to these.
  uid = 987;
  mediaGid = 987;
  port = 9696;
in {
  den.aspects.k8s.prowlarr = {
    includes = [
      den.aspects.services.k3s
      den.aspects.services.arr
    ];

    # Gated: the *arrs have API keys only, no login; this identity gate is their only auth.
    netbird-service = {host, ...}: {
      prowlarr.targets = edge.targets {inherit host;};
    };

    kanidm-provision = import ../services/_netbird-groups.nix "netbird-prowlarr";

    nixos = {
      users.users.prowlarr = {
        isSystemUser = true;
        inherit uid;
        group = "media";
      };

      cosmos.k8s.applications.prowlarr = {
        templates.webApp.prowlarr = {
          image = "lscr.io/linuxserver/prowlarr:3.1.0.5799-ls173";
          inherit port;
          hostnames = ["prowlarr.lvdar.nl"];

          env = {
            PUID = toString uid;
            PGID = toString mediaGid;
            TZ = "Europe/Amsterdam";
            PROWLARR__LOG__ANALYTICSENABLED = "false";
          };

          volumes.config = {
            path = "/persist/var/lib/arr/prowlarr";
            mountPath = "/config";
          };
        };

        # The host-side *arrs call prowlarr here, over the mesh address, until they move too.
        resources.services.prowlarr-host.spec = {
          type = "NodePort";
          externalTrafficPolicy = "Local";
          selector."app.kubernetes.io/name" = "prowlarr";
          ports.http = {
            inherit port;
            targetPort = port;
            nodePort = port;
          };
        };
      };
    };
  };
}
