# services.minecraft — Minecraft servers on nix-minecraft.
{
  den,
  inputs,
  ...
}: {
  tack.inputs.nix-minecraft = {
    url = "github:Infinidoge/nix-minecraft";
    group = "services";
  };

  # The packwiz packs (pkgs.modpacks.<pack>), released apart from the fleet. HTTPS (the knot: shorturl),
  # not git@knot: keyless builds (spindle CI) have no SSH credential.
  tack.inputs.modpacks = {
    url = "knot:did:plc:lz6wnhglzbatsbxadexhf3bx";
    group = "own";
  };

  nixpkgs.overlays = [
    inputs.nix-minecraft.overlays.default
    inputs.modpacks.overlays.default
  ];

  den.aspects.services.minecraft = {
    includes = [den.aspects.services.netbird.client];

    nixos = {
      config,
      lib,
      ...
    }: let
      inherit (lib.attrsets) attrValues mapAttrs mapAttrs' nameValuePair;
      inherit (lib.options) mkOption;
      inherit (lib.types) attrsOf bool ints nullOr oneOf package port str submodule;

      cfg = config.cosmos.services.minecraft;

      aikarFlags = heapGiB: let
        large = heapGiB >= 12;
      in
        [
          "-Xms${toString heapGiB}G"
          "-Xmx${toString heapGiB}G"
          "-XX:+UseG1GC"
          "-XX:+ParallelRefProcEnabled"
          "-XX:MaxGCPauseMillis=200"
          "-XX:+UnlockExperimentalVMOptions"
          "-XX:+DisableExplicitGC"
          "-XX:+AlwaysPreTouch"
          "-XX:G1HeapWastePercent=5"
          "-XX:G1MixedGCCountTarget=4"
          "-XX:G1MixedGCLiveThresholdPercent=90"
          "-XX:G1RSetUpdatingPauseTimePercent=5"
          "-XX:SurvivorRatio=32"
          "-XX:+PerfDisableSharedMem"
          "-XX:MaxTenuringThreshold=1"
        ]
        ++ (
          if large
          then [
            "-XX:G1NewSizePercent=40"
            "-XX:G1MaxNewSizePercent=50"
            "-XX:G1HeapRegionSize=16M"
            "-XX:G1ReservePercent=15"
            "-XX:InitiatingHeapOccupancyPercent=20"
          ]
          else [
            "-XX:G1NewSizePercent=30"
            "-XX:G1MaxNewSizePercent=40"
            "-XX:G1HeapRegionSize=8M"
            "-XX:G1ReservePercent=20"
            "-XX:InitiatingHeapOccupancyPercent=15"
          ]
        );
    in {
      imports = [inputs.nix-minecraft.nixosModules.minecraft-servers];

      options.cosmos.services.minecraft = {
        dataDir = mkOption {
          type = str;
          default = "/tank/minecraft";
          description = ''
            Where the worlds live, one subdirectory per server. Must be a mount point; servers refuse to start otherwise.
            Not in persist.directories: see docs/src/notes/services-minecraft.md#data-directory.
          '';
        };

        servers = mkOption {
          default = {};
          description = "Servers to run, keyed by name.";
          type = attrsOf (submodule {
            options = {
              deferRestart = mkOption {
                type = bool;
                default = false;
                description = ''
                  Stage configuration changes until the server next stops on its own, instead of restarting it on deploy.
                  Turn off once the change has landed. See docs/src/notes/services-minecraft.md#deferred-restarts.
                '';
              };

              port = mkOption {
                type = port;
                default = 25565;
                description = "TCP listener, and the port gaia publishes; a second server needs its own netbird-service entry.";
              };

              heapGiB = mkOption {
                type = ints.positive;
                default = 6;
                description = "JVM heap, fixed (-Xms == -Xmx); the heap is the bound, so no MemoryMax.";
              };

              package = mkOption {
                type = package;
                example = "pkgs.neoforgeServers.neoforge-1_21_1-21_1_259";
                description = ''
                  Server jar; its Minecraft and loader versions must match the modpack's pack.toml `[versions]`.
                  Pin a fully versioned alias: bare aliases resolve to prereleases.
                '';
              };

              modpack = mkOption {
                type = nullOr package;
                default = null;
                example = "pkgs.modpacks.create.server";
                description = ''
                  A pack's server tree (`pkgs.modpacks.<pack>.server`), or null for no mods. Must match `package`.
                  See docs/src/notes/services-minecraft.md#modpacks.
                '';
              };

              motd = mkOption {
                type = str;
                default = "lvdar.nl";
                description = "Line shown in the client's server list.";
              };

              whitelist = mkOption {
                type = attrsOf str;
                default = {};
                example = {lvdar = "00000000-0000-0000-0000-000000000000";};
                description = "Player name → UUID, enforced: an empty whitelist means nobody can join.";
              };

              operators = mkOption {
                type = attrsOf str;
                default = {};
                description = "Player name → UUID, granted permission level 4.";
              };

              serverProperties = mkOption {
                type = attrsOf (oneOf [bool ints.unsigned str]);
                default = {};
                example = {
                  difficulty = "hard";
                  max-players = 10;
                };
                description = "Extra server.properties entries, merged over the aspect's security defaults below.";
              };
            };
          });
        };
      };

      config = {
        services.minecraft-servers = {
          enable = true;
          eula = true;
          inherit (cfg) dataDir;

          # Mesh exposure only; no game server on endeavour's LAN interface.
          openFirewall = false;

          # systemd-socket, not tmux: under tmux stdout never reaches the journal (loki, failure alerts).
          # Console: echo 'cmd' > /run/minecraft/<name>.stdin
          managementSystem = {
            tmux.enable = false;
            systemd-socket.enable = true;
          };

          servers =
            mapAttrs (_: s: {
              enable = true;
              inherit (s) package whitelist;

              jvmOpts = aikarFlags s.heapGiB;

              operators = mapAttrs (_: uuid: {inherit uuid;}) s.operators;

              symlinks = lib.optionalAttrs (s.modpack != null) {
                mods = "${s.modpack}/mods";
              };

              files = lib.optionalAttrs (s.modpack != null) (lib.genAttrs
                (lib.remove "mods" (s.modpack.topLevel or []))
                (entry: "${s.modpack}/${entry}"));

              serverProperties =
                {
                  server-port = s.port;
                  inherit (s) motd;

                  # enforce-whitelist kicks online players removed from the
                  # list; without it the whitelist only gates new joins.
                  white-list = true;
                  enforce-whitelist = true;
                  online-mode = true;

                  enable-rcon = false;

                  # Legacy UDP query: a reflection amplification source.
                  enable-query = false;
                }
                // s.serverProperties;
            })
            cfg.servers;
        };

        systemd.services =
          mapAttrs' (name: s:
            nameValuePair "minecraft-server-${name}" {
              # Upstream's createHome would otherwise put worlds on the root subvolume, which impermanence wipes.
              unitConfig.AssertPathIsMountPoint = cfg.dataDir;

              # mkForce: upstream defines this as `!conf.enableReload`. Nested, not at aspect top level,
              # where mkForce recurses under facter (see hosts/pioneer.nix).
              restartIfChanged = lib.mkForce (!s.deferRestart);
            })
          cfg.servers;

        cosmos.services.netbird.client.exposedPorts =
          map (s: s.port) (attrValues cfg.servers);
      };
    };
  };
}
