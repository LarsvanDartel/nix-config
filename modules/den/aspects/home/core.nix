# home.core — home baseline: cosmos.user/impermanence options, nix settings, sops.
{inputs, ...}: {
  den.aspects.home.core.homeManager = {
    config,
    lib,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) str nullOr listOf coercedTo attrsOf bool submodule;
  in {
    imports = [inputs.sops-nix.homeManagerModules.sops];

    options.sops.secrets = lib.mkOption {
      type = attrsOf (submodule {
        options.generate = import ../core/_sops-generate.nix {inherit lib;};
      });
    };

    options.cosmos = {
      user = {
        name = mkOption {
          type = nullOr str;
          default = config.home.username;
        };
        home = mkOption {
          type = str;
          default = config.home.homeDirectory;
        };
      };

      security.sops.sopsFolder = mkOption {
        type = str;
        default = builtins.toString inputs.nix-secrets + "/users";
      };

      system.impermanence = {
        active = mkOption {
          type = bool;
          default = false;
          internal = true;
        };
        persist = {
          files = mkOption {
            type = listOf (coercedTo str (f: {file = f;}) (attrsOf str));
            default = [];
          };
          directories = mkOption {
            type = listOf (coercedTo str (d: {directory = d;}) (attrsOf str));
            default = [];
          };
        };
      };
    };

    config = {
      programs.home-manager.enable = true;

      cosmos.system.impermanence.persist.directories = [".local/share/nix"];

      nix.settings = {
        # Plain `substituters` would replace the system list (dropping attic), not extend it.
        extra-substituters = ["https://nix-community.cachix.org"];
        extra-trusted-public-keys = [
          "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
        ];
        experimental-features = ["nix-command" "flakes"];
        warn-dirty = false;
        use-xdg-base-directories = true;
      };

      sops = {
        age.keyFile = "/home/${config.home.username}/.config/sops/age/keys.txt";
        defaultSopsFile = "${config.cosmos.security.sops.sopsFolder}/${config.home.username}.yaml";
        validateSopsFiles = !(inputs.nix-secrets.stub or false);
      };
    };
  };
}
