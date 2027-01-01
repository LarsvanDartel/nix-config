# k8s.flaresolverr — Cloudflare challenge solver for suwayomi and prowlarr, cluster-internal only, on endeavour's k3s.
{den, ...}: {
  den.aspects.k8s.flaresolverr = {
    includes = [den.aspects.services.k3s];

    nixos.cosmos.k8s.isolation.flaresolverr.internet = true;

    nixos.cosmos.k8s.applications.flaresolverr = {
      # Controller layer: the consumers (wave 50) need the Service at start.
      annotations."argocd.argoproj.io/sync-wave" = "40";

      # No cosmos.k8s.tls entry, so no route: an unauthenticated arbitrary-URL fetcher must never be routed from outside.
      templates.webApp.flaresolverr = {
        image = "ghcr.io/flaresolverr/flaresolverr:v3.5.2";
        port = 8191;
        env.LOG_LEVEL = "info";
      };
    };
  };
}
