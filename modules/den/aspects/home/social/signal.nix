# home.signal — Signal Desktop.
{...}: {
  den.aspects.home.signal.homeManager = {pkgs, ...}: let
    # Signal's saved tray setting starts it hidden in the tray, so the first launcher click shows nothing.
    # --use-tray-icon overrides it for launcher starts only: the window opens, closing still goes to the tray.
    signal = pkgs.symlinkJoin {
      name = "signal-desktop-visible";
      paths = [pkgs.signal-desktop];
      postBuild = ''
        entry=$out/share/applications/signal.desktop
        cp --remove-destination "$(readlink -f "$entry")" "$entry"
        sed -i 's|^Exec=signal-desktop |Exec=signal-desktop --use-tray-icon |' "$entry"
        grep -q -- '--use-tray-icon' "$entry"
      '';
    };
  in {
    cosmos.system.impermanence.persist.directories = [".config/Signal"];
    home.packages = [signal];
  };
}
