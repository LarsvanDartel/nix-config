# _edge — Gateway edge's passthrough port and route parent, the login and DNS shapes of k8s apps and the oauth2-proxy image.
rec {
  # Never pass --reverse-proxy: nothing in front strips X-Forwarded-Uri, which then skips the login.
  oauth2ProxyImage = "quay.io/oauth2-proxy/oauth2-proxy:v7.15.6";

  # Envoy's passthrough listener for gaia: the apps end TLS themselves.
  tlsPort = 8121;

  # The tls-passthrough entries that send these names from gaia to a port on this host.
  passthroughTo = port: host: domains:
    builtins.listToAttrs (map (name: {
        inherit name;
        value = "${host.meshAddress}:${toString port}";
      })
      domains);
  passthrough = passthroughTo tlsPort;

  parentRef = {
    name = "edge";
    namespace = "envoy-gateway-system";
  };

  # The hostname of an app's test instance.
  testDomain = name: "${name}-k8s.lvdar.nl";

  # A cosmos.k8s.tls entry for an app with no login of its own, mesh-only behind the shared one.
  gate = upstreams: {
    inherit upstreams;
    exposure = "mesh";
    login = {
      clientID = "mesh-apps";
      secret = "mesh-oidc";
    };
  };

  # That login's Secret in the app's namespace.
  gateSecret = namespace: {
    data = {
      client-secret.key = "mesh-apps/oauth-client-secret";
      cookie-secret = {
        key = "${namespace}/mesh-cookie-secret";
        generate = {
          rule = "hex";
          length = 16;
        };
      };
    };
  };

  # Mesh-only names: an address of their own (services.app-ingress), and over IPv4 Envoy's NodePort :443.
  meshDns = domains: {host, ...}:
    builtins.listToAttrs (map (name: {
        inherit name;
        value = [((import ../core/_networks.nix {}).meshAppAddress name) host.meshAddress];
      })
      domains);

  # Adds these names' login callbacks to the client the mesh-only apps share.
  meshOrigin = names: base:
    base
    // {
      oauth2 =
        (base.oauth2 or {})
        // {mesh-apps.originUrl = map (name: "https://${name}.lvdar.nl/oauth2/callback") names;};
    };
}
