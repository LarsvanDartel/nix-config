# _oauth2-proxy — a per-app oauth2-proxy unit against kanidm and the nginx auth_request locations that gate a vhost with it.
{
  config,
  lib,
  pkgs,
}: {
  # kanidm client id; secrets are keys/<name>/oauth-client-secret and keys/<name>/cookie-secret.
  name,
  description,
  port,
  # One domain gets a fixed callback URL; with several, oauth2-proxy builds it from
  # X-Forwarded-Host, so one proxy serves every vhost.
  domains,
  # preferred_username: kanidm persons without a mail address otherwise fail the callback with a 500.
  emailClaim ? null,
  groupsClaim ? null,
}: let
  inherit (lib) optional optionalString;

  fixed = builtins.length domains == 1;
  upstream = "http://127.0.0.1:${toString port}";
  secret = key: config.sops.secrets."keys/${name}/${key}".path;

  # --whitelist-domain is required: with an empty list, --reverse-proxy rejects every redirect.
  flags =
    [
      "--http-address=127.0.0.1:${toString port}"
      "--provider=oidc"
      "--oidc-issuer-url=https://auth.lvdar.nl/oauth2/openid/${name}"
      "--client-id=${name}"
      "--client-secret-file=%d/client-secret"
      "--cookie-secret-file=%d/cookie-secret"
      "--upstream=static://202"
      "--email-domain=*"
      "--set-xauthrequest"
      "--reverse-proxy"
      "--trusted-proxy-ip=127.0.0.1/32"
      "--trusted-proxy-ip=::1/128"
      "--code-challenge-method=S256"
      "--skip-provider-button"
    ]
    ++ optional fixed "--redirect-url=https://${builtins.head domains}/oauth2/callback"
    ++ optional (emailClaim != null) "--oidc-email-claim=${emailClaim}"
    ++ optional (groupsClaim != null) "--oidc-groups-claim=${groupsClaim}"
    ++ map (domain: "--whitelist-domain=${domain}") domains;
in {
  # Hand-rolled: services.oauth2-proxy is a singleton, so one unit per app needs its own.
  unit = {
    inherit description;
    after = ["network.target" "kanidm.service"];
    wantedBy = ["multi-user.target"];
    serviceConfig = {
      DynamicUser = true;
      LoadCredential = [
        "client-secret:${secret "oauth-client-secret"}"
        "cookie-secret:${secret "cookie-secret"}"
      ];
      ExecStart = lib.concatStringsSep " \\\n  " ([(lib.getExe pkgs.oauth2-proxy)] ++ flags);
      Restart = "on-failure";
      # OIDC discovery runs once at startup against the public issuer and can race kanidm early in boot.
      RestartSec = "10s";
    };
    unitConfig = {
      StartLimitIntervalSec = "15min";
      StartLimitBurst = 60;
    };
  };

  # Server-level, so every location (tryFiles targets included) is gated.
  serverConfig = ''
    auth_request /oauth2/auth;
    error_page 401 = @redirectToAuth2ProxyLogin;
  '';

  # Hand-written equivalent of oauth2-proxy-nginx.nix.
  locations = {
    allowedGroups ? [],
  }: {
    "= /oauth2/auth" = {
      proxyPass =
        "${upstream}/oauth2/auth"
        + optionalString (allowedGroups != []) "?allowed_groups=${lib.concatStringsSep "," allowedGroups}";
      extraConfig = ''
        auth_request off;
        ${optionalString fixed "proxy_set_header X-Scheme https;"}
        proxy_set_header Content-Length "";
        proxy_pass_request_body off;
      '';
    };

    # No trailing slash on proxyPass: with one, /oauth2/start reaches oauth2-proxy as bare /start.
    "/oauth2/" =
      if fixed
      then {
        proxyPass = upstream;
        extraConfig = ''
          auth_request off;
          proxy_set_header X-Scheme https;
          proxy_set_header X-Auth-Request-Redirect https://$host$request_uri;
        '';
      }
      else {
        # Behind the edge $scheme is http; oauth2-proxy builds the callback URL from these.
        proxyPass = upstream;
        recommendedProxySettings = false;
        extraConfig = ''
          auth_request off;
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-Host $host;
          proxy_set_header X-Forwarded-Proto https;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        '';
      };

    "@redirectToAuth2ProxyLogin" = {
      return = "307 https://${
        if fixed
        then builtins.head domains
        else "$host"
      }/oauth2/start?rd=https://$host$request_uri";
      extraConfig = "auth_request off;";
    };
  };
}
