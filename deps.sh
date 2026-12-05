#!/usr/bin/env bash
# deps.sh: fetches, builds and installs the shared C++ dependencies, and links them into projects.
#
#   deps.sh [update] [NAME...]      sources to the tip of their branch (fast-forward), build, install, commit the pins
#   deps.sh build [NAME...]         build and install the pinned sources (the present ones outside a git repository)
#   deps.sh init                    make .deps a git repository whose sources are pinned submodules (clones are kept)
#   deps.sh add NAME URL [BRANCH]   new dependency: submodule, build system detection, NAME/recipe.sh to review
#   deps.sh link PROJECT NAME...    PROJECT/include/NAME → .deps/NAME/install (relative link)
#   deps.sh unlink PROJECT NAME...
#   deps.sh list                    version, installed platforms and projects of each dependency
#   deps.sh options NAME            configuration options the dependency offers
#   deps.sh interface NAME          what CMake and pkg-config ask of projects, next to compile_flags and link_flags
#   -v                              full build output (otherwise in NAME/.build/<os>.log)
#
# Result: NAME/install/<os>/{bin,include,lib,compile-flags,link-flags}, for linux and windows (MinGW) from Linux and for
# macos from a Mac. An install is replaced only when its content changes; NAME/install/<os>/.installed then dates the
# change and the template's projects rebuild. Each platform builds in a shell of flake.nix (the recipe's environment
# for linux and macos, windows for Windows), or of NAME/flake.nix when it exists; DEPS_WITHOUT_NIX=1 uses the system.
set -Eeuo pipefail
unset TMPDIR

deps_root=$(cd -- "$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")" && pwd)
deps_script="$deps_root/$(basename -- "$(readlink -f -- "${BASH_SOURCE[0]}")")"
jobs=${JOBS:-$(getconf _NPROCESSORS_ONLN 2> /dev/null || echo 4)}
verbose=${DEPS_VERBOSE:-0}
windows_prefix=x86_64-w64-mingw32

fail() {
    echo "❌ $*" >&2
    exit 1
}

heading() {
    echo "==> $*"
}

