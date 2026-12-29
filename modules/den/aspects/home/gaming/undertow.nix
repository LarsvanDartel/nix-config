# home.undertow — the Undertow co-op game in a Chromium app window.
{inputs, ...}: {
  den.aspects.home.undertow.homeManager = {
    config,
    lib,
    pkgs,
    ...
  }: {
    cosmos.system.impermanence.persist.directories = [".config/undertow"];

    xdg.desktopEntries.undertow = {
      name = "Undertow";
      comment = "The deep-sea game of very few words";
      type = "Application";
      exec = "${lib.getExe pkgs.chromium} --user-data-dir=${config.xdg.configHome}/undertow --app=https://undertow.lvdar.nl";
      icon = "${inputs.undertow}/public/icons/icon-512.png";
      categories = ["Game" "Network"];
    };
  };
}
