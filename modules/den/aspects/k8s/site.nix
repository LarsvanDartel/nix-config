# k8s.site — lvdar.nl website and blog, on endeavour's k3s.
{
  den,
  inputs,
  ...
}: let
  edge = import ./_edge.nix;
  port = 3031;
in {
  # Off all_follow: its wasm-bindgen-cli must match its Cargo.lock, so it builds on its own pins.
  tack.inputs.site = {
    url = "git+https://tangled.org/lvdar.nl/site";
    exclude_follow = ["*"];
    group = "own";
  };

  den.aspects.k8s.site = {
    includes = [den.aspects.services.k3s];

    # www only: management rejects the apex as a proxy service, so gaia serves it via
    # netbird.localVhosts. The app 301s www to the apex.
    netbird-service = {host, ...}: {
      www = {
        bearerAuth.enable = false;
        targets = edge.targets {inherit host;};
      };
    };

    nixos = {
      config,
      pkgs,
      ...
    }: let
      site = inputs.site.packages.${pkgs.stdenv.hostPlatform.system}.default;

      # Also set in the webApp env, so the manifests show them; these make the image run alone.
      env = {
        LEPTOS_OUTPUT_NAME = "site";
        LEPTOS_SITE_ROOT = "${site}/share/site/site";
        LEPTOS_SITE_PKG_DIR = "pkg";
        LEPTOS_SITE_ADDR = "0.0.0.0:${toString port}";
        LEPTOS_ENV = "PROD";

        # The default would advertise localhost in feed and sitemap.
        SITE_BASE_URL = "https://lvdar.nl";
        SITE_TITLE = "Lars van Dartel";
        SITE_AUTHOR = "Lars van Dartel";
        SITE_CONTENT_INTERVAL = "60";
        SITE_SHOW_DRAFTS = "false";
        RUST_LOG = "info,hyper=warn,tower=warn";

        # Handled in-app: TLS ends on gaia, netbird-proxy forwards the original Host.
        SITE_REDIRECT_HOST = "www.lvdar.nl";

        # Must stay public: the pod has no git credentials.
        SITE_CONTENT_REPO = "https://tangled.org/lvdar.nl/blog";
        SITE_CONTENT_BRANCH = "main";
        SITE_CONTENT_SUBDIR = "";
        SITE_CONTENT_CHECKOUT = "/tmp/content";
      };
    in {
      cosmos.k8s = {
        images.site = pkgs.dockerTools.streamLayeredImage {
          name = "site";
          contents = [site pkgs.cacert pkgs.git];
          extraCommands = "mkdir -m 1777 tmp";
          config = {
            Entrypoint = ["${site}/bin/site"];
            Env = ["HOME=/tmp" "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"] ++ map (n: "${n}=${env.${n}}") (builtins.attrNames env);
            ExposedPorts."${toString port}/tcp" = {};
          };
        };

        applications.site.templates.webApp.site = {
          image = config.cosmos.k8s.imageRefs.site;
          inherit port env;
          hostnames = ["www.lvdar.nl" "lvdar.nl"];
        };
      };
    };
  };
}
