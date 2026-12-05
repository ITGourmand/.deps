{
  description = "Shared C++ dependencies: build shells for Linux, Windows (MinGW, from Linux) and macOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      forEachSystem = makeOutputs: nixpkgs.lib.genAttrs systems (system: makeOutputs nixpkgs.legacyPackages.${system});
      buildTools = packages: [
        packages.cmake
        packages.ninja
        packages.gnumake
        packages.autoconf
        packages.automake
        packages.libtool
        packages.pkg-config
        packages.git
      ];
    in
    {
      devShells = forEachSystem (
        pkgs:
        let
          default = pkgs.mkShell {
            NIX_NO_SELF_RPATH = true;
            packages = buildTools pkgs;
          };
          windowsCross = pkgs.pkgsCross.mingw-msvcrt-x86_64 or pkgs.pkgsCross.mingwW64;
          windowsThreads = windowsCross.windows.pthreads;
        in
        {
          inherit default;
          graphics = default.overrideAttrs (previous: {
            nativeBuildInputs =
              previous.nativeBuildInputs ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [ pkgs.wayland-scanner ];
            buildInputs =
              (previous.buildInputs or [ ])
              ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
                pkgs.libGL
                (pkgs.libx11 or pkgs.xorg.libX11)
                (pkgs.libxcb or pkgs.xorg.libxcb)
                (pkgs.libxext or pkgs.xorg.libXext)
                (pkgs.libxrandr or pkgs.xorg.libXrandr)
                (pkgs.libxinerama or pkgs.xorg.libXinerama)
                (pkgs.libxcursor or pkgs.xorg.libXcursor)
                (pkgs.libxi or pkgs.xorg.libXi)
                pkgs.libxkbcommon
                pkgs.wayland
              ];
          });
        }
        // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          windows = windowsCross.mkShell {
            NIX_NO_SELF_RPATH = true;
            WINDOWS_PTHREADS = windowsThreads;
            nativeBuildInputs = buildTools windowsCross.buildPackages;
            buildInputs = [ windowsThreads ];
          };
        }
      );

      checks = forEachSystem (pkgs: {
        shellcheck = pkgs.runCommand "deps-shellcheck" { nativeBuildInputs = [ pkgs.shellcheck ]; } ''
          cd ${self}
          shellcheck deps.sh
          shellcheck --shell=bash --exclude=SC2034,SC2154 */recipe.sh
          touch $out
        '';
      });

      formatter = forEachSystem (pkgs: pkgs.nixfmt);
    };
}
