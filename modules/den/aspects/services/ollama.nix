# services.ollama — local LLM inference, built for a Pascal GPU (sm_60, endeavour's former Tesla P100).
{...}: {
  den.aspects.services.ollama.nixos = {
    config,
    lib,
    pkgs,
    ...
  }: let
    inherit (lib.options) mkOption;
    inherit (lib.types) bool listOf port str;

    cfg = config.cosmos.services.ollama;
  in {
    options.cosmos.services.ollama = {
      port = mkOption {
        type = port;
        default = 11434;
        description = "Ollama's HTTP API port. Upstream's default.";
      };

      modelsDir = mkOption {
        type = str;
        example = "/srv/ollama/models";
        description = ''
          Where the weights live. On /tank because they are tens of gigabytes
          and the system SSD has ~144 G free against the pool's 1.4 T.

          Deliberately absent from restic and sanoid: every byte is a
          re-download from ollama's library, which is the same call the arr
          suite's downloads got. Backing up 23 G of reproducible weights would
          crowd out the paths that are genuinely irreplaceable.
        '';
      };

      models = mkOption {
        type = listOf str;
        default = [];
        description = ''
          Pulled once, in the background, after the service starts. Not synced
          — `syncModels` stays off so anything pulled by hand (`ollama pull`
          over SSH) is not deleted on the next activation.
        '';
      };

      keepAlive = mkOption {
        type = str;
        default = "60m";
        description = ''
          How long a model stays resident in VRAM after its last request.

          Raised from upstream's 5m once the cost of a cold load was measured
          here: 199s for llama3.1:8b and 105s for a 14B, because the weights
          come off the spinning array rather than an SSD. At 5m, stepping away
          for a coffee means waiting two to three minutes for the first token,
          which reads as broken rather than slow.

          Cheaper than it sounds. The card was measured idling at 40 W holding
          259 MiB, and holding weights in VRAM adds almost nothing to that —
          the power goes on computing, not on storing. The real cost is space:
          a resident 14B occupies ~9 GB of the 16 GB, so a second large model
          will evict the first rather than sit alongside it.
        '';
      };

      meshExposed = mkOption {
        type = bool;
        default = false;
        description = ''
          Bind the API on the mesh rather than loopback, so other peers can
          use it directly.

          Off by default, and that is a security decision rather than a
          conservative one: ollama's API has no authentication whatsoever, so
          this hands every peer unmetered use of the GPU and of any model
          loaded. LibreChat reaches it over loopback and does not need this.

          Also opens the port on the mesh interface (and only there), via
          `cosmos.services.netbird.client.exposedPorts`.
        '';
      };
    };

    config = {
      cosmos.services.netbird.client.exposedPorts = lib.mkIf cfg.meshExposed [cfg.port];

      services.ollama = {
        enable = true;

        # nixpkgs builds CUDA for Turing+, so the P100 (sm_60) silently falls back to CPU. Per-package,
        # not global cudaCapabilities (shared nixpkgs); CUDA 13 drops Pascal, so keep _12.
        package = pkgs.ollama-cuda.override {
          cudaArches = ["sm_60"];
          cudaPackages = pkgs.cudaPackages_12;
        };

        inherit (cfg) port;
        inherit (cfg) modelsDir;
        loadModels = cfg.models;

        syncModels = false;

        host =
          if cfg.meshExposed
          then "0.0.0.0"
          else "127.0.0.1";

        environmentVariables.OLLAMA_KEEP_ALIVE = cfg.keepAlive;
      };

      # Static user: DynamicUser's shifting UID loses ownership of /tank/ollama
      # across reboots, leaving ollama unable to read its own models.
      users.users.ollama = {
        isSystemUser = true;
        group = "ollama";
        home = "/var/lib/ollama";
      };
      users.groups.ollama = {};

      systemd.services.ollama.serviceConfig = {
        DynamicUser = lib.mkForce false;
        User = "ollama";
        Group = "ollama";
        ReadWritePaths = [cfg.modelsDir];
      };

      systemd.tmpfiles.rules = [
        "d /tank/ollama 0750 ollama ollama - -"
        "d ${cfg.modelsDir} 0750 ollama ollama - -"
      ];
    };
  };
}
