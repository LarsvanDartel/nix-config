# _genix — genix's teammachine-iso pointed at the self-hosted judge and docs; the base of contest-desktop.
{
  inputs,
  lib,
}: let
  # The self-hosted judge (k8s/domjudge.nix on endeavour). Trailing slash: submit
  # concatenates "api/..." to it verbatim.
  djUrl = "https://judge.lvdar.nl/";
  # The judge languages' docs (k8s/kiwix.nix on endeavour), behind the same kanidm login.
  docsDomain = "devdocs.lvdar.nl";
  # gaia's public addresses, the edge for the judge and its kanidm login. The contest firewall and
  # undertow-turn pin them, so a new gaia address must be updated here.
  edgeAddress = "46.225.18.220";
  edgeAddress6 = (import ../core/_networks.nix {inherit inputs lib;}).gaiaAddress6;

  upstream = inputs.genix.nixosConfigurations.teammachine-iso;
in {
  inherit edgeAddress edgeAddress6;

  # The evaluated genix config: these overrides, then `modules`.
  extend = modules:
    (lib.warnIf (lib.versionAtLeast upstream.config.home-manager.users.team.home.stateVersion "26.05")
      "services/_genix.nix: genix's team user is on HM stateVersion >= 26.05, so the zsh dotDir warning no longer fires; delete the dotDir pin"
      (upstream.extendModules {
        # dj_url is a specialArg, not an option: the NixOS value reaches only the greeter, and the
        # HM tools read it through home-manager.extraSpecialArgs, so override both.
        specialArgs.dj_url = djUrl;
        modules =
          [
            {home-manager.extraSpecialArgs.dj_url = djUrl;}
            {
              # genix's team user trips HM's zsh dotDir warning, fatal under abort-on-warn.
              # Pinning the legacy default leaves the system unchanged.
              home-manager.users.team = {
                config,
                lib,
                ...
              }: {
                programs.zsh.dotDir = lib.mkDefault config.home.homeDirectory;
              };
            }
            {
              # genix's DevDocs bookmark (docs.gehack.nl) only resolves on the
              # TU/e contest network; point it at the self-hosted docs.
              home-manager.users.team.programs.firefox.policies.Bookmarks = lib.mkForce [
                {
                  Title = "DOMjudge";
                  URL = djUrl;
                  Placement = "toolbar";
                }
                {
                  Title = "DevDocs";
                  URL = "https://${docsDomain}";
                  Placement = "toolbar";
                }
              ];
            }
          ]
          ++ modules;
      }))
    .config;
}
