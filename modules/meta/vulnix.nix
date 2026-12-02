# vulnix — `nix run .#vulnix-fleet [-- <host>…]`: scans each host's runtime closure for NVD CVEs.
{
  config,
  lib,
  ...
}: let
  hosts = lib.attrNames (lib.mergeAttrsList (lib.attrValues config.den.hosts));
in {
  perSystem = {pkgs, ...}: {
    packages.vulnix-fleet = pkgs.writeShellApplication {
      name = "vulnix-fleet";
      # No nix: it uses the system nix, its remote builder and caches.
      runtimeInputs = [pkgs.vulnix pkgs.git];
      text = ''
        root=$(git rev-parse --show-toplevel)
        [ "$#" -gt 0 ] || set -- ${lib.escapeShellArgs hosts}

        status=0
        for host in "$@"; do
          echo "building $host" >&2
          if ! system=$(nix build --no-link --print-out-paths "$root#nixosConfigurations.$host.config.system.build.toplevel"); then
            status=3
            continue
          fi

          # --closure: what the host runs; the default scans the build closure (compilers, bootstrap) too.
          # Needs each path's .drv, so it only works where the flake was evaluated, never on a deployed host.
          printf '\n=== %s\n' "$host"
          rc=0
          vulnix --closure --whitelist ${./_vulnix-whitelist.toml} "$system" || rc=$?
          case $rc in
            0 | 1) ;;
            2) [ "$status" -eq 3 ] || status=2 ;;
            *) status=3 ;;
          esac
        done
        exit "$status"
      '';
    };
  };
}
