# _edge — the k3s gateway's NodePort, the netbird-service/kanidm-provision shapes of k8s apps and the oauth2-proxy sidecar image.
rec {
  gatewayPort = 8120;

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

  # One label under lvdar.nl: the shape netbird-proxy accepts and the public wildcard covers.
  testDomain = name: "${name}-k8s.lvdar.nl";

  targets = {host, ...}: [
    {
      peer = host.name;
      port = gatewayPort;
    }
  ];

  testService = name: {host, ...}: {
    "${name}-k8s" = {
      domain = testDomain name;
      bearerAuth.groups = ["netbird-k8s-test"];
      targets = targets {inherit host;};
    };
  };

  # Adds these names' login callbacks to the client the mesh-only apps share.
  meshOrigin = names: base:
    base
    // {
      oauth2 =
        (base.oauth2 or {})
        // {mesh-apps.originUrl = map (name: "https://${name}.lvdar.nl/oauth2/callback") names;};
    };

  testOrigin = {
    client,
    urls,
  }: {
    oauth2.${client}.originUrl = urls;
  };
}