all_dependencies() {
    local recipe
    for recipe in "$deps_root"/*/recipe.sh; do
        if [ -f "$recipe" ]; then basename "$(dirname "$recipe")"; fi
    done
}

check_dependency_name() {
    [ -f "$deps_root/$1/recipe.sh" ] || fail "$1: no recipe ($deps_root/$1/recipe.sh). Dependencies: $(all_dependencies | tr '\n' ' ')"
}

normalized_url() {
    local url=${1%/}
    url=${url%.git}
    url=${url#*://}
    url=${url#*@}
    printf '%s' "${url/://}"
}

relative_path() {
    if realpath --relative-to=/ / > /dev/null 2>&1; then
        realpath --relative-to="$2" "$1"
    elif command -v python3 > /dev/null; then
        python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$1" "$2"
    else
        printf '%s\n' "$1"
    fi
}

if command -v sha256sum > /dev/null; then checksum_command=(sha256sum); else checksum_command=(shasum -a 256); fi

deps_is_repository() {
    [ -e "$deps_root/.git" ]
}

is_submodule() {
    deps_is_repository && git -C "$deps_root" ls-files --stage -- "$1" | awk '$1 == 160000 { found = 1 } END { exit !found }'
}

submodule_name() {
    git -C "$deps_root" config -f .gitmodules --get-regexp '^submodule\..*\.path$' 2> /dev/null |
        awk -v path="$1" '$2 == path { name = $1; sub(/^submodule\./, "", name); sub(/\.path$/, "", name); print name; exit }'
}

host_platform() {
    if [ "$(uname -s)" = Darwin ]; then echo macos; else echo linux; fi
}

# ─── Recipe ──────────────────────────────────────────────────────────────────

detect_build_system() {
    if [ -f "$1/CMakeLists.txt" ]; then
        echo cmake
    elif [ -f "$1/configure.ac" ] || [ -f "$1/configure.in" ] || [ -x "$1/configure" ]; then
        echo autotools
    else
        echo custom
    fi
}

load_recipe() {
    dependency_name=$1
    dependency_directory="$deps_root/$dependency_name"
    repository="" branch="" revision="" submodules=false build_system="" source_directory="" environment=default
    platforms=(linux windows macos)
    # shellcheck disable=SC2034
    cmake_options=() cmake_options_linux=() cmake_options_windows=() cmake_options_macos=()
    # shellcheck disable=SC2034
    configure_options=() configure_options_linux=() configure_options_windows=() configure_options_macos=()
    # shellcheck disable=SC2034
    compile_flags=() compile_flags_linux=() compile_flags_windows=() compile_flags_macos=()
    # shellcheck disable=SC2034
    link_flags=() link_flags_linux=() link_flags_windows=() link_flags_macos=()
    make_targets=() install_targets=(install)
    prepare_sources() { if [ ! -x configure ]; then autoreconf -fi; fi; }
    finish_install() { :; }
    # shellcheck source=/dev/null
    source "$dependency_directory/recipe.sh"
    [ -n "$repository" ] || fail "$dependency_name: the recipe gives no repository."
    source_directory=${source_directory:-$(basename "$repository" .git)}
    source_path="$dependency_directory/$source_directory"
    if [ -z "$build_system" ] && [ -d "$source_path" ]; then build_system=$(detect_build_system "$source_path"); fi
}

record() {
    printf '%s|%s|%s|%s\n' "$dependency_name" "$1" "$2" "${3:-}" >> "$DEPS_RESULTS"
}

# ─── Sources ─────────────────────────────────────────────────────────────────

clone_sources() {
    heading "$dependency_name: cloning $repository"
    local clone_arguments=()
    if [ -n "$branch" ]; then clone_arguments+=(--branch "$branch"); fi
    if [ "$submodules" = true ]; then clone_arguments+=(--recurse-submodules); fi
    git clone "${clone_arguments[@]}" "$repository" "$source_path"
    if [ -n "$revision" ]; then git -C "$source_path" -c advice.detachedHead=false checkout --detach "$revision"; fi
}

default_branch() {
    git -C "$source_path" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2> /dev/null ||
        { git -C "$source_path" remote set-head origin --auto > /dev/null && git -C "$source_path" symbolic-ref --short refs/remotes/origin/HEAD; }
}

check_sources_untouched() {
    git -C "$source_path" rev-parse --is-inside-work-tree > /dev/null 2>&1 || fail "$source_path is not a git repository."
    local origin_url
    origin_url=$(git -C "$source_path" remote get-url origin 2> /dev/null || true)
    if [ "$(normalized_url "$origin_url")" != "$(normalized_url "$repository")" ]; then
        fail "$dependency_name: the origin of $source_path (${origin_url:-none}) is not $repository (recipe.sh)."
    fi
    if [ -n "$(git -C "$source_path" status --porcelain --untracked-files=no)" ]; then
        git -C "$source_path" status --short >&2
        fail "$dependency_name: tracked local changes in $source_path; commit or stash them."
    fi
    # shellcheck disable=SC2016
    if [ "$submodules" = true ] && ! git -C "$source_path" submodule foreach --quiet --recursive \
        'test -z "$(git status --porcelain --untracked-files=no)" || { echo "local changes in the submodule $name" >&2; exit 1; }'; then
        fail "$dependency_name: update cancelled to protect the submodules."
    fi
}

update_sources() {
    local mode=$1 relative="$dependency_name/$source_directory"
    if is_submodule "$relative"; then
        update_pinned_sources "$mode" "$relative"
        return
    fi
    if [ ! -e "$source_path" ] && deps_is_repository; then
        heading "$dependency_name: new submodule $relative"
        git -C "$deps_root" submodule --quiet add ${branch:+-b "$branch"} -- "$repository" "$relative"
        update_pinned_sources "$mode" "$relative" new
        return
    fi
    if [ ! -e "$source_path" ]; then
        clone_sources
        record sources cloned "$(git -C "$source_path" rev-parse --short=12 HEAD)"
        return
    fi
    check_sources_untouched

    local old_commit new_commit
    old_commit=$(git -C "$source_path" rev-parse HEAD)
    if [ -n "$revision" ]; then
        heading "$dependency_name: version $revision"
        git -C "$source_path" fetch --quiet --tags origin
        git -C "$source_path" -c advice.detachedHead=false checkout --quiet --detach "$revision"
    else
        local target_branch current_branch
        target_branch=${branch:-$(default_branch | sed 's#^origin/##')}
        heading "$dependency_name: origin/$target_branch (fast-forward only)"
        git -C "$source_path" fetch --quiet --prune origin "+refs/heads/$target_branch:refs/remotes/origin/$target_branch"
        current_branch=$(git -C "$source_path" branch --show-current)
        if [ -z "$current_branch" ]; then
            if git -C "$source_path" show-ref --verify --quiet "refs/heads/$target_branch"; then
                git -C "$source_path" switch --quiet "$target_branch"
            else
                git -C "$source_path" switch --quiet --no-track -c "$target_branch"
            fi
        elif [ "$current_branch" != "$target_branch" ]; then
            fail "$dependency_name: $source_path is on the branch $current_branch, the recipe follows $target_branch."
        fi
        git -C "$source_path" merge --quiet --ff-only "refs/remotes/origin/$target_branch"
    fi
    if [ "$submodules" = true ]; then
        git -C "$source_path" submodule --quiet sync --recursive
        git -C "$source_path" submodule --quiet update --init --recursive
    fi
    new_commit=$(git -C "$source_path" rev-parse HEAD)
    if [ "$old_commit" = "$new_commit" ]; then
        record sources unchanged "${new_commit:0:12}"
    else
        record sources updated "${old_commit:0:12} → ${new_commit:0:12}"
    fi
}

update_pinned_sources() {
    local mode=$1 relative=$2 old_commit="" new_commit target name tracked_branch
    if [ -e "$source_path/.git" ] && [ "${3:-}" != new ]; then
        check_sources_untouched
        old_commit=$(git -C "$source_path" rev-parse HEAD)
    fi
    if [ "$mode" = pin ] || [ -z "$old_commit" ]; then
        [ -n "$old_commit" ] || heading "$dependency_name: submodule $relative (pinned version)"
        git -C "$deps_root" -c advice.detachedHead=false submodule --quiet update --init --recursive -- "$relative"
        check_sources_untouched
    fi
    if [ "$mode" = update ]; then
        local start_commit
        start_commit=$(git -C "$source_path" rev-parse HEAD)
        if [ -n "$revision" ]; then
            heading "$dependency_name: version $revision"
            git -C "$source_path" fetch --quiet --tags origin
            target=$(git -C "$source_path" rev-parse "$revision^{commit}")
        else
            tracked_branch=${branch:-$(default_branch | sed 's#^origin/##')}
            heading "$dependency_name: origin/$tracked_branch (fast-forward only)"
            git -C "$source_path" fetch --quiet --prune origin "+refs/heads/$tracked_branch:refs/remotes/origin/$tracked_branch"
            target=$(git -C "$source_path" rev-parse "refs/remotes/origin/$tracked_branch")
            if [ "$target" != "$start_commit" ] && ! git -C "$source_path" merge-base --is-ancestor "$start_commit" "$target"; then
                fail "$dependency_name: origin/$tracked_branch does not extend the pin ${start_commit:0:12} (rewritten history, or a pin set elsewhere); choose the version with revision= in the recipe."
            fi
            name=$(submodule_name "$relative")
            if [ -n "$branch" ] && [ -n "$name" ] && [ "$(git -C "$deps_root" config -f .gitmodules --get "submodule.$name.branch" || true)" != "$branch" ]; then
                git -C "$deps_root" config -f .gitmodules "submodule.$name.branch" "$branch"
            fi
        fi
        git -C "$source_path" -c advice.detachedHead=false checkout --quiet --detach "$target"
        if [ "$submodules" = true ]; then
            git -C "$source_path" submodule --quiet sync --recursive
            git -C "$source_path" submodule --quiet update --init --recursive
        fi
    fi
    new_commit=$(git -C "$source_path" rev-parse HEAD)
    if [ -z "$old_commit" ]; then
        record sources cloned "${new_commit:0:12}"
    elif [ "$old_commit" != "$new_commit" ]; then
        record sources updated "${old_commit:0:12} → ${new_commit:0:12}"
    elif [ "$mode" = update ]; then
        record sources unchanged "${new_commit:0:12}"
    fi
}

# ─── Environments ────────────────────────────────────────────────────────────

uses_nix() {
    [ "${DEPS_WITHOUT_NIX:-0}" != 1 ] && command -v nix > /dev/null
}

platform_shell() {
    if [ "$1" = windows ]; then echo windows; else echo "$environment"; fi
}

shell_reference() {
    if [ -f "$deps_root/$1/flake.nix" ]; then echo "$deps_root/$1#$2"; else echo "$deps_root#$2"; fi
}

environment_label() {
    if uses_nix; then shell_reference "$dependency_name" "$(platform_shell "$1")"; else echo "system tools"; fi
}

host_reason() {
    case "$1" in
        linux | windows) [ "$(uname -s)" = Linux ] || echo "built on Linux" ;;
        macos) [ "$(uname -s)" = Darwin ] || echo "built on a Mac" ;;
        *) echo "unknown platform" ;;
    esac
}

check_build_location() {
    case "$deps_root" in
        *[[:space:]]*)
            fail "\"$deps_root\" contains a space: make (autotools, the projects' Makefile) splits it in two, as do the Nix compiler wrappers. Rename the folder or move .deps (for example to ~/Projets/CPP)."
            ;;
    esac
    uses_nix || return 0
    deps_is_repository ||
        fail "Nix reads flake.nix through git, otherwise it copies the whole of .deps (sources and builds) into the store: run deps.sh init, or set DEPS_WITHOUT_NIX=1 to use the system tools."
    git -C "$deps_root" ls-files --error-unmatch -- flake.nix > /dev/null 2>&1 ||
        fail "flake.nix is not tracked by git, so Nix cannot see it: git add flake.nix"
}

run_inside() {
    local name=$1 shell=$2
    shift 2
    local variables=(env DEPS_RESULTS="$DEPS_RESULTS" DEPS_VERBOSE="$verbose" JOBS="$jobs")
    if uses_nix; then
        nix develop --option warn-dirty false "$(shell_reference "$name" "$shell")" --command "${variables[@]}" "$deps_script" "$@"
    else
        "${variables[@]}" "$deps_script" "$@"
    fi
}

# ─── Build ───────────────────────────────────────────────────────────────────

build_with_cmake() {
    local platform=$1 build_path=$2 install_path=$3 staging_path=$4
    local arguments=(
        -S "$source_path" -B "$build_path" -G Ninja
        -DCMAKE_BUILD_TYPE=Release
        -DCMAKE_INSTALL_PREFIX="$install_path"
        -DCMAKE_INSTALL_BINDIR=bin -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_INCLUDEDIR=include
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    )
    case "$platform" in
        windows)
            arguments+=(
                -DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64
                -DCMAKE_C_COMPILER="$(command -v "$windows_prefix-gcc")"
                -DCMAKE_CXX_COMPILER="$(command -v "$windows_prefix-g++")"
                -DCMAKE_AR="$(command -v "$windows_prefix-ar")"
                -DCMAKE_RANLIB="$(command -v "$windows_prefix-ranlib")"
            )
            if command -v "$windows_prefix-windres" > /dev/null; then
                arguments+=(-DCMAKE_RC_COMPILER="$(command -v "$windows_prefix-windres")")
            fi
            ;;
        macos) arguments+=(-DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOS_MINIMUM:-14.0}") ;;
    esac
    local -n extra_options="cmake_options_$platform"
    cmake --fresh "${arguments[@]}" "${cmake_options[@]}" "${extra_options[@]}"
    cmake --build "$build_path" --parallel "$jobs"
    DESTDIR="$staging_path" cmake --install "$build_path"
}

build_with_autotools() {
    local platform=$1 build_path=$2 install_path=$3 staging_path=$4
    local host_arguments=()
    local -n extra_options="configure_options_$platform"
    if [ "$platform" = windows ]; then host_arguments=(--host="$windows_prefix"); fi
    mkdir -p "$build_path"
    (
        cd "$build_path"
        if [ "$platform" = windows ]; then
            local tool
            for tool in CC:gcc CXX:g++ AR:ar RANLIB:ranlib NM:nm STRIP:strip LD:ld OBJCOPY:objcopy OBJDUMP:objdump \
                DLLTOOL:dlltool WINDRES:windres; do
                if command -v "$windows_prefix-${tool#*:}" > /dev/null; then export "${tool%%:*}=$windows_prefix-${tool#*:}"; fi
            done
        else
            export CFLAGS="-O2 -fPIC ${CFLAGS:-}" CXXFLAGS="-O2 -fPIC ${CXXFLAGS:-}"
        fi
        if [ "$platform" = macos ]; then export MACOSX_DEPLOYMENT_TARGET="${MACOS_MINIMUM:-14.0}"; fi
        "$source_path/configure" --prefix="$install_path" --bindir="$install_path/bin" --libdir="$install_path/lib" \
            --includedir="$install_path/include" "${host_arguments[@]}" "${configure_options[@]}" "${extra_options[@]}"
        make -j"$jobs" "${make_targets[@]}"
        make DESTDIR="$staging_path" "${install_targets[@]}"
    )
}

tree_manifest() {
    (
        cd "$1"
        find . -type f ! -name .manifest ! -name .installed -print0 | LC_ALL=C sort -z | xargs -0 -r "${checksum_command[@]}"
        find . -type l -print | LC_ALL=C sort | while IFS= read -r link; do printf 'link %s -> %s\n' "$link" "$(readlink "$link")"; done
    )
}

install_from_staging() {
    local install_path=$1 staging_path=$2
    local staged="$staging_path$install_path"
    [ -d "$staged" ] || fail "nothing was installed in $staged"
    if [ -d "$staged/lib64" ]; then
        mkdir -p "$staged/lib"
        cp -a "$staged/lib64/." "$staged/lib/"
        rm -rf "${staged:?}/lib64"
    fi
    mkdir -p "$staged/bin" "$staged/include" "$staged/lib"
    tree_manifest "$staged" > "$staged/.manifest"
    if [ -f "$install_path/.manifest" ] && cmp -s "$staged/.manifest" "$install_path/.manifest"; then
        rm -rf "$staging_path"
        echo unchanged
        return
    fi
    touch "$staged/.installed"
    mkdir -p "$(dirname "$install_path")"
    rm -rf "$install_path.previous"
    if [ -e "$install_path" ]; then mv "$install_path" "$install_path.previous"; fi
    mv "$staged" "$install_path"
    rm -rf "$install_path.previous" "$staging_path"
    echo changed
}

write_flags() {
    local -n common_flags=$1 platform_flags="$1_$2"
    local flags=("${common_flags[@]}" "${platform_flags[@]}")
    if [ ${#flags[@]} -gt 0 ]; then echo "${flags[*]}" > "$3"; fi
}

build_platform() {
    local platform=$1
    local build_path="$dependency_directory/.build/$platform"
    local install_path="$dependency_directory/install/$platform"
    local staging_path="$dependency_directory/.build/$platform-staging"
    rm -rf "$staging_path"
    case "$build_system" in
        cmake) build_with_cmake "$platform" "$build_path" "$install_path" "$staging_path" ;;
        autotools)
            (cd "$source_path" && prepare_sources)
            build_with_autotools "$platform" "$build_path" "$install_path" "$staging_path"
            ;;
        custom)
            declare -F build_custom > /dev/null || fail "$dependency_name: build_system=custom needs a build_custom function in recipe.sh."
            build_custom "$platform" "$build_path" "$install_path" "$staging_path"
            ;;
        *) fail "$dependency_name: unknown build_system \"$build_system\"." ;;
    esac
    if [ -d "$staging_path$install_path" ]; then
        (cd "$staging_path$install_path" && finish_install "$platform")
        write_flags compile_flags "$platform" "$staging_path$install_path/compile-flags"
        write_flags link_flags "$platform" "$staging_path$install_path/link-flags"
    fi
    install_from_staging "$install_path" "$staging_path" | tail -n 1 > "$dependency_directory/.build/$platform.result"
}

failure_excerpt() {
    local first
    first=$(grep -n -m1 -E '^FAILED: |: (fatal )?error: |^CMake Error|configure: error:|\*\*\* |undefined reference' "$1" | cut -d: -f1) || true
    if [ -n "$first" ]; then
        sed -n "$((first > 3 ? first - 3 : 1)),$((first + 22))p" "$1"
    else
        tail -n 25 "$1"
    fi
}

build_inside() {
    local platform=$1
    load_recipe "$2"
    mkdir -p "$dependency_directory/.build"
    if [ "$platform" = windows ] && ! command -v "$windows_prefix-gcc" > /dev/null; then
        record windows skipped "no MinGW in $(environment_label windows)"
        return 0
    fi
    build_system=${build_system:-$(detect_build_system "$source_path")}
    local log="$dependency_directory/.build/$platform.log" status
    heading "$dependency_name: $platform ($build_system)$([ "$verbose" = 1 ] || echo " → $log")"
    rm -f "$dependency_directory/.build/$platform.result"
    set +e
    if [ "$verbose" = 1 ]; then
        (set -Eeuo pipefail; build_platform "$platform") 2>&1 | tee "$log"
        status=${PIPESTATUS[0]}
    else
        (set -Eeuo pipefail; build_platform "$platform") > "$log" 2>&1
        status=$?
    fi
    set -e
    if [ "$status" != 0 ]; then
        if [ "$verbose" != 1 ]; then failure_excerpt "$log" | sed 's/^/    /' >&2; fi
        record "$platform" failed "$log"
        return 1
    fi
    record "$platform" "$(cat "$dependency_directory/.build/$platform.result")"
    local shared_libraries
    shared_libraries=$(find "$dependency_directory/install/$platform/lib" -maxdepth 1 \( -name '*.so' -o -name '*.dylib' -o -name '*.dll.a' \) -exec basename {} \; | sort | tr '\n' ' ')
    if [ -n "$shared_libraries" ]; then record "$platform" shared "${shared_libraries% }"; fi
}

run_dependency() {
    local mode=$1 name=$2
    load_recipe "$name"
    local sources_mode="" status platform reason shell
    if [ "$mode" = update ]; then
        sources_mode=update
    elif is_submodule "$name/$source_directory"; then
        sources_mode=pin
    fi
    if [ -n "$sources_mode" ]; then
        set +e
        (set -Eeuo pipefail; update_sources "$sources_mode")
        status=$?
        set -e
        if [ "$status" != 0 ]; then
            record sources failed
            return 1
        fi
    fi
    if [ ! -d "$source_path" ]; then
        if deps_is_repository; then
            record sources failed "missing, no submodule: deps.sh init"
        else
            record sources failed "missing: deps.sh update $name"
        fi
        return 1
    fi
    for platform in "${platforms[@]}"; do
        reason=$(host_reason "$platform")
        if [ -n "$reason" ]; then
            record "$platform" skipped "$reason"
            continue
        fi
        shell=$(platform_shell "$platform")
        run_inside "$name" "$shell" __build "$platform" "$name" || true
        if ! awk -F'|' -v name="$name" -v platform="$platform" '$1 == name && $2 == platform { found = 1 } END { exit !found }' "$DEPS_RESULTS"; then
            if uses_nix; then
                record "$platform" failed "the shell $(shell_reference "$name" "$shell") stopped before building (see above)"
            else
                record "$platform" failed "stopped before building (see above)"
            fi
        fi
    done
}

# ─── Projects ────────────────────────────────────────────────────────────────

projects_using() {
    local install_path link
    install_path=$(readlink -f "$deps_root/$1/install" 2> /dev/null || true)
    for link in "$deps_root"/../*/include/*; do
        if [ -L "$link" ] && [ -n "$install_path" ] && [ "$(readlink -f "$link" 2> /dev/null || true)" = "$install_path" ]; then
            basename "$(dirname "$(dirname "$link")")"
        fi
    done
}

installed_platforms() {
    local platform_path names=()
    for platform_path in "$deps_root/$1"/install/*/; do
        if [ -f "$platform_path/.installed" ]; then names+=("$(basename "$platform_path")"); fi
    done
    echo "${names[*]:-none}"
}

