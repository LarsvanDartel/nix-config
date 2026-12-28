# k8s.regexr — a self-hosted RegExr frontend at regexr.lvdar.nl: the JavaScript flavor only, no backend, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;
  port = 8080;
in {
  # The patch drops ads, analytics and the PHP-injected init, and limits it to the in-browser solver.
  tack.inputs.regexr = {
    url = "github:gskinner/regexr";
    type = "fetch";
    patches = ["patches/regexr/self-hosted.patch"];
    group = "services";
  };

  den.aspects.k8s.regexr = {
    includes = [den.aspects.services.k3s];

    # Open: static files only. The PHP API (saving, community, PCRE) is not deployed, so
    # there is no user data and no server-side code behind it.
    netbird-service = {host, ...}: {
      regexr = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {
      config,
      lib,
      pkgs,
      ...
    }: let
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
      cosmos.k8s = {
        images.regexr = pkgs.dockerTools.streamLayeredImage {
          name = "regexr";
          contents = [pkgs.static-web-server regexr];
          config = {
            # Store paths all have mtime 1970, so the mtime ETag would keep an old build cached.
            Entrypoint = [
              (lib.getExe pkgs.static-web-server)
              "--root"
              "${regexr}"
              "--port"
              (toString port)
              "--cache-control-headers"
              "false"
              "--compression"
              "false"
            ];
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        isolation.regexr.edge = [port];

        applications.regexr.templates.webApp.regexr = {
          image = config.cosmos.k8s.imageRefs.regexr;
          inherit port;
          hostnames = ["regexr.lvdar.nl"];
        };
      };
    };
  };
}
