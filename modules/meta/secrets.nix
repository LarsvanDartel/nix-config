# secrets — the fleet's sops key manifest, `nix run .#secrets` and checks.secrets.
{
  config,
  inputs,
  lib,
  ...
}: let
  inherit (builtins) attrNames attrValues concatLists hasAttr head length map;
  inherit (lib) foldl' lessThan filter optional sort throwIf unique;

  root = builtins.unsafeDiscardStringContext (toString inputs.nix-secrets) + "/";
  rel = f: lib.removePrefix root (builtins.unsafeDiscardStringContext (toString f));

  # Each <<sops:file:key>> placeholder in a template names a key the template reads.
  templateRefs = t:
    if t == null
    then []
    else filter builtins.isList (builtins.split "<<sops:([^:>]+):([^>]+)>>" t);

  secretEntry = host: s:
    throwIf (s.format != "yaml") "secrets: ${host}: ${s.key} has format ${s.format}; only yaml is supported" {
      inherit host;
      file = rel s.sopsFile;
      inherit (s) key generate;
    };

  k8sEntries = host: c:
    concatLists (lib.mapAttrsToList (_: namespace:
      concatLists (lib.mapAttrsToList (_: secret:
          concatLists (lib.mapAttrsToList (_: d:
              optional (d.key != null) {
                inherit host;
                file = rel (
                  if d.file == "common"
                  then c.cosmos.security.sops.commonFile
                  else c.sops.defaultSopsFile
                );
                inherit (d) key generate;
              }
              ++ map (m: {
                inherit host;
                file = builtins.unsafeDiscardStringContext (builtins.elemAt m 0);
                key = builtins.elemAt m 1;
                generate = null;
              }) (templateRefs d.template))
            secret.data))
        namespace)) (c.cosmos.k8s.secrets or {}));

  entries = concatLists (map (host: let
    c = config.flake.nixosConfigurations.${host}.config;
  in
    map (secretEntry host) (attrValues c.sops.secrets)
    ++ concatLists (map (u: map (secretEntry host) (attrValues (u.sops.secrets or {}))) (attrValues (c.home-manager.users or {})))
    ++ k8sEntries host c) (attrNames config.flake.nixosConfigurations));

  # Merged by (file, key): every host that declares the key, and every generate rule declared for it.
  merged =
    foldl' (acc: e: let
      k = "${e.file}|${e.key}";
      prev =
        acc.${
          k
        } or {
          hosts = [];
          generates = [];
        };
    in
      acc
      // {
        ${k} = {
          inherit (e) file key;
          hosts = prev.hosts ++ [e.host];
          generates = prev.generates ++ optional (e.generate != null) e.generate;
        };
      }) {}
    entries;

  finalize = m: let
    specs = unique m.generates;
    generate =
      if length specs > 1
      then throw "secrets: ${m.file}: ${m.key} has conflicting generate rules"
      else if specs == []
      then null
      else head specs;
    g = generate;
    missing = filter (d: !hasAttr "${m.file}|${d}" merged) (
      if g == null
      then []
      else g.dependencies
    );
  in
    throwIf (g != null && g.rule == "script" && g.script == null) "secrets: ${m.file}: ${m.key}: rule script needs a script"
    (throwIf (missing != []) "secrets: ${m.file}: ${m.key} depends on ${head missing}, which no module declares in that file" {
      inherit (m) file key;
      hosts = sort lessThan (unique m.hosts);
      inherit generate;
    });

  manifest = map finalize (attrValues merged);
in {
  perSystem = {
    pkgs,
    system,
    ...
  }: let
    python = pkgs.python3.withPackages (ps: [ps.pyyaml]);
    manifestFile = pkgs.writeText "secrets-manifest.json" (builtins.toJSON manifest);
  in
    lib.mkIf (system == "x86_64-linux") {
      packages.secrets = pkgs.writeShellApplication {
        name = "secrets";
        meta.description = "Generate missing sops keys from their declared rules (generate), or check nix-secrets against the manifest (check).";
        runtimeInputs = [python pkgs.sops pkgs.age pkgs.openssl pkgs.apacheHttpd pkgs.util-linux pkgs.coreutils pkgs.wireguard-tools];
        text = ''exec python3 ${./_secrets.py} --manifest ${manifestFile} "$@"'';
      };

      checks.secrets = pkgs.runCommand "secrets" {nativeBuildInputs = [python];} ''
        python3 ${./_secrets.py} --manifest ${manifestFile} check --root ${inputs.nix-secrets} && touch $out
      '';
    };
}
