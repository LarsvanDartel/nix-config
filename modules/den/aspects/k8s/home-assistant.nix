# k8s.home-assistant — Home Assistant and the Matter server in one pod with its own LAN address, on endeavour's k3s.
{
  den,
  inputs,
  lib,
  ...
}: let
  edge = import ./_edge.nix;
  static = import ./_nixidy/static-volume.nix;

  id = 932;
  port = 8123;
  stateDir = "/persist/var/lib/home-assistant";
  matterDir = "/persist/var/lib/matter-server";
  matterData = static.mk "matter-server" "data" matterDir;
  # Both are reserved in the KPN Box; see docs/src/networking.md#the-home-lan.
  lan = import ./_nixidy/lan-interface.nix {
    namespace = "home-assistant";
    address = "192.168.2.104";
    mac = "02:00:c0:a8:02:68";
  };
  image = "ghcr.io/home-assistant/home-assistant:2026.12.3";
  domain = "hass.lvdar.nl";

  # For a URL. Empty while Home Assistant starts; the sensors then fill at their next scan.
  latitude = "{{ state_attr('zone.home', 'latitude') | round(2, 'common', '') }}";
  longitude = "{{ state_attr('zone.home', 'longitude') | round(2, 'common', '') }}";
  location = "latitude=${latitude}&longitude=${longitude}";
  pollen = ["alder" "birch" "grass" "mugwort" "ragweed"];

  # No `homeassistant:` block: it would lock the location and URLs in the UI, and this repository is public.
  configuration = ''
    default_config:
    # First, so that it wins over an automation with the same id in the UI's own file below.
    automation declared: !include_dir_list automations
    automation: !include automations.yaml
    script: !include scripts.yaml
    scene: !include scenes.yaml
    rest_command:
      telstar_sleep:
        url: "http://192.168.2.103:8929/{{ state }}"
        method: post
    # Written by services.telstar-feed on this pod's host, for telstar's screen.
    command_line:
      - sensor:
          name: telstar tasks
          unique_id: telstar_tasks
          command: cat /config/feed/tasks.json
          scan_interval: 60
          value_template: "{{ value_json.tasks | count }}"
          json_attributes: [at, tasks]
      - sensor:
          name: telstar servers
          unique_id: telstar_servers
          command: cat /config/feed/servers.json
          scan_interval: 60
          value_template: "{{ value_json.alerts | count }}"
          json_attributes: [at, alerts, up, cpu, memory, disk, pods, watts, kwh, backup, mediaFree, received, blocked]
    # The location goes out rounded to about a kilometre.
    rest:
      - resource_template: "https://api.open-meteo.com/v1/forecast?${location}&current=apparent_temperature,wind_gusts_10m&daily=uv_index_max&wind_speed_unit=kn&forecast_days=1&timezone=Europe%2FAmsterdam"
        scan_interval: 900
        sensor:
          - name: Outdoor feels like
            unique_id: outdoor_feels_like
            unit_of_measurement: °C
            device_class: temperature
            state_class: measurement
            value_template: "{{ value_json.current.apparent_temperature }}"
          - name: Outdoor wind gusts
            unique_id: outdoor_wind_gusts
            unit_of_measurement: kn
            device_class: wind_speed
            state_class: measurement
            value_template: "{{ value_json.current.wind_gusts_10m }}"
          - name: Outdoor UV index
            unique_id: outdoor_uv_index
            unit_of_measurement: UV index
            state_class: measurement
            value_template: "{{ value_json.daily.uv_index_max[0] }}"
      - resource_template: "https://air-quality-api.open-meteo.com/v1/air-quality?${location}&current=european_aqi,pm2_5,pm10,nitrogen_dioxide,ozone,${lib.concatMapStringsSep "," (kind: "${kind}_pollen") pollen}&timezone=Europe%2FAmsterdam"
        scan_interval: 1800
        sensor:
          - name: Outdoor air quality index
            unique_id: outdoor_air_quality_index
            device_class: aqi
            state_class: measurement
            value_template: "{{ value_json.current.european_aqi }}"
          - name: Outdoor PM2.5
            unique_id: outdoor_pm2_5
            unit_of_measurement: µg/m³
            device_class: pm25
            state_class: measurement
            value_template: "{{ value_json.current.pm2_5 }}"
          - name: Outdoor PM10
            unique_id: outdoor_pm10
            unit_of_measurement: µg/m³
            device_class: pm10
            state_class: measurement
            value_template: "{{ value_json.current.pm10 }}"
          - name: Outdoor nitrogen dioxide
            unique_id: outdoor_nitrogen_dioxide
            unit_of_measurement: µg/m³
            device_class: nitrogen_dioxide
            state_class: measurement
            value_template: "{{ value_json.current.nitrogen_dioxide }}"
          - name: Outdoor ozone
            unique_id: outdoor_ozone
            unit_of_measurement: µg/m³
            device_class: ozone
            state_class: measurement
            value_template: "{{ value_json.current.ozone }}"
          # The kinds above 50 grains per m³.
          - name: Outdoor pollen
            unique_id: outdoor_pollen
            value_template: >
              {% set ns = namespace(high=[]) %}
              {% for kind in ${builtins.toJSON pollen} %}
                {% if value_json.current[kind ~ '_pollen'] | float(0) > 50 %}{% set ns.high = ns.high + [kind] %}{% endif %}
              {% endfor %}
              {{ ns.high | join(' and ') or 'none' }}
      # From lines like `087|00:35`, one per five minutes, to "00:35,87,…".
      - resource_template: "https://gpsgadget.buienradar.nl/data/raintext?lat=${latitude}&lon=${longitude}"
        scan_interval: 300
        sensor:
          - name: Rain next two hours
            unique_id: rain_next_two_hours
            value_template: >
              {% set lines = value.split() %}
              {% set ns = namespace(out=[lines[0].split('|')[1]]) %}
              {% for line in lines %}{% set ns.out = ns.out + [line.split('|')[0] | int | string] %}{% endfor %}
              {{ ns.out | join(',') }}
    recorder:
      exclude:
        entities:
          - sensor.telstar_tasks
          - sensor.telstar_servers
          - sensor.rain_next_two_hours
    template:
      - sensor:
          - name: Bedroom absolute humidity
            unique_id: bedroom_absolute_humidity
            unit_of_measurement: g/m³
            device_class: absolute_humidity
            state_class: measurement
            availability: "{{ has_value('sensor.bedroom_sensor_temperature') and has_value('sensor.bedroom_sensor_humidity') }}"
            state: >
              {% set t = states('sensor.bedroom_sensor_temperature') | float %}
              {% set rh = states('sensor.bedroom_sensor_humidity') | float %}
              {{ (216.7 * (rh / 100 * 6.112 * e ** (17.62 * t / (243.12 + t))) / (273.15 + t)) | round(1) }}
          - name: Outdoor absolute humidity
            unique_id: outdoor_absolute_humidity
            unit_of_measurement: g/m³
            device_class: absolute_humidity
            state_class: measurement
            availability: "{{ is_number(state_attr('weather.home', 'temperature')) and is_number(state_attr('weather.home', 'humidity')) }}"
            state: >
              {% set t = state_attr('weather.home', 'temperature') | float %}
              {% set rh = state_attr('weather.home', 'humidity') | float %}
              {{ (216.7 * (rh / 100 * 6.112 * e ** (17.62 * t / (243.12 + t))) / (273.15 + t)) | round(1) }}
      # Mean over sleep mode, one sample per five minutes; a new night starts from zero.
      - triggers:
          - trigger: state
            entity_id: switch.bedroom_adaptive_lighting_bedroom_sleep_mode
            from: "off"
            to: "on"
            id: start
          - trigger: time_pattern
            minutes: "/5"
            id: sample
        conditions:
          - condition: template
            value_template: >
              {{ trigger.id == 'start'
                 or (is_state('switch.bedroom_adaptive_lighting_bedroom_sleep_mode', 'on')
                     and has_value('sensor.bedroom_air_co2')) }}
        sensor:
          - name: Bedroom night CO2
            unique_id: bedroom_night_co2
            unit_of_measurement: ppm
            device_class: carbon_dioxide
            state: >
              {% if trigger.id == 'start' %}{{ none }}{% else %}
              {{ ((this.attributes.get('total', 0) | float(0) + states('sensor.bedroom_air_co2') | float)
                  / (this.attributes.get('samples', 0) | int(0) + 1)) | round(0) }}{% endif %}
            attributes:
              samples: "{{ 0 if trigger.id == 'start' else this.attributes.get('samples', 0) | int(0) + 1 }}"
              total: "{{ 0 if trigger.id == 'start' else this.attributes.get('total', 0) | float(0) + states('sensor.bedroom_air_co2') | float }}"
              peak: "{{ 0 if trigger.id == 'start' else [this.attributes.get('peak', 0) | float(0), states('sensor.bedroom_air_co2') | float] | max }}"
    frontend:
      extra_module_url:
        # /local is cached for a month; the hash makes a changed script a new URL.
        - /local/kiosk.js?v=${builtins.hashString "sha256" kiosk}
        - /local/telstar.js?v=${builtins.hashString "sha256" telstarCard}
    lovelace:
      dashboards:
        telstar-screen:
          mode: yaml
          filename: telstar-screen.yaml
          title: telstar
          icon: mdi:monitor
          show_in_sidebar: false
          require_admin: true
    auth_oidc:
      client_id: home-assistant
      discovery_url: https://auth.lvdar.nl/oauth2/openid/home-assistant/.well-known/openid-configuration
      display_name: Kanidm
      id_token_signing_alg: ES256
      groups_scope: home_assistant_roles
      claims:
        groups: home_assistant_roles
      # Read once, when a first login creates the user.
      roles:
        admin: admin
        user: user
      features:
        automatic_person_creation: true
        # A first login takes over the local account of the same name, without its second factor.
        automatic_user_linking: true
  '';

  # One file each.
  automations = let
    dir = ./_home-assistant/automations;
  in
    builtins.mapAttrs (name: _: builtins.readFile (dir + "/${name}")) (builtins.readDir dir);

  # `?kiosk` hides the header and sidebar in that tab and keeps it connected while hidden. Home Assistant has only
  # events for the last two; its own kiosk mode keeps the dashboard's header.
  kiosk = ''
    if (new URLSearchParams(location.search).has("kiosk")) sessionStorage.setItem("kiosk", "1");
    if (sessionStorage.getItem("kiosk")) {
      setInterval(() => {
        const app = document.querySelector("home-assistant");
        if (app?.hass?.kioskMode === false) {
          window.dispatchEvent(new CustomEvent("hass-kiosk-mode", { detail: { enable: true } }));
          app.dispatchEvent(new CustomEvent("hass-suspend-when-hidden", { detail: { suspend: false } }));
        }
        const dashboard = ["home-assistant-main", "ha-panel-lovelace", "hui-root"]
          .reduce((element, tag) => element?.shadowRoot?.querySelector(tag), app);
        if (!dashboard?.shadowRoot || dashboard.style.getPropertyValue("--header-height")) return;
        dashboard.style.setProperty("--header-height", "0px");
        const style = document.createElement("style");
        style.textContent = ".header { display: none; }";
        dashboard.shadowRoot.append(style);
      }, 1000);
    }
  '';

  telstarCard = builtins.readFile ./_home-assistant/telstar.js;
  telstarScreen = builtins.toJSON {
    views = [
      {
        title = "telstar";
        path = "main";
        type = "panel";
        cards = [{type = "custom:telstar-screen";}];
      }
    ];
  };

  # Areas everyone but an administrator may see and control. Anything else, or in no area, stays hidden.
  sharedAreas = ["kitchen" "living_room"];

  # Replaces Home Assistant's own file, as the UI has no per-room rights. Compare it with upstream's on a version bump.
  policies = ''
    from .const import CAT_ENTITIES, POLICY_READ, SUBCAT_ALL

    ADMIN_POLICY = {CAT_ENTITIES: True}
    USER_POLICY = {CAT_ENTITIES: {"area_ids": dict.fromkeys(${builtins.toJSON sharedAreas}, True)}}
    READ_ONLY_POLICY = {CAT_ENTITIES: {SUBCAT_ALL: {POLICY_READ: True}}}
  '';

  # Not `http:` in the YAML: that is imported once as a trial and dropped unless confirmed within 5 minutes.
  # The whole slot, because Home Assistant does not fill in defaults for a stored one.
  httpStore = builtins.toJSON {
    version = 3;
    minor_version = 2;
    key = "http";
    data = {
      stable = {
        server_port = port;
        use_x_forwarded_for = true;
        # The TLS sidecar, which connects from the pod's own address.
        trusted_proxies = ["10.42.0.0/16"];
        ip_ban_enabled = true;
        login_attempts_threshold = 10;
        cors_allowed_origins = ["https://cast.home-assistant.io"];
        ssl_profile = "intermediate_v6";
        ssl_peer_certificate_remote = false;
        use_x_frame_options = true;
        created_at = "2026-12-26T00:00:00+00:00";
        error = null;
        error_message = null;
      };
      pending = null;
      yaml_migration_done = true;
    };
  };

  unprivileged = {
    allowPrivilegeEscalation = false;
    capabilities.drop = ["ALL"];
  };
