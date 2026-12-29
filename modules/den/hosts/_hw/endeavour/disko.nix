# disko — endeavour's disk layout: the btrfs system SSD, the ZFS `tank` array and the NVMe `fast` pool.
{
  disko.devices = {
    disk = let
      mkZfsDevice = pool: device: {
        type = "disk";
        inherit device;
        content = {
          type = "gpt";
          partitions = {
            zfs = {
              size = "100%";
              content = {
                type = "zfs";
                inherit pool;
              };
            };
          };
        };
      };
    in {
      main = {
        type = "disk";
        device = "/dev/disk/by-id/ata-Samsung_SSD_850_EVO_M.2_250GB_S33CNX0H704432H";
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "512M";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = ["umask=0077"];
              };
            };
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                extraArgs = ["-L" "nixos" "-f"];
                subvolumes = {
                  "/root" = {
                    mountpoint = "/";
                    mountOptions = [
                      "compress=zstd"
                    ];
                  };
                  "/nix" = {
                    mountpoint = "/nix";
                    mountOptions = [
                      "subvol=nix"
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  "/persist" = {
                    mountpoint = "/persist";
                    mountOptions = [
                      "subvol=persist"
                      "compress=zstd"
                      "noatime"
                    ];
                  };
                  # Own subvolume, uncompressed: / is wiped each boot, and btrfs swapfiles must be nodatacow and uncompressed.
                  "/swap" = {
                    mountpoint = "/.swapvol";
                    swap.swapfile.size = "8G";
                  };
                };
              };
            };
          };
        };
      };
      data0 = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000cca02f3c5fa8";
      data1 = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000c500a024a4ef";
      data2 = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000c500a0273e73";
      data3 = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000c500a02712bb";
      data4 = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000c500a0247b63";
      data5 = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000c500a0273f2b";

      spare = mkZfsDevice "tank" "/dev/disk/by-id/wwn-0x5000cca02f3cabb0";

      nvme = mkZfsDevice "fast" "/dev/disk/by-id/nvme-Samsung_SSD_990_PRO_with_Heatsink_1TB_S765NJ0X409116P";
    };

    zpool = {
      tank = {
        type = "zpool";
        mode = {
          topology = {
            type = "topology";
            vdev = [
              {
                mode = "raidz1";
                members = ["data0" "data1" "data2"];
              }
              {
                mode = "raidz1";
                members = ["data3" "data4" "data5"];
              }
            ];
            spare = ["spare"];
          };
        };
        rootFsOptions = {
          compression = "zstd";
          "com.sun:auto-snapshot" = "false";
        };
        datasets = {
          encrypted = {
            type = "zfs_fs";
            options = {
              mountpoint = "none";
              encryption = "aes-256-gcm";
              keyformat = "raw";
              keylocation = "file:///run/keys/zfs-tank.key";
            };
          };
          "encrypted/main" = {
            type = "zfs_fs";
            options = {
              mountpoint = "/tank/crypted";
              "com.sun:auto-snapshot" = "true";
            };
          };
          "media" = {
            type = "zfs_fs";
            options = {
              mountpoint = "/tank/media";
              "com.sun:auto-snapshot" = "false";
            };
          };
        };
      };

      # Single disk, no redundancy: only data that re-derives (downloads, attic's NARs and index, build directories),
      # except k3s-server, which services/k3s.nix backs up nightly.
      fast = {
        type = "zpool";
        options = {
          ashift = "12";
          autotrim = "on";
        };
        rootFsOptions = {
          compression = "zstd";
          mountpoint = "none";
          "com.sun:auto-snapshot" = "false";
        };
        datasets = {
          # Under tank/media's path but not in it: sanoid's snapshots would pin every rar set and REMUX
          # sabnzbd unpacks, transcodes and deletes. sync=disabled for the same reason as atticd.
          usenet = {
            type = "zfs_fs";
            options = {
              mountpoint = "/tank/media/usenet";
              recordsize = "1M";
              sync = "disabled";
            };
          };

          # recordsize 1M matches attic's chunk size (services/attic.nix). sync=disabled: every byte is
          # reproducible, so honouring sync only caps ingest at the ZIL.
          atticd = {
            type = "zfs_fs";
            options = {
              mountpoint = "/fast/atticd";
              recordsize = "1M";
              sync = "disabled";
            };
          };

          # attic's index. sync=disabled is only safe on atticd's own pool: a crash then takes both back to the same moment.
          postgresql = {
            type = "zfs_fs";
            options = {
              mountpoint = "/fast/postgresql";
              recordsize = "16K";
              sync = "disabled";
              atime = "off";
            };
          };

          # k3s's containerd images and layers: re-pulled, never backed up. sync=disabled as atticd.
          k3s-agent = {
            type = "zfs_fs";
            options = {
              mountpoint = "/var/lib/rancher/k3s/agent";
              sync = "disabled";
              atime = "off";
            };
          };

          # k3s's database, token and keys. sync stays on, unlike the rest of the pool: this is not re-pulled.
          k3s-server = {
            type = "zfs_fs";
            options = {
              mountpoint = "/var/lib/rancher/k3s/server";
              atime = "off";
            };
          };

          # The CI guests' disks (services/tangled.nix), thrown away per run. direct=disabled: qemu opens them with
          # O_DIRECT, and zfs fails such a write when the guest changes the page meanwhile.
          spindle = {
            type = "zfs_fs";
            options = {
              mountpoint = "/fast/spindle";
              recordsize = "16K";
              direct = "disabled";
              sync = "disabled";
              atime = "off";
            };
          };

          # nix's build-dir (hosts/endeavour.nix). ACLs stay off: nix's sandbox refuses setfacl on any filesystem.
          nix-build = {
            type = "zfs_fs";
            options = {
              mountpoint = "/fast/nix-build";
              sync = "disabled";
              atime = "off";
            };
          };
        };
      };
    };
  };
}
