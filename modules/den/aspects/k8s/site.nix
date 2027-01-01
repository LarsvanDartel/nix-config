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

    # The app 301s www to the apex.
    tls-passthrough = {host, ...}: edge.passthrough host ["lvdar.nl" "www.lvdar.nl"];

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

        # Handled in-app: the TLS sidecar forwards the original Host.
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

        tls.site.site.upstreams = {
          "lvdar.nl" = port;
          "www.lvdar.nl" = port;
        };

        isolation.site = {
          edge = [8443];
          internet = true;
        };

        applications.site.templates.webApp.site = {
          image = config.cosmos.k8s.imageRefs.site;
          inherit port env;
        };
      };
    };
  };
}
