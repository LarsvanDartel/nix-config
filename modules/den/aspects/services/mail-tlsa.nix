# services.mail-tlsa — checks the served mail key against its DANE record for prometheus's MailTlsaMismatch alert.
{den, ...}: {
  den.aspects.services.mail-tlsa = {
    includes = [den.aspects.services.node-exporter];

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (config.cosmos.services.stalwart) hostname;
      stateDir = "/var/lib/mail-tlsa";

      check = pkgs.writeShellApplication {
        name = "mail-tlsa";
        runtimeInputs = with pkgs; [coreutils dnsutils gawk gnugrep openssl];
        text = ''
          # The key on the wire, not the one on disk: stalwart keeps the old one until it restarts.
          served="$(openssl s_client -starttls smtp -connect 127.0.0.1:25 <<<Q 2>/dev/null \
            | openssl x509 -noout -pubkey \
            | openssl pkey -pubin -outform DER \
            | sha256sum | cut -d' ' -f1)"

          # A public resolver, as senders see it. dig splits long hashes with spaces.
          records="$(dig +short @1.1.1.1 _25._tcp.${hostname} TLSA)"
          published="$(awk '$1 == 3 && $2 == 1 && $3 == 1 {$1 = $2 = $3 = ""; gsub(/ /, ""); print tolower($0)}' <<<"$records")"

          match=0
          if grep -qxF "$served" <<<"$published"; then match=1; fi

          # Renamed into place: node_exporter must never read half a file.
          cat >${stateDir}/tlsa.prom.tmp <<EOF
          # HELP mail_tlsa_match Whether a published TLSA 3 1 1 record matches the key served on port 25.
          # TYPE mail_tlsa_match gauge
          mail_tlsa_match{hostname="${hostname}"} $match
          EOF
          mv ${stateDir}/tlsa.prom.tmp ${stateDir}/tlsa.prom
          echo "match=$match served=$served published=''${published//$'\n'/,}"
        '';
      };
    in {
      services.prometheus.exporters.node.extraFlags = ["--collector.textfile.directory=${stateDir}"];

      systemd.services.mail-tlsa = {
        description = "Check the mail server's key against its TLSA record";
        after = ["stalwart.service"];
        # Retries ride out a stalwart restart or a DNS timeout; only the start limit alerts.
        startLimitBurst = 4;
        startLimitIntervalSec = 45 * 60;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe check;
          Restart = "on-failure";
          RestartMode = "direct";
          RestartSec = "5min";
          TimeoutStartSec = "1min";
          StateDirectory = "mail-tlsa";
          StateDirectoryMode = "0755";

          CapabilityBoundingSet = [""];
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          RestrictAddressFamilies = ["AF_INET" "AF_INET6"];
        };
      };

      # The state directory is not persisted, so a boot starts without tlsa.prom.
      systemd.timers.mail-tlsa = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "5min";
          OnCalendar = "hourly";
        };
      };
    };
  };
}
