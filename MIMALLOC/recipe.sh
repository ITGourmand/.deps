repository=https://github.com/microsoft/mimalloc.git
branch=main3
build_system=cmake
platforms=(linux windows macos)
cmake_options=(
    -DMI_BUILD_SHARED=OFF
    -DMI_BUILD_STATIC=ON
    -DMI_BUILD_OBJECT=OFF
    -DMI_BUILD_TESTS=OFF
    -DMI_INSTALL_TOPLEVEL=ON
    -DMI_OVERRIDE=OFF
    -DMI_USE_CXX=OFF
)
link_flags_linux=(-lpthread -lrt)
link_flags_windows=(-lpsapi -lshell32 -luser32 -ladvapi32 -lbcrypt)
