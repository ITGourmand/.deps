repository=https://github.com/jemalloc/jemalloc.git
build_system=autotools
platforms=(linux windows macos)
configure_options=(
    --enable-autogen
    --enable-static
    --disable-shared
    --without-export
)
make_targets=(build_lib_static)
install_targets=(install_include install_lib_static install_lib_pc install_bin)
prepare_sources() {
    autoconf
    rm -f configure~ "$dependency_directory"/.build/*/VERSION
    git describe --long --abbrev=40 --tags --match '[0-9]*.[0-9]*.[0-9]*' > VERSION
}
finish_install() { rm -f lib/libjemalloc_pic.a lib/jemalloc_s.lib; }
link_flags_linux=(-lm -pthread)
link_flags_macos=(-lm -pthread)
