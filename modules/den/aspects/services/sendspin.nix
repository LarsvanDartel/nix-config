# services.sendspin — a Music Assistant player in the desktop session, on a Bluetooth speaker that is connected only while it plays.
{...}: {
  den.aspects.services.sendspin = {
    nixos = {lib, ...}: {
      options.cosmos.services.sendspin.speaker = lib.mkOption {
        type = lib.types.str;
        example = "00:11:22:33:44:55";
        description = "Bluetooth address of the speaker. Pair and trust it once by hand, with bluetoothctl.";
      };

      # Else a player whose speaker is the default output for a moment follows the default from then on.
      config.services.pipewire.wireplumber.extraConfig."60-sendspin"."wireplumber.settings"."linking.follow-default-target" = false;

      config.networking.firewall = {
        allowedUDPPorts = [5353];
        # Music Assistant's pod connects to the player, which lets any server play without pairing.
        extraCommands = ''
          iptables -A nixos-fw -p tcp -s 192.168.2.105 --dport 8928 -j nixos-fw-accept
        '';
      };
    };

    provides.to-users.homeManager = {
      lib,
      osConfig,
      pkgs,
      ...
    }: let
      inherit (osConfig.cosmos.services.sendspin) speaker;
      systemctl = "${osConfig.systemd.package}/bin/systemctl --user";
      bluetoothctl = "${osConfig.hardware.bluetooth.package}/bin/bluetoothctl";

      connect = pkgs.writeShellApplication {
        name = "speaker-connect";
        runtimeInputs = [pkgs.coreutils pkgs.gnugrep];
        text = ''
          connected() { ${bluetoothctl} info ${speaker} | grep -q "Connected: yes"; }
          for _ in 1 2 3; do
            connected && exit 0
            timeout 20 ${bluetoothctl} connect ${speaker} || true
            sleep 2
          done
          connected
        '';
      };
    in {
      systemd.user = {
        services = {
          sendspin = {
            Unit = {
              Description = "Sendspin player for Music Assistant";
              PartOf = ["graphical-session.target"];
              After = ["graphical-session.target" "pipewire.service"];
            };
            Service = {
              # Not the default output, which can be another device. PipeWire uses that one until the speaker connects.
              Environment = ["PIPEWIRE_NODE=bluez_output.${lib.replaceStrings [":"] ["_"] speaker}.1"];
              # Software volume: the hardware volume would be that of the output in use before the speaker connects.
              ExecStart = lib.escapeShellArgs [
                (lib.getExe' pkgs.sendspin "sendspin")
                "daemon"
                "--name"
                osConfig.networking.hostName
                "--audio-device"
                "pipewire"
                "--hardware-volume"
                "false"
                "--hook-start"
                "${systemctl} stop speaker-disconnect.timer; ${systemctl} start --no-block speaker-connect.service"
                "--hook-stop"
                "${systemctl} restart speaker-disconnect.timer"
              ];
              Restart = "always";
              RestartSec = 5;
            };
            Install.WantedBy = ["graphical-session.target"];
          };

          speaker-connect = {
            Unit.Description = "Connect the Bluetooth speaker";
            Service = {
              Type = "oneshot";
              ExecStart = lib.getExe connect;
            };
          };

          speaker-disconnect = {
            Unit.Description = "Release the Bluetooth speaker for other devices";
            Service = {
              Type = "oneshot";
              ExecStart = "${bluetoothctl} disconnect ${speaker}";
            };
          };
        };

        timers.speaker-disconnect = {
          Unit.Description = "Release the Bluetooth speaker after ten minutes without music";
          Timer.OnActiveSec = "10min";
        };
      };
    };
  };
}
