# k8s.zigbee2mqtt — Zigbee bridge on the MR5U's first radio and its MQTT broker, gated by NetBird, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;

  id = 931;
  stateDir = "/persist/var/lib/zigbee2mqtt";
  brokerDir = "/persist/var/lib/mosquitto";
  brokerData = static.mk "mosquitto" "data" brokerDir;
  brokerLabels."app.kubernetes.io/name" = "mosquitto";
  brokerImage = "eclipse-mosquitto:2.0.23";

  mosquittoConf = ''
    listener 1883
    allow_anonymous false
    password_file /run/mosquitto/passwd
    persistence true
    persistence_location /mosquitto/data/
    log_dest stdout
  '';
in {
  den.aspects.k8s.zigbee2mqtt = {
    includes = [den.aspects.services.k3s];

    # Gated: its web UI has no login.
    netbird-service = {host, ...}: {
      zigbee2mqtt.targets = edge.targets {inherit host;};
    };

    kanidm-provision = edge.meshOrigin ["zigbee2mqtt"] (import ../services/_netbird-groups.nix "netbird-zigbee2mqtt");

    nixos = {
      users = {
        users.zigbee2mqtt = {
          isSystemUser = true;
          uid = id;
          group = "zigbee2mqtt";
        };
        groups.zigbee2mqtt.gid = id;
      };

      systemd.tmpfiles.rules = map (dir: "d ${dir} 0750 ${toString id} ${toString id} - -") [stateDir brokerDir];

      # The network key and pairings: without them every device has to be paired again.
      cosmos.services.restic.paths = [stateDir];

      cosmos.k8s = {
        secrets.zigbee2mqtt.zigbee2mqtt.data.ZIGBEE2MQTT_CONFIG_MQTT_PASSWORD = {
          key = "zigbee2mqtt/mqtt-password";
          generate = {
            rule = "alnum";
            length = 32;
          };
        };

        isolation.zigbee2mqtt = {
          edge = [8080];
          # Device firmware index and images, from GitHub.
          internet = true;
          lan."192.168.2.112" = [6638];
        };

        applications.zigbee2mqtt = {lib, ...}: {
          templates.webApp.zigbee2mqtt = {
            image = "ghcr.io/koenkk/zigbee2mqtt:2.14.4";
            port = 8080;
            hostnames = ["zigbee2mqtt.lvdar.nl"];
            # The UI is a WebSocket held open; Envoy's 15 s default would cut it.
            requestTimeout = "0s";
            runAs = {
              uid = id;
              gid = id;
            };
            envFrom = ["zigbee2mqtt"];
            volumes.data = {
              path = stateDir;
              mountPath = "/app/data";
            };
            env = {
              TZ = "Europe/Amsterdam";
              # No setup page: a first start generates the network key itself.
              Z2M_ONBOARD_NO_SERVER = "1";
              ZIGBEE2MQTT_CONFIG_FRONTEND_ENABLED = "true";
              ZIGBEE2MQTT_CONFIG_MQTT_SERVER = "mqtt://mosquitto.zigbee2mqtt.svc:1883";
              ZIGBEE2MQTT_CONFIG_MQTT_USER = "mqtt";
              # The MR5U; hand-synced with services/lan-devices.nix.
              ZIGBEE2MQTT_CONFIG_SERIAL_PORT = "tcp://192.168.2.112:6638";
              ZIGBEE2MQTT_CONFIG_SERIAL_ADAPTER = "ember";
              # Clear of the house Wi-Fi (1 and 11) and Thread (15). Changing it unpairs devices.
              ZIGBEE2MQTT_CONFIG_ADVANCED_CHANNEL = "25";
              ZIGBEE2MQTT_CONFIG_HOMEASSISTANT_ENABLED = "true";
            };
          };

          resources = lib.mkMerge [
            brokerData.resources
            {
              configMaps.mosquitto.data."mosquitto.conf" = mosquittoConf;

              services.mosquitto.spec = {
                selector = brokerLabels;
                ports.mqtt = {
                  port = 1883;
                  targetPort = 1883;
                };
              };

              deployments.mosquitto.spec = {
                replicas = 1;
                strategy.type = "Recreate";
                selector.matchLabels = brokerLabels;
                template = {
                  metadata = {
                    labels = brokerLabels;
                    # A changed config file does not restart the pod on its own.
                    annotations."checksum/config" = builtins.hashString "sha256" mosquittoConf;
                  };
                  spec = {
                    hostUsers = false;
                    enableServiceLinks = false;
                    securityContext = {
                      seccompProfile.type = "RuntimeDefault";
                      runAsUser = id;
                      runAsGroup = id;
                    };
                    initContainers.passwd = {
                      image = brokerImage;
                      command = ["sh" "-c" ''mosquitto_passwd -b -c /run/mosquitto/passwd mqtt "$PASSWORD"''];
                      env.PASSWORD.valueFrom.secretKeyRef = {
                        name = "zigbee2mqtt";
                        key = "ZIGBEE2MQTT_CONFIG_MQTT_PASSWORD";
                      };
                      volumeMounts."/run/mosquitto".name = "passwd";
                    };
                    containers.mosquitto = {
                      image = brokerImage;
                      ports.mqtt.containerPort = 1883;
                      volumeMounts = {
                        "/mosquitto/data".name = "data";
                        "/run/mosquitto" = {
                          name = "passwd";
                          readOnly = true;
                        };
                        "/mosquitto/config/mosquitto.conf" = {
                          name = "config";
                          subPath = "mosquitto.conf";
                          readOnly = true;
                        };
                      };
                    };
                    volumes = {
                      data.persistentVolumeClaim.claimName = brokerData.claim;
                      passwd.emptyDir = {};
                      config.configMap.name = "mosquitto";
                    };
                  };
                };
              };
            }
          ];
        };
      };
    };
  };
}
