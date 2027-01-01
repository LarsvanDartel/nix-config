# services.remote-builder — endeavour builds (and emulates aarch64) over ssh-ng on the mesh for every host that includes .client.
{den, ...}: let
  inherit (den.lib.policy) pipe;
  builder = den.hosts.x86_64-linux.endeavour;
  # The name, not an address: an IPv6 literal needs brackets in a store URI, and this resolves to IPv6 first.
  builderHost = "${builder.name}.nb.lvdar.nl";
in {
  den.quirks.nix-builder-client.description = "Hosts allowed to build on the remote builder ({addresses, key}: mesh IPs and SSH host key)";

  # collect, not collectAll: every client is x86_64. Payloads must stay `{host, ...}:`;
  # a `{config, ...}:` payload makes endeavour evaluate each client's configuration.
  # deadnix: skip
  den.policies.nix-builder-client = {host, ...}: [
    (pipe.from "nix-builder-client" [
      (pipe.collect (
        # deadnix: skip
        {host, ...}: true
      ))
    ])
  ];

  den.aspects.services.remote-builder = {
    includes = [den.policies.nix-builder-client];

    nixos = {
      lib,
      nix-builder-client,
      ...
    }: {
      assertions =
        map (c: {
          assertion = !lib.elem null (c.addresses ++ [c.key]);
          message = "services.remote-builder: a nix-builder-client host lacks meshAddress, meshAddress6 or sshHostKey (den.hosts facts)";
        })
        nix-builder-client;

      nix.sshServe = {
        enable = true;
        protocol = "ssh-ng";
        # ssh-ng builders must be trusted, i.e. root-equivalent on this daemon.
        trusted = true;
        # from=: a leaked client host key is useless off that client's mesh IPs.
        keys = map (c: ''from="${lib.concatStringsSep "," c.addresses}" ${c.key}'') nix-builder-client;
      };

      boot.binfmt.emulatedSystems = ["aarch64-linux"];

      # Emulated builds run aarch64 store binaries that attach x86 profiles (kmod, udevadm); qemu runs inside them.
      security.apparmor.includes."abstractions/base-strict.d/binfmt" = ''
        /nix/store/*-qemu-user-*/bin/qemu-* rix,
        @{PROC}/sys/vm/mmap_min_addr r,
      '';
    };
  };

  den.aspects.services.remote-builder.client = {
    nix-builder-client = {host, ...}: {
      addresses = [host.meshAddress6 host.meshAddress];
      key = host.sshHostKey;
    };

    nixos = {
      config,
      lib,
      ...
    }: {
      nix = {
        distributedBuilds = true;
        # No local build slots: every build goes to endeavour. Off the mesh, pass `--max-jobs auto`.
        settings = {
          builders-use-substitutes = true;
          max-jobs = 0;
        };
        buildMachines = [
          {
            hostName = builderHost;
            protocol = "ssh-ng";
            sshUser = "nix-ssh";
            # The host key doubles as the client identity: root-only, persisted, no new secret.
            sshKey = (lib.head config.services.openssh.hostKeys).path;
            systems = ["x86_64-linux" "aarch64-linux"];
            supportedFeatures = ["nixos-test" "benchmark" "big-parallel" "kvm"];
            maxJobs = 8;
            speedFactor = 4;
          }
        ];
      };

      # NetBird owns mesh :22; the daemon's ssh reads only system config.
      programs.ssh.extraConfig = ''
        Host ${builderHost}
          Port 2222
          ConnectTimeout 5
          IdentitiesOnly yes
      '';

      # The daemon's ssh authenticates with the host key, which apparmor.d's ssh profile doesn't know.
      security.apparmor.includes."local/ssh" = ''
        ${(lib.head config.services.openssh.hostKeys).path} r,
      '';
    };
  };
}
