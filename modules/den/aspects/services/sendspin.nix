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
      output = "bluez_output.${lib.replaceStrings [":"] ["_"] speaker}.1";
      systemctl = "${osConfig.systemd.package}/bin/systemctl --user";
      bluetoothctl = "${osConfig.hardware.bluetooth.package}/bin/bluetoothctl";

      connect = pkgs.writeShellApplication {
        name = "speaker-connect";
        runtimeInputs = [pkgs.coreutils pkgs.gnugrep osConfig.services.pipewire.package];
        text = ''
          # Not BlueZ's "Connected": a connection made before a restarted PipeWire is ready has no output, and drops.
          ready() { pw-cli ls Node | grep -F 'node.name = "${output}"' >/dev/null; }
          for _ in {1..5}; do
            ready && exit 0
            timeout 20 ${bluetoothctl} connect ${speaker} || true
            for _ in {1..4}; do
              sleep 1
              ready && exit 0
            done
          done
          exit 1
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
              Environment = ["PIPEWIRE_NODE=${output}"];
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
                "${systemctl} stop speaker-disconnect.timer; ${systemctl} restart --no-block speaker-connect.service"
                "--hook-stop"
                "${systemctl} restart speaker-disconnect.timer"
              ];
              Restart = "always";
              RestartSec = 5;
            };
            Install.WantedBy = ["graphical-session.target"];
          };

          speaker-connect = {
            Unit = {
              Description = "Connect the Bluetooth speaker";
              # Restarting either one drops the speaker.
              PartOf = ["pipewire.service" "wireplumber.service"];
              After = ["pipewire.service" "wireplumber.service"];
            };
            Service = {
              Type = "oneshot";
              # Active while the speaker is in use, so that it restarts with PipeWire only then.
              RemainAfterExit = true;
              ExecStart = lib.getExe connect;
            };
          };

          speaker-disconnect = {
            Unit = {
              Description = "Release the Bluetooth speaker for other devices";
              Conflicts = ["speaker-connect.service"];
            };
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
