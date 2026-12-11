# static-volume — a static local PV on an existing host path and the PVC bound to it, as nixidy resources.
let
  node = import ./node.nix;
in rec {
  # The path is in the name: a PV's local.path and a PVC's volumeName are immutable,
  # and the test-to-live switch changes the path.
  claimName = name: vol: path: "${name}-${vol}-${builtins.substring 0 8 (builtins.hashString "sha256" path)}";

  resources = claim: path: size: {
    persistentVolumes.${claim}.spec = {
      capacity.storage = size;
      accessModes = ["ReadWriteOnce"];
      persistentVolumeReclaimPolicy = "Retain";
      storageClassName = "static";
      local.path = path;
      nodeAffinity.required.nodeSelectorTerms = [
        {
          matchExpressions = [
            {
              key = "kubernetes.io/hostname";
              operator = "In";
              values = [node.name];
            }
          ];
        }
      ];
    };

    persistentVolumeClaims.${claim}.spec = {
      storageClassName = "static";
      accessModes = ["ReadWriteOnce"];
      resources.requests.storage = size;
      volumeName = claim;
    };
  };

  # A volume for an app and its claim name: `{ claim; resources; }`.
  mk = name: vol: path: let
    claim = claimName name vol path;
  in {
    inherit claim;
    resources = resources claim path "1Ti";
  };
}
