# _sops-generate — the `generate` option of a sops key, shared by sops.secrets (NixOS, home-manager) and cosmos.k8s.secrets.
{lib}:
lib.mkOption {
  type = with lib.types;
    nullOr (submodule {
      options = {
        rule = lib.mkOption {type = enum ["alnum" "hex" "base64" "prompt" "script"];};
        length = lib.mkOption {
          type = ints.positive;
          default = 32;
          description = "alnum: characters; hex and base64: random bytes.";
        };
        script = lib.mkOption {
          type = nullOr str;
          default = null;
          description = "rule = script: bash that prints the value; each dependency's value is the file $deps/<key with / replaced by __>.";
        };
        dependencies = lib.mkOption {
          type = listOf str;
          default = [];
          description = "rule = script: keys of the same sops file, generated first.";
        };
        description = lib.mkOption {
          type = str;
          default = "";
          description = "rule = prompt: shown when asking for the value.";
        };
      };
    });
  default = null;
  description = "How `nix run .#secrets -- generate` creates this key when the sops file lacks it; null asks for it like rule = prompt.";
}
