# hardware.displaylink — DisplayLink (evdi) USB docks; the driver zip is prefetched by hand (docs/src/hosts.md#hardware).
{...}: {
  den.aspects.hardware.displaylink.nixos = {...}: {
    # Not X11-only: nixpkgs' displaylink module (evdi, udev rule, dlm service) keys on this list.
    services.xserver.videoDrivers = ["displaylink" "modesetting"];
  };
}
