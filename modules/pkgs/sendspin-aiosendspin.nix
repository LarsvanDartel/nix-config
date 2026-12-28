# sendspin — built against the aiosendspin 10 it requires; nixpkgs pairs it with 14, which it cannot import (nixpkgs PR #608411).
{...}: {
  nixpkgs.overlays = [
    (_final: prev: {
      sendspin = let
        inherit (prev) lib;
        tooNew = lib.any (d: (d.pname or null) == "aiosendspin" && lib.versionAtLeast d.version "11") prev.sendspin.propagatedBuildInputs;
        python = prev.python3.override {
          self = python;
          packageOverrides = pyFinal: pyPrev: {
            aiosendspin = pyPrev.aiosendspin.overridePythonAttrs (old: rec {
              version = "10.2.2";
              src = old.src.override {
                tag = version;
                hash = "sha256-Y8DXmuoQHXA3dtnQVGjp0sQX3R4NYjQVU2JtpsorqRQ=";
              };
              dependencies = old.dependencies ++ [pyFinal.orjson];
              # Its tests measure real time, which fails under the emulation telstar is built with.
              doCheck = !prev.stdenv.hostPlatform.isAarch64;
            });
            aiosendspin-mpris = pyPrev.aiosendspin-mpris.overridePythonAttrs (old: rec {
              version = "2.1.1";
              src = old.src.override {
                tag = "v${version}";
                hash = "sha256-hOF6rTm0pppk+J7tTVaLDK5C1ofGXz1YU6RVGm92geQ=";
              };
              # Its pyproject.toml already has the right version, on which the version patch hook fails.
              nativeBuildInputs = [];
            });
          };
        };
      in
        lib.warnIf (prev.sendspin.version != "9.1.0" || !tooNew) ''
          modules/pkgs/sendspin-aiosendspin.nix: nixpkgs' sendspin is now ${prev.sendspin.version}, or no longer takes aiosendspin 11 or later.
          Check whether it builds unpatched; delete this file or bump this guard.
        ''
        (python.pkgs.toPythonApplication python.pkgs.sendspin);
    })
  ];
}
