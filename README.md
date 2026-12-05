# .deps

Dépendances C++ partagées entre les projets de `~/Projets/CPP`, construites pour Linux, Windows (MinGW) et macOS, et
reliées aux projets par un lien `include/<NOM>`.

```
.deps/
├── deps.sh                 le moteur
├── toolchain/flake.nix     CMake, Ninja, Autotools, GCC, MinGW (sous Linux) ; shells default et graphics
├── .github/                Dependabot sur les sous-modules, build des dépendances touchées par une pull request
└── <NOM>/
    ├── recipe.sh           ce qu'il faut récupérer et comment le construire
    ├── flake.nix           facultatif : remplace entièrement toolchain/ pour cette dépendance
    ├── <dépôt>/            les sources : un sous-module épinglé (ou un simple clone si .deps n'est pas un dépôt git)
    ├── .build/<os>/        les builds, et <os>.log
    └── install/<os>/{bin,include,lib,compile-flags,link-flags}
```

## Commandes

```sh
./deps.sh                       # tout mettre à jour : sources (fast-forward), builds, installations, épingles
./deps.sh update ABSEIL BGFX    # seulement celles-là
./deps.sh build MIMALLOC        # reconstruire la version épinglée (ou les sources présentes, sans git)
./deps.sh link ../MonProjet ABSEIL MIMALLOC
./deps.sh unlink ../MonProjet MIMALLOC
./deps.sh list                  # version, plateformes installées, projets qui l'utilisent
./deps.sh options ABSEIL        # options proposées par la bibliothèque
./deps.sh interface ABSEIL      # ce que CMake et pkg-config demandent aux projets, face à la recette
./deps.sh add FMT https://github.com/fmtlib/fmt.git
./deps.sh init                  # fait de .deps un dépôt git, les sources deviennent des sous-modules
```

`-v` affiche toute la sortie des builds ; sinon elle va dans `<NOM>/.build/<os>.log`, et les 25 dernières lignes
s'affichent en cas d'échec. Une dépendance ou une plateforme qui échoue n'arrête pas les autres ; le résumé final dit
ce qui a changé, ce qui a échoué et quels projets se reconstruiront.

