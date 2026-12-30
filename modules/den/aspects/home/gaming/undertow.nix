# home.undertow — the Undertow co-op game as an installed Chromium web app that opens its invite links.
{
  den,
  inputs,
  ...
}: let
  url = "https://undertow.lvdar.nl";
  # Chromium derives the id from "${url}/"; a new address needs a new id.
  appId = "nghladkmbnikcebjipjlmgaohoobiafn";
in {
  den.aspects.home.undertow = {
    includes = [den.aspects.home.zen];

    # A policy, so that a wiped or new profile has the app. It reaches every Chromium profile.
    provides.to-hosts.nixos.programs.chromium = {
      enable = true;
      extraOpts.WebAppInstallForceList = [
        {
          url = "${url}/";
          default_launch_container = "window";
        }
      ];
    };

    homeManager = {
      config,
      lib,
      pkgs,
      ...
    }: let
      profile = "${config.xdg.configHome}/undertow";

      # --app-id quits at once until the policy has installed the app, which takes a running Chromium.
      launch = pkgs.writeShellScript "undertow" ''
        chromium=(${lib.getExe pkgs.chromium} "--user-data-dir=${profile}")
        if [[ -d "${profile}/Default/Web Applications/Manifest Resources/${appId}" ]]; then
          exec "''${chromium[@]}" --app-id=${appId} ''${1:+"--app-launch-url-for-shortcuts-menu-item=$1"}
        fi
        exec "''${chromium[@]}" "--app=''${1:-${url}}"
      '';

      # Linux has handlers per scheme only, so this takes every https link and passes the rest on.
      router = pkgs.writeShellScript "undertow-open" ''
        case "''${1-}" in
          ${url} | ${url}/* | ${url}\#*) exec ${launch} "$1" ;;
          *) exec ${lib.getExe config.programs.zen-browser.finalPackage} "$@" ;;
        esac
      '';
    in {
      cosmos.system.impermanence.persist.directories = [".config/undertow"];

      xdg.desktopEntries = {
        # Chromium's own name for the app, so that the window gets this entry and no second one shows.
        "chrome-${appId}-Default" = {
          name = "Undertow";
          comment = "The deep-sea game of very few words";
          type = "Application";
          exec = "${launch}";
          icon = "${inputs.undertow}/public/icons/icon-512.png";
          categories = ["Game" "Network"];
          settings.StartupWMClass = "chrome-${appId}-Default";
        };

        undertow-open = {
          name = "Undertow links";
          type = "Application";
          exec = "${router} %u";
          mimeType = ["x-scheme-handler/https"];
          noDisplay = true;
        };
      };

      # Over zen's mkDefault.
      xdg.mimeApps.defaultApplications."x-scheme-handler/https" = "undertow-open.desktop";
    };
  };
}
