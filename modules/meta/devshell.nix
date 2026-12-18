# devshell — the default dev shell (make-shell); installs the git hooks on entry.
{inputs, ...}: {
  tack.inputs.make-shell = {
    url = "github:nicknovitski/make-shell";
    group = "infra";
  };

  imports = [inputs.make-shell.flakeModules.default];

  perSystem = {
    config,
    inputs',
    pkgs,
    ...
  }: {
    make-shells.default = {
      packages = with pkgs; [
        nix
        rom
        git
        pre-commit
        deadnix
        mdbook
        kubectl
        kubelogin-oidc
        k9s
        stern
        kubernetes-helm
        argocd
        kubectl-cnpg
        kubeconform
        inputs'.tack.packages.tack
        inputs'.launchpad.packages.nvim-nix
      ];
      # tack reads nix.conf access-tokens only when asked; voyager keeps its GitHub token there.
      env.TACK_NIX_CONF_TOKENS = "1";
      shellHook = config.pre-commit.installationScript;
    };
  };
}
