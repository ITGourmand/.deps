repository=https://github.com/bkaradzic/bgfx.cmake.git
build_system=cmake
environment=graphics
platforms=(linux windows macos)
cmake_options=(
    -DBGFX_BUILD_EXAMPLES=OFF
    -DBGFX_BUILD_TOOLS=ON
)
cmake_options_windows=(-DBGFX_BUILD_TOOLS_SHADER=OFF)
compile_flags=(-DBX_CONFIG_DEBUG=0 -D__STDC_LIMIT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_CONSTANT_MACROS)
link_flags_linux=(-ldl -lpthread -lrt)
link_flags_windows=(-lgdi32 -lpsapi)
link_flags_macos=(
    -framework Foundation -framework Cocoa -framework Metal -framework QuartzCore -framework IOKit
    -framework CoreFoundation -framework VideoToolbox -framework CoreMedia -framework CoreVideo
)
