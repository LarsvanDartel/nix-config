# services.waydroid — Android apps in a Waydroid container, with waydroid-helper for GApps and ARM translation.
{...}: {
  den.aspects.services.waydroid = {
    nixos = {pkgs, ...}: {
      virtualisation.waydroid = {
        enable = true;
        # waydroid-net.sh prefers iptables-legacy, and the kernel lacks NETFILTER_XTABLES_LEGACY.
        package = pkgs.waydroid-nftables;
      };

      environment.systemPackages = [pkgs.waydroid-helper];
      # waydroid-helper's root mount service is D-Bus activated; the units come from the package.
      systemd.packages = [pkgs.waydroid-helper];
      services.dbus.packages = [pkgs.waydroid-helper];

      cosmos.system.impermanence.persist.directories = ["/var/lib/waydroid"];
    };

    provides.to-users.homeManager = {...}: {
      cosmos.system.impermanence.persist.directories = [".local/share/waydroid"];
    };
  };
}
