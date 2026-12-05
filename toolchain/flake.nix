{
  description = "Toolchains of the shared C++ dependencies: default (CMake, Ninja, Autotools, GCC, MinGW on Linux), graphics (+ OpenGL, X11, Wayland)";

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
    in
    {
      devShells = forEachSystem (
        pkgs:
        let
          windowsCross = pkgs.pkgsCross.mingw-msvcrt-x86_64 or pkgs.pkgsCross.mingwW64;
          default = pkgs.mkShell {
            packages = [
              pkgs.cmake
              pkgs.ninja
              pkgs.gnumake
              pkgs.autoconf
              pkgs.automake
              pkgs.libtool
              pkgs.pkg-config
              pkgs.git
            ]
            ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
              windowsCross.stdenv.cc
              windowsCross.buildPackages.binutils
            ];
          };
        in
        {
          inherit default;
          graphics = pkgs.mkShell {
            inputsFrom = [ default ];
            buildInputs = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
              pkgs.libGL
              (pkgs.libx11 or pkgs.xorg.libX11)
              pkgs.wayland
            ];
          };
        }
      );

      formatter = forEachSystem (pkgs: pkgs.nixfmt);
    };
}
