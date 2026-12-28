# k8s.site — lvdar.nl website and blog, on endeavour's k3s.
{den, ...}: let
  edge = import ./_edge.nix;
  pinRev = import ./_pin-rev.nix;
  port = 3031;
in {
  # Only its commit: the repo's CI pushes the image tagged with it.
  tack.inputs.site = {
    url = "git+https://tangled.org/lvdar.nl/site";
    type = "fetch";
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

    nixos = {config, ...}: let
      # Deployment settings; the image sets its own LEPTOS_* paths.
      env = {
        LEPTOS_SITE_ADDR = "0.0.0.0:${toString port}";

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
        ciImages.site = pinRev "site";

        isolation.site = {
          edge = [port];
          internet = true;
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
