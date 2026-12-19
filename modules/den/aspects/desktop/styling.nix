# desktop.styling — system stylix, every user's home styling, and the `cosmosStyling` theme data.
{
  den,
  inputs,
  lib,
  ...
}: let
  # accent: the base16 slot for noctalia's primary and the focused-window colour in niri and Umbriel.
  themes = {
    # Not everforest-dark-medium: its base05 (859289) is too dim for body text.
    everforest = {
      dark = "everforest";
      light = "everforest-light-medium";
      icons = "everforest";
      # Its green; stylix's noctalia target would take base0D, a blue.
      accent = "base0B";
      # Its blue, over the green accent: noctalia's menus highlight with a secondary-container tint of this.
      secondaryAccent = "base0D";
    };
    nord = {
      dark = "nord";
      light = "nord-light";
      icons = "nordzy";
      accent = "base0D";
      secondaryAccent = "base0B";
    };
  };
  theme = "everforest";
  # What the system (greeter, console, plymouth, niri's fallback colours) and
  # a fresh home start in; `theme light|dark` switches the session at runtime.
  defaultMode = "dark";
  modes = ["dark" "light"];

  # The flake input, not pkgs.base16-schemes (same tinted-theming files): the
  # palette is read at eval time, and a package path would make that IFD.
  schemeFile = mode: "${inputs.stylix.inputs.tinted-schemes}/base16/${themes.${theme}.${mode}}.yaml";

  fontsDir = ../home/desktop/_styling/fonts;
  fontFiles = lib.attrNames (lib.filterAttrs (n: t: t == "regular" && n != "default.nix" && lib.hasSuffix ".nix" n) (builtins.readDir fontsDir));

  # Relative to $HOME: `current` links to `dark` or `light`, each that mode's file farm (home.theme).
  stateDir = ".local/state/cosmos/theme";
in {
  tack.inputs.stylix = {
    url = "github:nix-community/stylix";
    group = "desktop";
    patches = [
      "patches/stylix/river-classic.patch"
      # Its k9s target writes a top-level `ui.skin`, which fails k9s's config schema.
      "patches/stylix/k9s-skin-setting.patch"
    ];
  };

  # Plain data, not read from the home user's stylix (a home→nixos cross-eval).
  _module.args.cosmosStyling = {
    inherit theme defaultMode modes schemeFile stateDir;
    iconTheme = themes.${theme}.icons;
    inherit (themes.${theme}) accent secondaryAccent;
    # Load-bearing: `terminal` also flips btop's/helix's `transparent`, or TUIs paint opaque boxes.
    # noctalia reads these by hand (_noctalia/home.nix); `applications` stays 1.0 deliberately.
    opacity = {
      terminal = 0.8;
      desktop = 0.8;
      popups = 0.8;
      applications = 1.0;
    };
    # Family names from home/desktop/_styling/fonts; resolve with `font`. Atkinson has no serif
    # cut, so serif requests get the sans rather than a less legible fallback.
    fonts = {
      serif = "Atkinson Hyperlegible Next";
      sansSerif = "Atkinson Hyperlegible Next";
      # The vector cut: identical at 13px, and still crisp at 26, 39… when zoomed.
      # "Atkinson Hyperlegible Mono" is installed to compare against.
      monospace = "Cozette Vector";
      emoji = "Noto Color Emoji";
      interface = "Atkinson Hyperlegible Next";
    };
    # base16.nix scheme attrs for a mode, equal to stylix's config.lib.stylix.colors under it.
    colors = pkgs: mode: (inputs.stylix.inputs.base16.lib {inherit pkgs lib;}).mkSchemeAttrs (schemeFile mode);
    # Raw files skip the fontModule submodule: fill in its defaults.
    font = pkgs: name:
      lib.findFirst (f: f.name == name) (throw "cosmosStyling: no font file named ${name}")
      (map (f:
          {
            recommendedSize = null;
            pixelGrid = null;
            boldFamily = null;
            fallbackFonts = [];
          }
          // import (fontsDir + "/${f}") {inherit pkgs lib;})
        fontFiles);

    # Built once per mode: each bin/ entry execs the runtime mode's variant, so a new launch
    # follows `theme`. share/ and desktop files are the default mode's. `mk` takes the mode.
    modal = pkgs: name: mk: let
      variants = lib.genAttrs modes mk;
      default = variants.${defaultMode};
      dispatch = pkgs.runCommand "${name}-modal-bin" {} ''
        mkdir -p $out/bin
        for bin in ${default}/bin/*; do
          bin=$(basename "$bin")
          cat >"$out/bin/$bin" <<EOF
        #!${pkgs.runtimeShell}
        case "\$(readlink "\$HOME/${stateDir}/current" 2>/dev/null)" in
        ${lib.concatMapStrings (mode: ''
            ${mode}) exec ${variants.${mode}}/bin/$bin "\$@" ;;
          '')
          modes}esac
        exec ${default}/bin/$bin "\$@"
        EOF
          chmod +x "$out/bin/$bin"
        done
      '';
    in
      pkgs.symlinkJoin {
        name = "${name}-modal";
        paths = [dispatch default];
        passthru = {inherit variants;};
      };
  };

  den.aspects.desktop.styling = {
    provides.to-users.includes = [den.aspects.home.styling den.aspects.home.theme];

    nixos = {
      imports = [
        inputs.stylix.nixosModules.stylix
        # stylix master lags nixpkgs' release bump; its release check would fail abort-on-warn.
        ({
          config,
          lib,
          ...
        }: {
          stylix.enableReleaseChecks =
            lib.warnIf (config.stylix.release == config.system.nixos.release)
            "modules/den/aspects/desktop/styling.nix: stylix ${config.stylix.release} matches NixOS again; drop enableReleaseChecks here and in home/desktop/styling.nix."
            false;
        })
      ];

      stylix = {
        enable = true;
        base16Scheme = schemeFile defaultMode;
        polarity = defaultMode;
        homeManagerIntegration = {
          followSystem = false;
          autoImport = true;
        };
      };
    };
  };
}
