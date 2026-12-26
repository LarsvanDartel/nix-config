# tack — renders the modules' `tack.*` declarations into .tack/pins.toml; relock with `nix run .#write-tack`.
{
  config,
  inputs,
  lib,
  ...
}: let
  inherit (lib) mkOption types;

  pins = config.tack.settings // {inherit (config.tack) inputs;};
in {
  options.tack = {
    inputs = mkOption {
      type = types.lazyAttrsOf (types.submodule {
        freeformType = types.attrsOf types.anything;
        options.url = mkOption {type = types.str;};
      });
      default = {};
      description = "`[inputs.<name>]` tables of .tack/pins.toml, declared next to the module that uses them.";
    };

    settings = mkOption {
      type = types.attrsOf types.anything;
      default = {};
      description = "The other tables of .tack/pins.toml: `[shorturls]`, `[all_follow]`, `[groups.<name>]`.";
    };
  };

  config = {
    tack = {
      inputs.tack = {
        # main, not release tags: releases lag the resolver fixes this tree needs (lock follows paths).
        url = "github:manic-systems/tack";
        group = "infra";
        # stylix's base16.nix takes nixpkgs without declaring it; the resolver only passed declared inputs.
        patches = ["patches/tack/implicit-inputs.patch"];
      };

      settings = {
        shorturls.knot = "git+https://knot.lvdar.nl/{path}";
        # From `tack dedup`; a target with no pin of its own is locked from the newest copy in the tree.
        all_follow = {
          nixpkgs = "nixpkgs";
          home-manager = "home-manager";
          disko = "disko";
          flake-parts = "flake-parts";
          nur = "nur";
          sops-nix = "sops-nix";
          treefmt-nix = "treefmt-nix";
          pre-commit-hooks = ["git-hooks" "pre-commit"];
          crane = "crane";
          flake-compat = "flake-compat";
          nixpkgs-lib = "nixpkgs-lib";
          rust-overlay = "rust-overlay";
          systems = "default";
        };
      };
    };

    perSystem = {
      inputs',
      pkgs,
      ...
    }: let
      generated = (pkgs.formats.toml {}).generate "pins.toml" pins;
      committed = builtins.fromTOML (builtins.readFile "${inputs.self}/.tack/pins.toml");
    in {
      packages.write-tack = pkgs.writeShellApplication {
        name = "write-tack";
        meta.description = "Render .tack/pins.toml from the tack.* options, sync the resolver, then `tack update` with the given arguments.";
        runtimeInputs = [inputs'.tack.packages.tack pkgs.git];
        text = ''
          cd "$(git rev-parse --show-toplevel)"
          export TACK_NIX_CONF_TOKENS=1
          {
            echo "# Generated from the modules' tack.* options by \`nix run .#write-tack\`; do not edit."
            cat ${generated}
          } >.tack/pins.toml
          # The resolver must match the tack that writes the lock; a no-op when it already does.
          tack init --resolver
          exec tack update "$@"
        '';
      };

      checks.check-pins = pkgs.runCommand "check-pins" {} (
        if committed == pins
        then "touch $out"
        else ''
          echo ".tack/pins.toml differs from the tack.* options: run nix run .#write-tack" >&2
          exit 1
        ''
      );
    };
  };
}
