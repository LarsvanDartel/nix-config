# target — where the rendered manifests live: nixidy.target, and the root Application k3s deploys.
{
  # The DID is the knot's repository id for nix-config, as in deploy-drift.repository.
  repository = "https://knot.lvdar.nl/did:plc:a3erncqfgkcxu3yl6fpjfmwf";
  branch = "main";
  rootPath = "./manifests/prod";
}
