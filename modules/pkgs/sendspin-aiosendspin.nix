# sendspin — built against the aiosendspin 10 it requires (nixpkgs PR #608411), and recovering when its audio stream breaks.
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
            # PortAudio PR #1038, rebased: an ALSA error repeated forever, and nothing could stop the stream.
            sounddevice = pyPrev.sounddevice.override {
              portaudio = prev.portaudio.overrideAttrs (old: {
                patches = (old.patches or []) ++ [./_sendspin/portaudio-alsa-error-loop.patch];
              });
            };
            # Else it queues music for a broken stream without end, and stays silent.
            sendspin = pyPrev.sendspin.overridePythonAttrs (old: {
              patches = (old.patches or []) ++ [./_sendspin/reopen-failed-stream.patch];
            });
          };
        };
      in
        lib.warnIf (prev.sendspin.version != "9.1.0" || !tooNew || prev.portaudio.version != "190700_20210406") ''
          modules/pkgs/sendspin-aiosendspin.nix: nixpkgs' sendspin is now ${prev.sendspin.version}, its portaudio ${prev.portaudio.version}, or it no longer takes aiosendspin 11 or later.
          Check which of the overrides and _sendspin/ patches are still needed; delete them or bump this guard.
        ''
        (python.pkgs.toPythonApplication python.pkgs.sendspin);
    })
  ];
}
