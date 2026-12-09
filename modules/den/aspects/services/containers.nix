# services.containers — rootful docker, socket-activated, with rootless podman alongside.
{...}: {
  den.aspects.services.containers.nixos = {...}: {
    # The docker group is root-equivalent; rootful because bind-mounted dev stacks need host and container uids to match.
    cosmos.user.extraGroups = ["docker" "podman" "kvm"];
    cosmos.system.impermanence.persist.directories = ["/var/lib/docker"];
    boot.kernelModules = ["kvm-intel"];
    virtualisation = {
      containers.enable = true;
      docker = {
        enable = true;
        enableOnBoot = false;
      };
      podman = {
        enable = true;
        defaultNetwork.settings.dns_enabled = true;
      };
    };
  };
}