summarize() {
    local name kind status detail line changed_dependencies=() failed=0
    echo
    echo "Summary"
    for name in "$@"; do
        line=$(printf '  %-10s' "$name")
        while IFS='|' read -r _ kind status detail; do
            case "$status" in
                updated) line+=" sources $detail ;" ;;
                cloned) line+=" sources cloned ($detail) ;" ;;
                unchanged) [ "$kind" = sources ] && line+=" sources up to date ;" || line+=" $kind ✅ unchanged ;" ;;
                changed) line+=" $kind ✅ new ;" && changed_dependencies+=("$name") ;;
                skipped) line+=" $kind ⏭️  $detail ;" ;;
                shared) line+=" ⚠️  shared: $detail (static? deps.sh options $name) ;" ;;
                failed) line+=" $kind ❌${detail:+ $detail} ;" && failed=1 ;;
            esac
        done < <(awk -F'|' -v name="$name" '$1 == name' "$DEPS_RESULTS")
        if [ "$line" = "$(printf '  %-10s' "$name")" ]; then
            line+=" ❌ stopped before building (see above)"
            failed=1
        fi
        echo "${line% ;}"
    done
    local project projects_to_rebuild=()
    for name in $(printf '%s\n' "${changed_dependencies[@]}" | sort -u); do
        for project in $(projects_using "$name"); do projects_to_rebuild+=("$project ($name)"); done
    done
    if [ ${#projects_to_rebuild[@]} -gt 0 ]; then
        echo
        echo "Rebuilt by their next make: ${projects_to_rebuild[*]}"
    fi
    return "$failed"
}

dependency_built() {
    awk -F'|' -v name="$1" '
        $1 == name && $3 == "failed" { failed = 1 }
        $1 == name && $2 != "sources" && ($3 == "changed" || $3 == "unchanged") { built = 1 }
        END { exit !(built && !failed) }
    ' "$DEPS_RESULTS"
}

commit_pins() {
    local name relative old_commit new_commit paths=() changes=() kept=() unpinned=() kept_new_names=()
    for name in "$@"; do
        relative=$( (load_recipe "$name" && echo "$dependency_name/$source_directory") )
        is_submodule "$relative" || continue
        ! git -C "$deps_root" diff --quiet --ignore-submodules=dirty HEAD -- "$relative" 2> /dev/null || continue
        if ! dependency_built "$name"; then
            if git -C "$deps_root" cat-file -e "HEAD:$relative" 2> /dev/null; then
                kept+=("$name")
            else
                unpinned+=("$name")
                kept_new_names+=("$(submodule_name "$relative")")
            fi
            continue
        fi
        old_commit=$(git -C "$deps_root" ls-tree HEAD -- "$relative" 2> /dev/null | awk '{ print substr($3, 1, 7) }')
        new_commit=$(git -C "$deps_root/$relative" rev-parse --short=7 HEAD)
        paths+=("$relative")
        if git -C "$deps_root" ls-files --error-unmatch -- "$name/recipe.sh" > /dev/null 2>&1; then paths+=("$name/recipe.sh"); fi
        changes+=("$name ${old_commit:-new} → $new_commit")
    done
    local result=0
    if [ ${#paths[@]} -gt 0 ]; then
        local full_gitmodules="" summary
        if ! git -C "$deps_root" diff --quiet HEAD -- .gitmodules 2> /dev/null; then
            if [ ${#kept_new_names[@]} -gt 0 ]; then
                full_gitmodules=$(mktemp)
                cp "$deps_root/.gitmodules" "$full_gitmodules"
                for name in "${kept_new_names[@]}"; do
                    git -C "$deps_root" config -f .gitmodules --remove-section "submodule.$name" 2> /dev/null || true
                done
            fi
            if [ -s "$deps_root/.gitmodules" ] || git -C "$deps_root" cat-file -e HEAD:.gitmodules 2> /dev/null; then paths+=(.gitmodules); fi
        fi
        summary=$(printf '%s, ' "${changes[@]}")
        summary=${summary%, }
        if git -C "$deps_root" commit --quiet -m "deps: $summary" -- "${paths[@]}"; then
            echo
            echo "Pins committed: $summary (git push to share them)"
        else
            echo "❌ could not commit the pins; still to commit: ${paths[*]}" >&2
            result=1
        fi
        if [ -n "$full_gitmodules" ]; then
            cp "$full_gitmodules" "$deps_root/.gitmodules"
            rm -f "$full_gitmodules"
        fi
    fi
    if [ ${#kept[@]} -gt 0 ]; then
        echo
        echo "Pins kept, the new version does not build: ${kept[*]}"
        echo "  its sources stay there to fix the recipe; \"deps.sh build ${kept[*]}\" goes back to the pins"
    fi
    if [ ${#unpinned[@]} -gt 0 ]; then
        echo
        echo "Not pinned yet, does not build: ${unpinned[*]}"
        echo "  fix the recipe, then \"deps.sh update ${unpinned[*]}\" pins it"
    fi
    return "$result"
}

command_build() {
    local mode=$1
    shift
    local names=("$@") name
    if [ ${#names[@]} -eq 0 ]; then mapfile -t names < <(all_dependencies); fi
    [ ${#names[@]} -gt 0 ] || fail "no dependency: add one with \"deps.sh add NAME URL\"."
    for name in "${names[@]}"; do check_dependency_name "$name"; done
    check_build_location
    DEPS_RESULTS=$(mktemp)
    export DEPS_RESULTS
    trap 'rm -f "$DEPS_RESULTS"' EXIT
    for name in "${names[@]}"; do
        echo
        set +e
        (set -Eeuo pipefail; run_dependency "$mode" "$name")
        set -e
    done
    local status=0
    summarize "${names[@]}" || status=$?
    if [ "$mode" = update ] && deps_is_repository; then commit_pins "${names[@]}" || status=1; fi
    return "$status"
}

command_add() {
    [ $# -ge 2 ] && [ $# -le 3 ] || fail "Usage: deps.sh add NAME URL [BRANCH]"
    local name=$1 url=$2 chosen_branch=${3:-}
    [[ $name =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || fail "\"$name\": letters, digits, _ . - only."
    [ ! -e "$deps_root/$name" ] || fail "$deps_root/$name already exists."
    local source_name
    added_dependency_path="$deps_root/$name"
    source_name=$(basename "$url" .git)
    added_submodule=""
    trap 'undo_add' EXIT
    mkdir -p "$added_dependency_path"
    if deps_is_repository; then
        added_submodule="$name/$source_name"
        git -C "$deps_root" submodule add ${chosen_branch:+-b "$chosen_branch"} -- "$url" "$added_submodule"
    else
        git clone ${chosen_branch:+--branch "$chosen_branch"} "$url" "$added_dependency_path/$source_name"
    fi
    local detected uses_submodules=false
    detected=$(detect_build_system "$added_dependency_path/$source_name")
    if [ -f "$added_dependency_path/$source_name/.gitmodules" ]; then
        uses_submodules=true
        git -C "$added_dependency_path/$source_name" submodule update --init --recursive
    fi
    {
        echo "repository=$url"
        if [ -n "$chosen_branch" ]; then echo "branch=$chosen_branch"; fi
        if [ "$uses_submodules" = true ]; then echo "submodules=true"; fi
        echo "build_system=$detected"
        echo "platforms=(linux windows macos)"
        # shellcheck disable=SC2016
        case "$detected" in
            cmake) printf 'cmake_options=(\n    -DBUILD_SHARED_LIBS=OFF\n    -DBUILD_TESTING=OFF\n)\n' ;;
            autotools) printf 'configure_options=(--enable-static --disable-shared)\n' ;;
            custom) printf 'build_custom() {\n    local platform=$1 build_path=$2 install_path=$3 staging_path=$4\n    false\n}\n' ;;
        esac
        echo "compile_flags=()"
        echo "link_flags=()"
    } > "$added_dependency_path/recipe.sh"
    if [ -n "$added_submodule" ]; then git -C "$deps_root" add -- "$name/recipe.sh"; fi
    trap - EXIT
    echo
    echo "✅ $name: sources in $added_dependency_path/$source_name, build system detected: $detected"
    echo "   Review $name/recipe.sh, then: deps.sh build $name ; deps.sh options $name ; deps.sh interface $name"
    if [ -n "$added_submodule" ]; then echo "   The submodule and the recipe are staged: git commit once the build passes."; fi
}

undo_add() {
    if [ -n "$added_submodule" ]; then
        git -C "$deps_root" submodule --quiet deinit -f -- "$added_submodule" 2> /dev/null || true
        git -C "$deps_root" rm --quiet -f --cached -- "$added_submodule" 2> /dev/null || true
        git -C "$deps_root" config -f .gitmodules --remove-section "submodule.$added_submodule" 2> /dev/null || true
        if [ -s "$deps_root/.gitmodules" ]; then
            git -C "$deps_root" add -- .gitmodules
        else
            git -C "$deps_root" rm --quiet -f --cached --ignore-unmatch -- .gitmodules > /dev/null
            rm -f "$deps_root/.gitmodules"
        fi
        rm -rf -- "$deps_root/.git/modules/$added_submodule"
        rmdir -- "$deps_root/.git/modules/${added_submodule%/*}" 2> /dev/null || true
    fi
    rm -rf -- "$added_dependency_path"
}

command_init() {
    if ! deps_is_repository; then
        git -C "$deps_root" init --quiet -b main
        echo "🆕 git repository created in $deps_root"
    fi
    local name relative origin_url
    for name in $(all_dependencies); do
        (
            load_recipe "$name"
            relative="$name/$source_directory"
            is_submodule "$relative" && exit 0
            if [ -e "$source_path" ]; then
                origin_url=$(git -C "$source_path" remote get-url origin 2> /dev/null || true)
                [ "$(normalized_url "$origin_url")" = "$(normalized_url "$repository")" ] ||
                    fail "$name: the origin of $source_path (${origin_url:-none}) is not $repository (recipe.sh)."
                echo "📌 $relative: submodule at $(git -C "$source_path" rev-parse --short=12 HEAD) (the existing clone is kept)"
            else
                echo "📥 $relative: submodule cloned from $repository"
            fi
            git -C "$deps_root" submodule --quiet add ${branch:+-b "$branch"} -- "$repository" "$relative"
        )
    done
    git -C "$deps_root" submodule --quiet absorbgitdirs
    local tracked=(deps.sh README.md .gitignore .envrc .github flake.nix flake.lock) file
    for file in "$deps_root"/*/recipe.sh "$deps_root"/*/flake.nix "$deps_root"/*/flake.lock "$deps_root"/*/.envrc; do
        if [ -f "$file" ]; then tracked+=("${file#"$deps_root"/}"); fi
    done
    for file in "${tracked[@]}"; do
        if [ -e "$deps_root/$file" ]; then git -C "$deps_root" add -- "$file"; fi
    done
    if git -C "$deps_root" diff --cached --quiet; then
        echo "Nothing new to commit."
    else
        git -C "$deps_root" commit --quiet -m "chore: track the dependencies as submodules"
        if git -C "$deps_root" remote get-url origin > /dev/null 2>&1; then
            echo "✅ commit created; git push to publish it"
        else
            echo "✅ commit created; for GitHub: gh repo create <owner>/.deps --private --source $deps_root --push"
        fi
    fi
}

command_link() {
    [ $# -ge 2 ] || fail "Usage: deps.sh link PROJECT NAME..."
    local project=$1 name target link_path relative
    shift
    [ -d "$project/include" ] || fail "$project/include does not exist."
    project=$(cd "$project" && pwd)
    for name in "$@"; do
        check_dependency_name "$name"
        target="$deps_root/$name/install"
        [ "$(installed_platforms "$name")" != none ] || fail "$name is built for no platform: deps.sh update $name"
        link_path="$project/include/$name"
        if [ -L "$link_path" ] && [ "$(readlink -f "$link_path")" = "$(readlink -f "$target")" ]; then
            echo "✓ $name already linked"
            continue
        fi
        [ ! -e "$link_path" ] && [ ! -L "$link_path" ] || fail "$link_path already exists."
        relative=$(relative_path "$target" "$project/include")
        ln -s "$relative" "$link_path"
        echo "🔗 include/$name → $relative ($(installed_platforms "$name"))"
    done
}

command_unlink() {
    [ $# -ge 2 ] || fail "Usage: deps.sh unlink PROJECT NAME..."
    local project=$1 name link_path
    shift
    for name in "$@"; do
        link_path="$project/include/$name"
        [ -L "$link_path" ] || fail "$link_path is not a link."
        case "$(readlink -f "$link_path")" in
            "$deps_root"/*) rm "$link_path" && echo "✂️  include/$name removed" ;;
            *) fail "$link_path does not point into $deps_root." ;;
        esac
    done
}

command_list() {
    local name projects description
    for name in $(all_dependencies); do
        (
            load_recipe "$name"
            if [ -e "$source_path/.git" ]; then
                description="$(git -C "$source_path" branch --show-current 2> /dev/null || true)"
                description="${description:-${branch:-HEAD}}@$(git -C "$source_path" log -1 --format='%h %cs')"
                if is_submodule "$name/$source_directory" && ! git -C "$deps_root" diff --quiet --ignore-submodules=dirty -- "$name/$source_directory"; then
                    description+=" ≠pin"
                fi
            else
                description="no sources"
            fi
            if deps_is_repository && ! is_submodule "$name/$source_directory"; then description+=" (no submodule: deps.sh init)"; fi
            projects=$(projects_using "$name" | tr '\n' ' ')
            printf '%-10s %-28s installed: %-20s projects: %s\n' "$name" "$description" "$(installed_platforms "$name")" "${projects:-none}"
        )
    done
}

options_inside() {
    load_recipe "$1"
    local host
    host=$(host_platform)
    case "$build_system" in
        cmake)
            [ -f "$dependency_directory/.build/$host/CMakeCache.txt" ] || fail "build $1 first: deps.sh build $1"
            cmake -N -LH "$dependency_directory/.build/$host" | grep -v '^-- '
            ;;
        autotools) (cd "$source_path" && prepare_sources > /dev/null && ./configure --help) ;;
        *) fail "$1: build_system=$build_system, no known options." ;;
    esac
}

command_options() {
    [ $# -eq 1 ] || fail "Usage: deps.sh options NAME"
    check_dependency_name "$1"
    check_build_location
    local shell
    shell=$( (load_recipe "$1" && echo "$environment") )
    DEPS_RESULTS=/dev/null run_inside "$1" "$shell" __options "$1"
}

cmake_interface() {
    awk '
        match($0, /add_library\([^ )]+/) { declared[substr($0, RSTART + 12, RLENGTH - 12)] = 1 }
        match($0, /^ *INTERFACE_(COMPILE_DEFINITIONS|COMPILE_OPTIONS|LINK_LIBRARIES|LINK_OPTIONS) "/) {
            property = $1
            value = substr($0, RLENGTH + 1)
            sub(/" *$/, "", value)
            gsub(/\\\$/, "$", value)
            depth = 0
            item = ""
            for (position = 1; position <= length(value) + 1; position++) {
                character = position <= length(value) ? substr(value, position, 1) : ";"
                if (character == ";" && depth == 0) {
                    if (item != "") items[property, ++count[property]] = item
                    item = ""
                    continue
                }
                if (substr(value, position, 2) == "$<") depth++
                if (character == ">" && depth > 0) depth--
                item = item character
            }
        }
        END {
            split("COMPILE_DEFINITIONS COMPILE_OPTIONS LINK_LIBRARIES LINK_OPTIONS", properties, " ")
            for (index_ = 1; index_ <= 4; index_++) {
                property = "INTERFACE_" properties[index_]
                line = ""
                delete seen
                for (number = 1; number <= count[property]; number++) {
                    item = items[property, number]
                    target = item
                    sub(/^\$<LINK_ONLY:/, "", target)
                    sub(/>$/, "", target)
                    if ((target in declared) || (item in seen)) continue
                    seen[item] = 1
                    line = line " " item
                }
                if (line != "") printf "    %-20s%s\n", properties[index_], line
            }
        }
    ' "$@"
}

pkgconfig_interface() {
    local library_directory=$1
    shift
    awk -v library_directory="$library_directory" '
        /^(Cflags|Libs|Libs\.private):/ {
            field = $1
            for (word = 2; word <= NF; word++) {
                token = $word
                if (token ~ /^-[IL]\$\{/) continue
                if (token ~ /^-l/) {
                    library = substr(token, 3)
                    sub(/\$\{[^}]*\}/, "", library)
                    command = "ls " library_directory "/lib" library ".a " library_directory "/lib" library ".dll.a 2> /dev/null"
                    found = ""
                    command | getline found
                    close(command)
                    if (found != "") continue
                }
                kind = field == "Cflags:" ? "compile" : "link"
                if ((kind, token) in seen) continue
                seen[kind, token] = 1
                list[kind] = list[kind] " " token
            }
        }
        END {
            if (list["compile"] != "") printf "    %-20s%s\n", "compile", list["compile"]
            if (list["link"] != "") printf "    %-20s%s\n", "link", list["link"]
        }
    ' "$@"
}

command_interface() {
    [ $# -eq 1 ] || fail "Usage: deps.sh interface NAME"
    check_dependency_name "$1"
    local platform install_path file exported=()
    for platform in linux windows macos; do
        install_path="$deps_root/$1/install/$platform"
        [ -d "$install_path" ] || continue
        heading "$1: $platform"
        echo "  recipe"
        for file in compile-flags link-flags; do
            printf '    %-20s %s\n' "$file" "$(cat "$install_path/$file" 2> /dev/null || echo -)"
        done
        mapfile -t exported < <(find "$install_path" -path '*/cmake/*' -name '*Targets.cmake' 2> /dev/null | sort)
        if [ ${#exported[@]} -gt 0 ]; then
            echo "  exported by CMake (the library's own targets left out)"
            cmake_interface "${exported[@]}"
        fi
        mapfile -t exported < <(find "$install_path" -name '*.pc' 2> /dev/null | sort)
        if [ ${#exported[@]} -gt 0 ]; then
            echo "  exported by pkg-config (the libraries of lib/ left out)"
            pkgconfig_interface "$install_path/lib" "${exported[@]}"
        fi
    done
}

main() {
    local arguments=() argument
    for argument in "$@"; do
        if [ "$argument" = -v ]; then verbose=1; else arguments+=("$argument"); fi
    done
    set -- "${arguments[@]}"
    local command_name=${1:-update}
    [ $# -eq 0 ] || shift
    case "$command_name" in
        update | build) command_build "$command_name" "$@" ;;
        add) command_add "$@" ;;
        init) command_init ;;
        link) command_link "$@" ;;
        unlink) command_unlink "$@" ;;
        list) command_list ;;
        options) command_options "$@" ;;
        interface) command_interface "$@" ;;
        __build) build_inside "$@" ;;
        __options) options_inside "$@" ;;
        -h | --help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$deps_script" ;;
        *) check_dependency_name "$command_name" && command_build update "$command_name" "$@" ;;
    esac
}

main "$@"
