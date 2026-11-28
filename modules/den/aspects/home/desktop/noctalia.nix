# home.noctalia — the noctalia v5 shell; body in ./_noctalia/home.nix.
{
  inputs,
  cosmosStyling,
  ...
}: {
  # Public HTTPS like home.wallpapers: keyless builds (spindle CI) have no SSH credential.
  tack.inputs.noctalia-netbird = {
    url = "knot:did:plc:cqv2kfof3l53jrrzj553e6fb";
    type = "fetch";
    group = "own";
  };

  den.aspects.home.noctalia.homeManager = import ./_noctalia/home.nix {inherit inputs cosmosStyling;};
}
