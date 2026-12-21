# core.sops — sops-nix + per-host secrets, user password, age key ownership.
{inputs, ...}: {
  tack.inputs = {
    sops-nix = {
      url = "github:mic92/sops-nix";
      group = "system";
    };
    nix-secrets = {
      url = "git+ssh://git@github.com/LarsvanDartel/nix-secrets.git";
      group = "own";
    };
  };

  den.aspects.core.sops.nixos = {
    config,
    lib,
    ...
  }: let
    inherit (lib.strings) optionalString;
    inherit (lib.options) mkOption;
    inherit (lib.types) attrsOf str submodule;

    root = builtins.toString inputs.nix-secrets;
    sopsFolder = root + "/hosts";
    active = config.cosmos.system.impermanence.active;
    userName = config.cosmos.user.name;
    passwordPath = config.sops.secrets."users/${userName}/hashed-password".path;
  in {
    imports = [inputs.sops-nix.nixosModules.sops];

    options = {
      sops.secrets = mkOption {
        type = attrsOf (submodule {
          options.generate = import ./_sops-generate.nix {inherit lib;};
        });
      };

      cosmos.security.sops = {
        root = mkOption {
          type = str;
          readOnly = true;
          default = root;
          description = "The nix-secrets checkout the sops files come from.";
        };
        commonFile = mkOption {
          type = str;
          readOnly = true;
          default = "${root}/hosts/common/secrets.yaml";
          description = "The sops file shared by hosts that use the same key.";
        };
      };
    };

    config = {
      sops = {
        defaultSopsFile = "${sopsFolder}/${config.networking.hostName}/secrets.yaml";
        # The keyless CI stub has no sops files to check.
        validateSopsFiles = !(inputs.nix-secrets.stub or false);

        # Post-quantum identity (age-keygen -pq). sshKeyPaths stays empty: sops-nix defaults it to the
        # ed25519 host key, a classical recipient.
        age.keyFile = "${optionalString active "/persist"}/etc/sops-nix/key.txt";
        age.sshKeyPaths = [];

        secrets = {
          "user-age-key" = {
            owner = userName;
            inherit (config.users.users.${userName}) group;
            path = "/home/${userName}/.config/sops/age/keys.txt";
          };
          # nixos is the servers' shared user; lvdar exists only on voyager.
          "users/${userName}/hashed-password" = {
            sopsFile = lib.mkIf (userName == "nixos") config.cosmos.security.sops.commonFile;
            neededForUsers = true;
            generate = {
              rule = "prompt";
              description = "yescrypt hash: mkpasswd -m yescrypt";
            };
          };
        };
      };

      users.users.${userName}.hashedPasswordFile = passwordPath;
      users.users.root.hashedPasswordFile = passwordPath;

      # sops-install-secrets creates missing parents of the key's path as root.
      systemd.tmpfiles.settings.sops-age-key = let
        inherit (config.users.users.${userName}) name group home;
        dir = mode: {
          d = {
            user = name;
            inherit group mode;
          };
        };
      in {
        "${home}/.config" = dir "0755";
        "${home}/.config/sops" = dir "0700";
        "${home}/.config/sops/age" = dir "0700";
      };
    };
  };
}
