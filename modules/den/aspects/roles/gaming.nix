# roles.gaming — steam, gamemode and piper, plus home.steam and home.epic-games for every user.
{den, ...}: {
  den.aspects.roles.gaming.provides.to-users.includes = with den.aspects; [home.steam home.epic-games];

  den.aspects.roles.gaming.nixos = {pkgs, ...}: {
    services.ratbagd.enable = true;

    environment.systemPackages = with pkgs; [piper];

    programs.steam = {
      enable = true;
      extraCompatPackages = with pkgs; [proton-ge-bin];
    };

    programs.gamemode.enable = true;
  };
}
