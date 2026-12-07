# services.regexr — a self-hosted RegExr frontend at regexr.lvdar.nl: the JavaScript flavor only, no backend.
{
  den,
  inputs,
  ...
}: let
  defaultPort = 8094;
in {
  # The patch drops ads, analytics and the PHP-injected init, and limits it to the in-browser solver.
  tack.inputs.regexr = {
    url = "github:gskinner/regexr";
    type = "fetch";
    patches = ["patches/regexr/self-hosted.patch"];
    group = "services";
  };

  den.aspects.services.regexr = {
    includes = [den.aspects.services.nginx den.aspects.services.netbird.client];

    # Open: static files only. The PHP API (saving, community, PCRE) is not deployed, so
    # there is no user data and no server-side code behind it.
    netbird-service = {host, ...}: {
      regexr = {
        bearerAuth.enable = false;
        targets = [
          {
            peer = host.name;
            port = defaultPort;
          }
        ];
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
      inherit (lib.options) mkOption;
      inherit (lib.types) port;

      cfg = config.cosmos.services.regexr;
      src = inputs.regexr;

      # Upstream's gulp build pulls node-sass 4, which no current node builds; esbuild and dart-sass
      # do the same job. The libs set browser globals, so they stay classic scripts ahead of the bundle.
      regexr = pkgs.stdenvNoCC.mkDerivation {
        pname = "regexr";
        inherit ((lib.importJSON "${src}/package.json")) version;
        inherit src;

        nativeBuildInputs = [pkgs.esbuild pkgs.dart-sass];

        postPatch = ''
          substituteInPlace dev/src/docs/sidebar_content.js \
            --replace-fail ' (<%= build_date %>)' "" \
            --replace-fail '<%= build_version %>' "$version"
          substituteInPlace index.html \
            --replace-fail '<%= js_file %>' regexr.js \
            --replace-fail '<%= css_file %>' regexr.css
        '';

        buildPhase = ''
          runHook preBuild
          esbuild dev/src/app.js --bundle --minify --format=iife --global-name=regexr \
            --footer:js='regexr=regexr.default;' --outfile=bundle.js
          cat dev/lib/codemirror.js dev/lib/clipboard.js bundle.js > regexr.js
          printf '@import "../lib/codemirror";\n@import "colors";\n@import "regexr";\n' > dev/sass/default.scss
          sass --no-source-map --style=compressed --quiet dev/sass/default.scss regexr.css
          runHook postBuild
        '';

        installPhase = ''
          runHook preInstall
          mkdir -p $out
          cp -r index.html regexr.js regexr.css assets $out/
          runHook postInstall
        '';
      };
    in {
      options.cosmos.services.regexr.port = mkOption {
        type = port;
        default = defaultPort;
      };

      config = {
        cosmos.services.netbird.client.exposedPorts = [cfg.port];

        services.nginx.virtualHosts.regexr = {
          listen = [
            {
              addr = "0.0.0.0";
              inherit (cfg) port;
            }
          ];
          root = regexr;

          # Store paths all have mtime 1970, so the mtime ETag would keep an old build cached.
          extraConfig = ''
            ${config.cosmos.services.netbird.client.proxyRealIp}
            etag off;
            if_modified_since off;
            add_header Cache-Control "no-cache";
          '';
        };
      };
    };
  };
}
