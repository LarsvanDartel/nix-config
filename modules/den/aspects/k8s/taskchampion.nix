# k8s.taskchampion — the Taskwarrior 3 sync server (upstream chart), on endeavour's k3s.
{den, ...}: let
  stage = "live";

  charts = import ./_nixidy/charts.nix;
  static = import ./_nixidy/static-volume.nix;

  data = static.mk "taskchampion" "data" (
    if stage == "live"
    then "/persist/var/lib/taskchampion-sync-server"
    else "/tank/k8s-test/taskchampion/data"
  );
in {
  den.aspects.k8s.taskchampion = {
    includes = [den.aspects.services.k3s];

    nixos.cosmos.k8s = {
      # TaskChampion's only authentication; one id (the chart takes a comma-separated list).
      secrets.taskchampion.taskchampion.data.client-ids = {
        key = "taskwarrior/client-id";
        file = "common";
      };

      # No route: clients sync over the NodePort. The client id (sops) is the allow-list.
      isolation.taskchampion.mesh.tcp = [8080];

      applications.taskchampion = {lib, ...}: {
        helm.releases.taskchampion-sync-server = {
          chart = lib.helm.downloadHelmChart charts.taskchampion;
          values = {
            image.tag = "0.7.0";
            clientIdSecret = "taskchampion";
            sqlite = {
              enabled = true;
              existingPV = data.claim;
            };
            # The chart runs uid 1092; fsGroup is the data's group on the host, so the owner stays.
            securityContext = {
              fsGroup = 952;
              seccompProfile.type = "RuntimeDefault";
            };
          };
        };

        resources = lib.recursiveUpdate data.resources {
          deployments.taskchampion-sync-server.spec.template.spec.hostUsers = false;
          # The old port over the mesh, which voyager's taskwarrior syncs against (hosts/voyager.nix).
          services.taskchampion-sync-server.spec = {
            type = lib.mkForce "NodePort";
            externalTrafficPolicy = "Local";
            ports.http.nodePort = 10222;
          };
        };
      };
    };
  };
}
