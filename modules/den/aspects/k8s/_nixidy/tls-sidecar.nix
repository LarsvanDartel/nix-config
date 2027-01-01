# tls-sidecar — renders one cosmos.k8s.tls entry: nginx ending TLS in the app's pod, its certificate and the route to it.
{lib}: {
  # The deployment, which also names the Certificate, Secret, Service and route.
  name,
  namespace,
  upstreams,
  selector,
  exposure,
  login,
}: let
  inherit (lib) attrNames concatStringsSep groupBy mapAttrsToList optional optionalAttrs;

  port = 8443;
  # Plain HTTP for the kubelet, whose probe would send no PROXY header to the TLS port.
  healthPort = 8449;
  # Behind a login, nginx talks to oauth2-proxy, which talks to the app.
  loginPort = 4180;
  proxyLogin = builtins.isAttrs login;
  public = exposure == "public";
  tls = "${name}-tls";
  hosts = attrNames upstreams;

  server = upstream: names: ''
    server {
      listen ${toString port} ssl${lib.optionalString public " proxy_protocol"};
      http2 on;
      server_name ${concatStringsSep " " names};
      location / {
        proxy_pass http://${
      if proxyLogin
      then "127.0.0.1:${toString loginPort}"
      else "__POD_IP__:${upstream}"
    };
      }
    }
  '';

  # The app sees the sidecar connect from the pod's own address, so its trusted proxy range stays 10.42.0.0/16.
  config = ''
    worker_processes 2;
    pid /tmp/nginx.pid;
    error_log /dev/stderr warn;
    events {
      worker_connections 4096;
    }
    http {
      access_log /dev/stdout combined;
      server_tokens off;
      client_body_temp_path /tmp/client;
      proxy_temp_path /tmp/proxy;
      fastcgi_temp_path /tmp/fastcgi;
      uwsgi_temp_path /tmp/uwsgi;
      scgi_temp_path /tmp/scgi;

      ssl_certificate /certs/tls.crt;
      ssl_certificate_key /certs/tls.key;
      ssl_protocols TLSv1.2 TLSv1.3;
      ssl_session_cache shared:tls:1m;
    ${lib.optionalString public ''
      set_real_ip_from 10.42.0.0/16;
      real_ip_header proxy_protocol;
    ''}
      map $http_upgrade $connection_upgrade {
        default upgrade;
        "" close;
      }
      client_max_body_size 0;
      large_client_header_buffers 4 32k;
      underscores_in_headers on;
      proxy_request_buffering off;
      proxy_buffering off;
      proxy_buffer_size 32k;
      proxy_buffers 8 32k;
      proxy_busy_buffers_size 64k;
      proxy_read_timeout 1d;
      proxy_send_timeout 1d;
      proxy_http_version 1.1;
      proxy_set_header Host $host;
      proxy_set_header X-Forwarded-Host $host;
      proxy_set_header X-Forwarded-Proto https;
      proxy_set_header X-Forwarded-For $remote_addr;
      proxy_set_header X-Real-IP $remote_addr;
      proxy_set_header Upgrade $http_upgrade;
      proxy_set_header Connection $connection_upgrade;

      server {
        listen ${toString healthPort};
        access_log off;
        return 204;
      }

    ${concatStringsSep "" (mapAttrsToList server (groupBy (host: toString upstreams.${host}) hosts))}}
  '';

  # Reloaded on a timer so a renewed certificate is picked up.
  script = ''
    sed "s/__POD_IP__/$POD_IP/g" /etc/nginx-tls/nginx.conf >/tmp/nginx.conf
    (while sleep 21600; do nginx -c /tmp/nginx.conf -s reload; done) &
    exec nginx -c /tmp/nginx.conf -g 'daemon off;'
  '';

  hardened = {
    allowPrivilegeEscalation = false;
    readOnlyRootFilesystem = true;
    capabilities.drop = ["ALL"];
  };

  secretEnv = key: {
    valueFrom.secretKeyRef = {
      name = login.secret;
      inherit key;
    };
  };

  oauth2Proxy = {
    image = (import ../_edge.nix).oauth2ProxyImage;
    args =
      [
        "--provider=oidc"
        "--oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/${login.clientID}"
        "--client-id=${login.clientID}"
        "--http-address=127.0.0.1:${toString loginPort}"
        "--upstream=http://127.0.0.1:${toString upstreams.${builtins.head hosts}}"
        "--redirect-url=https://${builtins.head hosts}/oauth2/callback"
        # kanidm's scope map decides who may log in, and an account need not have an address.
        "--email-domain=*"
        "--oidc-email-claim=sub"
        "--code-challenge-method=S256"
        "--skip-provider-button"
        "--upstream-timeout=1h"
        # --whitelist-domain is required: with an empty list, --reverse-proxy rejects every redirect.
        "--reverse-proxy"
        "--whitelist-domain=${builtins.head hosts}"
        "--cookie-secure=true"
      ]
      ++ map (route: "--skip-auth-route=${route}") login.skipRoutes;
    env = {
      OAUTH2_PROXY_CLIENT_SECRET = secretEnv "client-secret";
      OAUTH2_PROXY_COOKIE_SECRET = secretEnv "cookie-secret";
    };
    securityContext = hardened;
  };

  route = {
    apiVersion = "gateway.networking.k8s.io/v1";
    kind = "TLSRoute";
    metadata = {inherit name namespace;};
    spec = {
      parentRefs = [
        ((import ../_edge.nix).parentRef
          // {
            sectionName =
              if public
              then "tls"
              else "mesh";
          })
      ];
      hostnames = hosts;
      rules = [
        {
          backendRefs = [
            {
              name = tls;
              inherit port;
            }
          ];
        }
      ];
    };
  };