Chaque build tourne dans `nix develop` (le shell `environment` de `toolchain/`, ou le `flake.nix` de la dépendance
s'il existe). `DEPS_WITHOUT_NIX=1` utilise les outils du système, `JOBS=8` fixe le parallélisme, `MACOS_MINIMUM=14.0`
la version minimale de macOS.

## Dépôt git et sous-modules

`deps.sh init` crée le dépôt, transforme chaque clone existant en sous-module (sans rien re-télécharger, au commit où
il est) et commite les recettes, le moteur et la toolchain. Un commit de `.deps` fixe alors la version exacte de chaque
dépendance :

- `deps.sh update` avance chaque sous-module sur la branche de sa recette, en fast-forward seulement, construit, puis
  commite les nouvelles épingles des dépendances qui se construisent. Celles qui échouent gardent leur épingle ; leurs
  sources restent sur la nouvelle version pour corriger la recette, et `deps.sh build NOM` revient à l'épingle.
- `deps.sh build` construit les versions épinglées, en initialisant les sous-modules qui manquent. Sur une autre
  machine : `git clone` de `.deps`, puis `deps.sh build`.
- Sur GitHub (`gh repo create <compte>/.deps --private --source . --push`), Dependabot ouvre chaque semaine une pull
  request par sous-module qui a avancé, et la CI construit les dépendances touchées (Linux et Windows sur Ubuntu, macOS
  sur un Mac) : on merge si c'est vert, puis `git pull` et `deps.sh build` en local.

Nix ne voit que les fichiers suivis par git : `git add` une recette ou un flake avant de le lancer, et commite
`toolchain/flake.lock` (créé au premier `nix develop`) pour que la toolchain soit la même partout ; `nix flake update
--flake toolchain` la met à jour.

## Recette

```sh
repository=https://github.com/abseil/abseil-cpp.git
branch=                         # vide : la branche par défaut du dépôt
revision=                       # un tag ou un commit pour imposer une version plutôt que suivre la branche
submodules=false
environment=default             # shell de toolchain/flake.nix (graphics : + OpenGL, X11, Wayland)
build_system=cmake              # cmake, autotools ou custom (fonction build_custom)
platforms=(linux windows macos)
cmake_options=(-DBUILD_SHARED_LIBS=OFF -DABSL_BUILD_TESTING=OFF)
cmake_options_windows=()        # en plus, pour une plateforme (comme compile_flags_linux, link_flags_macos…)
configure_options=()            # autotools ; make_targets, install_targets, prepare_sources aussi
finish_install() { rm -f lib/libfoo_pic.a; }  # facultatif, dans l'installation avant comparaison ($1 = os)
compile_flags=()                # ce que ses en-têtes demandent aux projets : -DX=1, -isystem @root@/include/sous-dossier
link_flags_windows=()           # bibliothèques système dont ses .a ont besoin : -lgdi32
```

`compile_flags` et `link_flags` sont écrits dans `install/<os>/compile-flags` et `link-flags` ; le Makefile du gabarit
les ajoute à la compilation et au link, `@root@` devenant `include/<NOM>/<os>`.

## Ce qui est automatique

- Les sources : clonage ou sous-module au premier lancement, puis mise à jour en fast-forward seulement. Elle refuse
  s'il y a des modifications locales suivies (sous-modules compris), si l'origin n'est pas celui de la recette, si le
  clone est sur une autre branche, ou si la branche suivie ne prolonge plus l'épingle (historique réécrit).
- La compilation pour toutes les plateformes que la machine sait viser : linux et windows (MinGW) depuis Linux,
  macos depuis un Mac. Le layout est normalisé en `bin`, `include`, `lib` (`lib64` est rangé dans `lib`), et le code
  est compilé en `-fPIC` pour pouvoir entrer dans un module Python.
- L'installation se prépare à part et ne remplace l'ancienne que si son contenu change ; `install/<os>/.installed`
  date alors le changement, et le Makefile des projets recompile et relie ce qui en dépend.
- La transmission aux projets liés : en-têtes, bibliothèques, `compile-flags`, `link-flags`, bibliothèques partagées
  copiées à côté des programmes.
- Les épingles : commitées seulement quand la nouvelle version se construit.
- Un avertissement quand une bibliothèque partagée est installée alors qu'on voulait du statique.
- Pour `add` : le build (CMake ou Autotools) et les sous-modules sont détectés, une recette par défaut est écrite.

## Ce qui reste à décider à la main

- Les options propres à chaque bibliothèque (tests, outils, remplacement de malloc…) : `deps.sh options NOM` les
  liste, la recette les fixe une fois.
- Les paquets système d'une dépendance : `environment=graphics` dans la recette, ou un nouveau shell dans
  `toolchain/flake.nix` partagé par celles qui en ont besoin (un `flake.nix` propre à la dépendance perd MinGW s'il ne
  le reprend pas).
- Ce que la bibliothèque impose à ceux qui l'utilisent (`compile_flags`, `link_flags`) : `deps.sh interface NOM`
  montre ce que CMake et pkg-config exportent, mais avec des expressions propres à CMake, des noms de cibles plutôt
  que des options, des oublis (gdi32 sous MinGW) et des pièges (`-lstdc++` annulerait `-static-libstdc++`). On le
  traduit une fois dans la recette, puis tous les projets en profitent.
- Les plateformes qu'elle supporte vraiment : on essaie, puis on retire de `platforms` celles qui échouent.
- macOS : seulement sur un Mac (il faut le SDK d'Apple).
- La CI des projets : leurs liens `include/<NOM>` pointent vers `../../.deps`, qu'il faut cloner et construire à côté
  du projet dans la CI.
