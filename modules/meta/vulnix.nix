# vulnix — `nix run .#vulnix-fleet [-- <host>…]`: scans each host's runtime closure for NVD CVEs.
{
  config,
  lib,
  ...
}: let
  hosts = lib.attrNames (lib.mergeAttrsList (lib.attrValues config.den.hosts));
in {
  perSystem = {pkgs, ...}: let
    vulnix =
      lib.warnIf (pkgs.vulnix.version != "1.12.5") ''
        modules/meta/vulnix.nix: nixpkgs' vulnix is now ${pkgs.vulnix.version}.
        Check whether it reads patches from __structuredAttrs drvs; delete _vulnix-structured-patches.patch or bump this guard.
      ''
      (pkgs.vulnix.overridePythonAttrs (old: {
        patches = (old.patches or []) ++ [./_vulnix-structured-patches.patch];
      }));
  in {
    packages.vulnix-fleet = pkgs.writeShellApplication {
      name = "vulnix-fleet";
      # No nix: it uses the system nix, its remote builder and caches.
      runtimeInputs = [vulnix pkgs.git];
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
          # Without --show-whitelisted vulnix exits 0 or 2; 1 is a crash, 2 with no report a bad whitelist.
          rc=0
          report=$(vulnix --closure --whitelist ${./_vulnix-whitelist.toml} "$system") || rc=$?
          printf '%s\n' "$report"
          case $rc in
            0) ;;
            2) if [ -n "$report" ]; then [ "$status" -eq 3 ] || status=2; else status=3; fi ;;
            *) status=3 ;;
          esac
        done
        exit "$status"
      '';
    };
  };
}