in
  lib.throwIf (!public && login == null) "cosmos.k8s.tls ${namespace}/${name}: a mesh-only app needs a login"
  (lib.throwIf (proxyLogin && builtins.length (lib.unique (builtins.attrValues upstreams)) != 1) "cosmos.k8s.tls ${namespace}/${name}: a login serves one upstream port"
    {
      resources = {
        configMaps.${tls}.data."nginx.conf" = config;

        deployments.${name}.spec.template = {
          metadata.annotations."checksum/tls" = builtins.hashString "sha256" (config + script);
          spec = {
            containers =
              {
                tls = {
                  image = "nginxinc/nginx-unprivileged:1.30.6-alpine";
                  command = ["/bin/sh" "-c" script];
                  env.POD_IP.valueFrom.fieldRef.fieldPath = "status.podIP";
                  ports.tls.containerPort = port;
                  readinessProbe.httpGet = {
                    path = "/";
                    port = healthPort;
                  };
                  volumeMounts = {
                    "/certs" = {
                      name = "tls-certs";
                      readOnly = true;
                    };
                    "/etc/nginx-tls" = {
                      name = "tls-config";
                      readOnly = true;
                    };
                    "/tmp".name = "tls-tmp";
                  };
                  securityContext =
                    hardened
                    // {
                      runAsUser = 101;
                      runAsGroup = 101;
                      runAsNonRoot = true;
                    };
                };
              }
              // optionalAttrs proxyLogin {oauth2-proxy = oauth2Proxy;};
            volumes = {
              tls-certs.secret.secretName = tls;
              tls-config.configMap.name = tls;
              tls-tmp.emptyDir = {};
            };
          };
        };

        services.${tls}.spec = {
          inherit selector;
          ports.tls = {
            inherit port;
            targetPort = port;
          };
        };
      };

      yamls = map builtins.toJSON ([
          {
            apiVersion = "cert-manager.io/v1";
            kind = "Certificate";
            metadata = {
              name = tls;
              inherit namespace;
            };
            spec = {
              secretName = tls;
              dnsNames = hosts;
              issuerRef = {
                name = "letsencrypt";
                kind = "ClusterIssuer";
              };
            };
          }
          route
        ]
        # Envoy passes the visitor's address on to the sidecar.
        ++ optional public {
          apiVersion = "gateway.envoyproxy.io/v1alpha1";
          kind = "BackendTrafficPolicy";
          metadata = {inherit name namespace;};
          spec = {
            targetRefs = [
              {
                group = "gateway.networking.k8s.io";
                kind = "TLSRoute";
                inherit name;
              }
            ];
            proxyProtocol.version = "V2";
          };
        });
    })