in {
  # Runs inside Home Assistant with all its rights: a fixed release, bumped by hand after reading the diff.
  tack.inputs.ha-ikea-bilresa = {
    url = "github:Vituhlos/ha-ikea-bilresa/v0.6.1";
    type = "fetch";
    group = "services";
  };

  den.aspects.k8s.home-assistant = {
    includes = [den.aspects.services.k3s];

    # Its own login: the phone app cannot pass the gate.
    tls-passthrough = {host, ...}: edge.passthrough host [domain];

    kanidm-provision = {
      groups = {
        home-assistant-users = {
          overwriteMembers = false;
          members = ["lvdar"];
        };
        home-assistant-admins.members = ["lvdar"];
      };
      oauth2.home-assistant = {
        displayName = "Home Assistant";
        public = true;
        # Matches the local usernames, for the account linking.
        preferShortUsername = true;
        originUrl = "https://${domain}/auth/oidc/callback";
        originLanding = "https://${domain}/auth/oidc/welcome";
        scopeMaps.home-assistant-users = ["openid" "profile" "email" "home_assistant_roles"];
        claimMaps.home_assistant_roles = {
          joinType = "array";
          valuesByGroup = {
            home-assistant-users = ["user"];
            home-assistant-admins = ["admin"];
          };
        };
      };
    };

    nixos = {
      config,
      pkgs,
      ...
    }: {
      # A wrong password answers 200, so only Home Assistant's own log shows it.
      imports = [
        (import ./_crowdsec.nix {
          namespace = "home-assistant";
          container = "home-assistant";
          collection = "crowdsecurity/home-assistant";
          type = "home-assistant";
        })
      ];

      # Copies, not store links: the pod mounts the image as a volume, where /nix/store is not at the root.
      cosmos.k8s.images.home-assistant-components = pkgs.dockerTools.streamLayeredImage {
        name = "home-assistant-components";
        extraCommands = ''
          cp -r --no-preserve=mode \
            ${pkgs.home-assistant-custom-components.auth_oidc}/custom_components/auth_oidc \
            ${pkgs.home-assistant-custom-components.adaptive_lighting}/custom_components/adaptive_lighting \
            ${inputs.ha-ikea-bilresa}/custom_components/ikea_bilresa \
            .
          cp -r --no-preserve=mode ${./_kaku-light} kaku_light
        '';
      };

      users = {
        users.home-assistant = {
          isSystemUser = true;
          uid = id;
          group = "home-assistant";
        };
        groups.home-assistant.gid = id;
      };

      systemd.tmpfiles.rules = map (dir: "d ${dir} 0750 ${toString id} ${toString id} - -") [stateDir matterDir];

      # The Matter fabric's keys are in matterDir: without them every device has to be paired again.
      cosmos.services.restic.paths = [stateDir matterDir];

      cosmos.k8s.tls.home-assistant.home-assistant.upstreams.${domain} = port;

      cosmos.k8s.isolation.home-assistant = {
        edge = [8443];
        to = {
          zigbee2mqtt = [1883];
          traccar = [8082];
          music-assistant = [8095];
        };
        internet = true;
      };

      cosmos.k8s.applications.home-assistant = {lib, ...}: {
        yamls = [lan.yaml];

        templates.webApp.home-assistant = {
          inherit image port;
          runAs = {
            uid = id;
            gid = id;
          };
          # A user namespace cannot mount the components' image volume.
          hostUsers = true;
          volumes.config = {
            path = stateDir;
            mountPath = "/config";
          };
          env = {
            TZ = "Europe/Amsterdam";
            HOME = "/tmp";
            PYTHONMALLOC = "mimalloc";
          };
        };

        resources = lib.mkMerge [
          matterData.resources
          {
            configMaps.home-assistant-automations.data = automations;
            configMaps.home-assistant.data = {
              "configuration.yaml" = configuration;
              "kiosk.js" = kiosk;
              "telstar.js" = telstarCard;
              "telstar-screen.yaml" = telstarScreen;
              "http.json" = httpStore;
              "system_policies.py" = policies;
            };

            deployments.home-assistant.spec.template = {
              metadata.annotations =
                # mDNS and Thread's IPv6 do not cross the pod network.
                lan.annotation
                # A changed config file does not restart the pod on its own.
                // {"checksum/config" = builtins.hashString "sha256" (configuration + builtins.toJSON automations + httpStore + policies + kiosk + telstarCard + telstarScreen);};
              spec = {
                # A missing include puts Home Assistant in recovery mode.
                initContainers.files = {
                  inherit image;
                  command = [
                    "sh"
                    "-ec"
                    ''
                      cd /config
                      touch automations.yaml scripts.yaml scenes.yaml
                      mkdir -p .storage
                      install -m 600 /settings/http.json .storage/http
                    ''
                  ];
                  securityContext = unprivileged;
                  volumeMounts = {
                    "/config".name = "config";
                    "/settings" = {
                      name = "settings";
                      readOnly = true;
                    };
                  };
                };
                containers.home-assistant = {
                  # The image's s6 init needs root.
                  command = ["python3" "-P" "-m" "homeassistant" "--config" "/config"];
                  securityContext = unprivileged;
                  volumeMounts = {
                    "/config/configuration.yaml" = {
                      name = "settings";
                      subPath = "configuration.yaml";
                      readOnly = true;
                    };
                    "/config/automations" = {
                      name = "automations";
                      readOnly = true;
                    };
                    "/config/telstar-screen.yaml" = {
                      name = "settings";
                      subPath = "telstar-screen.yaml";
                      readOnly = true;
                    };
                    "/config/www/kiosk.js" = {
                      name = "settings";
                      subPath = "kiosk.js";
                      readOnly = true;
                    };
                    "/config/www/telstar.js" = {
                      name = "settings";
                      subPath = "telstar.js";
                      readOnly = true;
                    };
                    "/usr/src/homeassistant/homeassistant/auth/permissions/system_policies.py" = {
                      name = "settings";
                      subPath = "system_policies.py";
                      readOnly = true;
                    };
                    "/config/custom_components" = {
                      name = "components";
                      readOnly = true;
                    };
                  };
                };
                # In this pod because its API has no login: only Home Assistant shares its loopback.
                containers.matter-server = {
                  image = "ghcr.io/matter-js/matterjs-server:1.6.2";
                  env = lib.mapAttrs (_: value: {inherit value;}) {
                    LISTEN_ADDRESS = "127.0.0.1";
                    PRIMARY_INTERFACE = "lan0";
                    BLE_PROXY = "true";
                    THREAD_REST_PROBE_PORT = "8080";
                    MATTER_LOG_FORMAT = "plain";
                    TZ = "Europe/Amsterdam";
                  };
                  securityContext = unprivileged;
                  volumeMounts."/data".name = "matter";
                };
                volumes = {
                  matter.persistentVolumeClaim.claimName = matterData.claim;
                  settings.configMap.name = "home-assistant";
                  automations.configMap.name = "home-assistant-automations";
                  components.image.reference = config.cosmos.k8s.imageRefs.home-assistant-components;
                };
              };
            };
          }
        ];
      };
    };
  };
}
