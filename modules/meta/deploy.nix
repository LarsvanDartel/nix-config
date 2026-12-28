# deploy — deploy-rs nodes for the hosts with the `deploy` fact, deployed by hand from voyager with magic rollback.
{
  inputs,
  config,
  lib,
  ...
}: let
  deployed = lib.filterAttrs (_: host: host.deploy) (lib.mergeAttrsList (lib.attrValues config.den.hosts));
  defaultTargets = lib.concatMapStringsSep " " (name: ".#${name}") (lib.attrNames (lib.filterAttrs (_: host: host.deployByDefault) deployed));
in {
  tack.inputs.deploy-rs = {
    url = "github:serokell/deploy-rs";
    group = "infra";
  };

  flake.deploy.nodes =
    lib.mapAttrs (name: host: {
      hostname = host.deployAddress;

      # Not :22 — NetBird redirects the mesh address's :22 to its own
      # key-less SSH server; OpenSSH listens on :2222 (core.ssh).
      sshOpts = ["-p" "2222"];

      profiles.system = {
        user = "root";
        # The local username only exists on voyager; core.ssh permits root.
        sshUser = "root";
        magicRollback = true;
        # Generous: pioneer's SD-card activation outlasts the 240 s / 30 s defaults, and a rollback
        # then leaves the new system running under the old profile.
        activationTimeout = 1200;
        confirmTimeout = 120;
        # endeavour is the builder: building in place skips the copy to voyager and back.
        # The Pi would build its uncached rpi kernel for ~a day and OOM.
        remoteBuild = name == "endeavour";
        path = inputs.deploy-rs.lib.${host.system}.activate.nixos config.flake.nixosConfigurations.${name};
      };
    })
    deployed;

  # Only deployByDefault servers: pioneer's aarch64 closure would make every `nix flake check` slow.
  flake.checks =
    lib.mapAttrs
    (system: deployLib:
      deployLib.deployChecks (config.flake.deploy
        // {nodes = lib.filterAttrs (name: _: deployed.${name}.deployByDefault) config.flake.deploy.nodes;}))
    inputs.deploy-rs.lib;

  # deploy-rs from the lock: the nodes' `activate` comes from this input and must match the CLI.
  # Bare: only deployByDefault servers. --skip-checks: `nix flake check` re-evaluates every host.
  perSystem = {
    inputs',
    pkgs,
    ...
  }: {
    make-shells.default.packages = [
      (pkgs.writeShellApplication {
        name = "deploy";
        text = let
          deploy-rs = lib.getExe' inputs'.deploy-rs.packages.deploy-rs "deploy";
        in ''
          before=() after=() seen=0
          for arg in "$@"; do
            if [[ $seen -eq 1 ]]; then
              after+=("$arg")
            elif [[ $arg == "--" ]]; then
              seen=1
            else
              before+=("$arg")
            fi
          done

          targets=0
          for arg in "''${before[@]}"; do
            case "$arg" in
              .* | *"#"* | --targets) targets=1 ;;
            esac
          done
          if [[ $targets -eq 0 ]]; then
            before+=(--targets ${defaultTargets})
          fi

          # Forward internal-json so rom's pipe mode can draw the eval, check
          # and build phases; the final `nix copy` to the target stays plain.
          if [[ -t 2 ]] && command -v rom > /dev/null; then
            set +e
            ${deploy-rs} --skip-checks "''${before[@]}" -- "''${after[@]}" --log-format internal-json 2>&1 | rom
            # deploy-rs's status, not rom's, is the deploy's status.
            exit "''${PIPESTATUS[0]}"
          fi
          exec ${deploy-rs} --skip-checks "''${before[@]}" -- "''${after[@]}"
        '';
      })
    ];
  };
}
