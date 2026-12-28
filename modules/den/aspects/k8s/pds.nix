# k8s.pds — the single-user ATProto Personal Data Server, on endeavour's k3s.
{den, ...}: let
  stage = "live";
  live = stage == "live";

  edge = import ./_edge.nix;

  # The PDS's own name is its DID's domain, so the test instance keeps it too.
  hostname = "pds.lvdar.nl";
  domain =
    if live
    then hostname
    else edge.testDomain "pds";

  # The owner of the data on the host; pinned once the NixOS service is gone.
  uid = 963;
  gid = 962;
  port = 3000;
  dataDir = "/persist/var/lib/pds";
in {
  den.aspects.k8s.pds = {
    includes = [den.aspects.services.k3s];

    # Ungated: XRPC clients carry their own tokens and can't follow a NetBird 302 to kanidm.
    netbird-service = {host, ...}: {
      pds = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {lib, ...}: {
      users = lib.mkIf live {
        users.pds = {
          isSystemUser = true;
          inherit uid;
          group = "pds";
        };
        groups.pds.gid = gid;
      };

      cosmos.k8s = {
        # PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX proves control of the DID and cannot be regenerated.
        secrets.pds.pds.data = {
          PDS_JWT_SECRET = {
            key = "pds/jwt-secret";
            generate = {
              rule = "hex";
              length = 16;
            };
          };
          PDS_ADMIN_PASSWORD = {
            key = "pds/admin-password";
            generate = {
              rule = "hex";
              length = 16;
            };
          };
          PDS_PLC_ROTATION_KEY_K256_PRIVATE_KEY_HEX.key = "pds/plc-rotation-key";
        };

        isolation.pds = {
          edge = [port];
          internet = true;
        };

        applications.pds = {
          templates.webApp.pds = {
            image = "ghcr.io/bluesky-social/pds:0.4.600";
            inherit port;
            hostnames = [domain];
            runAs = {inherit uid gid;};
            envFrom = ["pds"];
            volumes.data = {
              path =
                if live
                then dataDir
                else "/tank/k8s-test/pds/data";
              mountPath = "/pds";
            };
            # The installer's defaults, as services.bluesky-pds sets them.
            env = {
              PDS_HOSTNAME = hostname;
              PDS_PORT = toString port;
              PDS_DATA_DIRECTORY = "/pds";
              PDS_BLOBSTORE_DISK_LOCATION = "/pds/blocks";
              PDS_BLOB_UPLOAD_LIMIT = "314572800";
              PDS_DID_PLC_URL = "https://plc.directory";
              PDS_BSKY_APP_VIEW_URL = "https://api.bsky.app";
              PDS_BSKY_APP_VIEW_DID = "did:web:api.bsky.app";
              PDS_REPORT_SERVICE_URL = "https://mod.bsky.app";
              PDS_REPORT_SERVICE_DID = "did:plc:ar7c4by46qjdydhdevvrndac";
              PDS_CRAWLERS = "https://bsky.network";
              PDS_INVITE_REQUIRED = "true";
              PDS_RATE_LIMITS_ENABLED = "true";
              LOG_ENABLED = "true";
            };
          };

          resources.deployments.pds.spec.template.spec.priorityClassName = "critical-apps";
        };
      };
    };
  };
}
