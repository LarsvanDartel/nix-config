# desktop.audio — pipewire stack.
{...}: {
  den.aspects.desktop.audio.provides.to-users.homeManager.cosmos.system.impermanence.persist.directories = [
    ".local/state/wireplumber"
  ];

  den.aspects.desktop.audio.nixos = {pkgs, ...}: {
    services.pulseaudio.enable = false;
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      wireplumber = {
        enable = true;
        # Once PipeWire writes the Wave:1's mute switch back, the button only toggles the LED and the mic stays muted.
        extraConfig."51-elgato-wave1-soft-mixer"."monitor.alsa.rules" = [
          {
            matches = [{"device.name" = "~alsa_card.usb-Elgato_Systems_Elgato_Wave_1.*";}];
            actions.update-props."api.alsa.soft-mixer" = true;
          }
        ];
        extraScripts."cosmos/prefer-usb.lua" = builtins.readFile ./_audio/prefer-usb.lua;
        extraConfig."52-prefer-usb" = {
          "wireplumber.components" = [
            {
              name = "cosmos/prefer-usb.lua";
              type = "script/lua";
              provides = "custom.prefer-usb";
            }
          ];
          "wireplumber.profiles".main."custom.prefer-usb" = "required";
        };
      };
      # The module exits the whole daemon when Xwayland's display goes away, killing all outputs.
      extraConfig.pipewire."10-no-x11-bell"."context.properties"."module.x11.bell" = false;
    };
    programs.noisetorch.enable = true;

    # Without mbrola: its voices are ~0.6G; espeak, pico and flite still speak.
    services.speechd.package = pkgs.speechd.override {
      espeak = pkgs.espeak.override {mbrolaSupport = false;};
    };

    environment.systemPackages = with pkgs; [pulsemixer];
  };
}
