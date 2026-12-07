# desktop.umbriel — NixOS body of the umbriel aspect: compositor and greeter entry.
{}: {
  config,
  pkgs,
  ...
}: {
  programs.umbriel.enable = true;

  cosmos.profiles.desktop.addons.greetd.sessions = [
    {
      name = "umbriel.desktop";
      path = "${config.programs.umbriel.package}/share/wayland-sessions/umbriel.desktop";
    }
  ];

  environment.systemPackages = [pkgs.wlr-randr];
}
