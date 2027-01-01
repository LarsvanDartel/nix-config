# services.clat — IPv4 for programs on a host that joined the home LAN without it: clatd, through services.nat64 on endeavour.
{inputs, ...}: let
  inherit (import ../core/_networks.nix {inherit inputs;}) nat64Prefix;
in {
  # See docs/src/networking.md#ipv6-only-devices.
  den.aspects.services.clat.nixos = {
    lib,
    pkgs,
    ...
  }: let
    # Runs only where endeavour's NAT64 route exists and IPv4 does not. Started too early, clatd
    # fails or takes another interface's address; elsewhere it would fail on every connect.
    needed = pkgs.writeShellApplication {
      name = "clat-needed";
      runtimeInputs = with pkgs; [coreutils gnugrep gnused iproute2];
      text = ''
        for _ in {1..20}; do
          if ip -4 route show default | grep -q .; then
            echo "This network has IPv4."
            exit 1
          fi
          dev=$(ip -6 route show ${nat64Prefix} | sed -n 's/.* dev \([^ ]*\).*/\1/p' | head -n1)
          if [ -n "$dev" ] && ip -6 -o address show dev "$dev" scope global -tentative | grep -q .; then
            exit 0
          fi
          sleep 1
        done
        echo "No route to ${nat64Prefix}: not at home, or endeavour is down."
        exit 1
      '';
    };

    # clatd moves the `local` rule from priority 0 to 1, behind eduvpn-mesh-priority's rule for the mesh
    # prefix: packets to our own mesh address would be forwarded. It only needs that for `shared`.
    keepLocalFirst = pkgs.writeShellScript "clat-local-rule" ''
      ${pkgs.iproute2}/bin/ip -6 rule add priority 0 lookup local 2>/dev/null || true
    '';
  in {
    services.clatd = {
      enable = true;
      # Replaced below: it waits for the restart, and also runs for virtual interfaces.
      enableNetworkManagerIntegration = false;
      settings = {
        plat-prefix = nat64Prefix;
        # Not the default, `shared`: that can pick the mesh address, whose replies never come back.
        clat-v6-addr = "derived";
        script-up = "${keepLocalFirst}";
      };
    };

    systemd.services.clatd.serviceConfig.ExecCondition = lib.getExe needed;

    networking.networkmanager.dispatcherScripts = [
      {
        source = pkgs.writeShellScript "restart-clatd" ''
          [ "$2" = up ] || [ "$2" = down ] || exit 0
          [ -e "/sys/class/net/$1/device" ] || exit 0
          exec ${pkgs.systemd}/bin/systemctl restart --no-block clatd.service
        '';
      }
    ];
  };
}
