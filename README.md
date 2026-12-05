# .deps

C++ dependencies shared by the projects of `~/Projets/CPP`, built for Linux, Windows (MinGW) and macOS, and linked
into each project as `include/<NAME>`.

```
.deps/
├── deps.sh                 the engine
├── flake.nix               build shells: default, graphics (+ OpenGL, X11, XCB, Wayland), windows (MinGW, Linux)
├── .github/                Dependabot on the submodules, build of the dependencies a pull request changes
└── <NAME>/
    ├── recipe.sh           what to fetch and how to build it
    ├── flake.nix           optional: replaces the root flake for this dependency (same shell names)
    ├── <repository>/       the sources: a pinned submodule (a plain clone when .deps is not a git repository)
    ├── .build/<os>/        the builds, and <os>.log
    └── install/<os>/{bin,include,lib,compile-flags,link-flags}
```

## Commands

```sh
./deps.sh                       # update everything: sources (fast-forward), builds, installs, pins
./deps.sh update ABSEIL BGFX    # only those
./deps.sh build MIMALLOC        # rebuild the pinned version
./deps.sh link ../MyProject ABSEIL MIMALLOC
./deps.sh unlink ../MyProject MIMALLOC
./deps.sh list                  # version, installed platforms, projects using it
./deps.sh options ABSEIL        # the library's configuration options
./deps.sh interface ABSEIL      # what CMake and pkg-config ask of projects, next to the recipe
./deps.sh add FMT https://github.com/fmtlib/fmt.git
./deps.sh init                  # make .deps a git repository, the sources become submodules
```

`-v` shows the whole build output; otherwise it goes to `<NAME>/.build/<os>.log`, and a failure shows the first error.
A failing dependency or platform does not stop the others; the final summary says what changed, what failed and which
projects will rebuild.

Each platform builds in a shell of `flake.nix`: the recipe's `environment` (`default` or `graphics`) for linux and
macos, `windows` for Windows, whose MinGW compiler and libraries (winpthreads) target Windows only, so no Linux header
leaks into a Windows build. `DEPS_WITHOUT_NIX=1` uses the system tools instead, `JOBS=8` sets the parallelism,
`MACOS_MINIMUM=14.0` the minimum macOS version. `nix flake check` runs shellcheck on the engine and the recipes,
`nix fmt` formats the flake.

The path of `.deps` must not contain a space: make (autotools, the projects' Makefile) and the Nix compiler wrappers
would split it in two, so `deps.sh` refuses to build there.

## Git repository and submodules

`deps.sh init` creates the repository, turns each existing clone into a submodule (at its current commit, without
downloading it again) and commits the recipes, the engine and the flake. A commit of `.deps` then fixes the exact
version of every dependency:

- `deps.sh update` moves each submodule to the tip of its recipe's branch, fast-forward only, builds, then commits the
  new pins of the dependencies that build. The others keep their pin; their sources stay on the new version so the
  recipe can be fixed, and `deps.sh build NAME` goes back to the pin.
- `deps.sh build` builds the pinned versions, initializing the missing submodules. On another machine: `git clone`
  `.deps`, then `deps.sh build`.
- On GitHub, Dependabot opens one pull request per submodule that moved, every week, and the CI builds the dependencies
  it touches (Linux and Windows on Ubuntu, macOS on a Mac): merge when green, then `git pull` and `deps.sh build`.

Nix reads the flake through git, so it only sees tracked files: `git add` a new flake before using it, and commit
`flake.lock` so the toolchain is the same everywhere (`nix flake update` moves it). Outside a git repository, Nix would
copy the whole of `.deps`, sources and builds included, into the store: `deps.sh` then asks for `deps.sh init` or
`DEPS_WITHOUT_NIX=1`.

## Recipe

```sh
repository=https://github.com/abseil/abseil-cpp.git
branch=                         # empty: the repository's default branch
revision=                       # a tag or a commit, to force a version instead of following the branch
submodules=false
environment=default             # shell of flake.nix for linux and macos (graphics: + OpenGL, X11, XCB, Wayland)
build_system=cmake              # cmake, autotools or custom (build_custom function)
platforms=(linux windows macos)
cmake_options=(-DBUILD_SHARED_LIBS=OFF -DABSL_BUILD_TESTING=OFF)
cmake_options_windows=()        # added for one platform (likewise compile_flags_linux, link_flags_macos…)
configure_options=()            # autotools; also make_targets, install_targets, prepare_sources
finish_install() { rm -f lib/libfoo_pic.a; }  # optional, run in the install before comparing it ($1 = os)
compile_flags=()                # what its headers ask of projects: -DX=1, -isystem @root@/include/subfolder
link_flags_windows=()           # system libraries its .a files need: -lgdi32
```

`compile_flags` and `link_flags` are written to `install/<os>/compile-flags` and `link-flags`; the template's Makefile
adds them to compiling and linking, `@root@` standing for `include/<NAME>/<os>`.

## What is automatic

- The sources: clone or submodule on the first run, then fast-forward updates only. An update refuses tracked local
  changes (submodules included), an origin that is not the recipe's, a clone on another branch, and a branch that no
  longer extends the pin (rewritten history).
- Building every platform the machine can target: linux and windows (MinGW) from Linux, macos from a Mac. The layout is
  normalized to `bin`, `include`, `lib` (`lib64` goes into `lib`), and the code is built with `-fPIC` so it can go into
  a Python module.
- An install is prepared aside and replaces the previous one only when its content changes; `install/<os>/.installed`
  then dates the change, and the projects' Makefile recompiles and relinks what depends on it.
- Handing everything to the linked projects: headers, libraries, `compile-flags`, `link-flags`, shared libraries copied
  next to the programs.
- The pins: committed only when the new version builds.
- A warning when a shared library gets installed while a static one was wanted.
- For `add`: the build system (CMake or Autotools) and the submodules are detected, a default recipe is written.

## What stays a human decision

- Each library's own options (tests, tools, malloc override…): `deps.sh options NAME` lists them, the recipe sets them
  once.
- A dependency's system packages: `environment=graphics` in the recipe, or a new shell in `flake.nix` shared by the
  dependencies that need it (a `flake.nix` of the dependency itself must provide every shell it uses, `windows`
  included).
- What the library imposes on its users (`compile_flags`, `link_flags`): `deps.sh interface NAME` shows what CMake and
  pkg-config export, but with CMake-only expressions, target names instead of options, omissions (gdi32 under MinGW)
  and traps (`-lstdc++` would undo `-static-libstdc++`). It is translated once in the recipe, then every project
  benefits.
- The platforms it really supports: try, then remove from `platforms` the ones that fail.
- macOS: only on a Mac (Apple's SDK is needed).
- The projects' CI: their `include/<NAME>` links point to `../../.deps`, which the CI has to clone and build next to the
  project.
