repository=https://github.com/abseil/abseil-cpp.git
build_system=cmake
platforms=(linux windows macos)
cmake_options=(
    -DBUILD_SHARED_LIBS=OFF
    -DABSL_BUILD_MONOLITHIC_SHARED_LIBS=OFF
    -DABSL_BUILD_TESTING=OFF
    -DABSL_BUILD_TEST_HELPERS=OFF
    -DBUILD_TESTING=OFF
    -DABSL_ENABLE_INSTALL=ON
    -DABSL_PROPAGATE_CXX_STD=ON
)
finish_install() {
    [ "$1" = windows ] || return 0
    local threads="${WINDOWS_PTHREADS:-}/lib/libwinpthread.a"
    [ -f "$threads" ] || threads=$("$windows_prefix-gcc" -print-file-name=libwinpthread.a)
    cp "$threads" lib/
}
compile_flags_windows=(-DNOMINMAX)
link_flags_linux=(-pthread -lrt)
link_flags_windows=(-ladvapi32 -lbcrypt -ldbghelp)
link_flags_macos=(-framework CoreFoundation)
