repository=https://github.com/glfw/glfw
build_system=cmake
environment=graphics
platforms=(linux windows macos)
cmake_options=(
    -DBUILD_SHARED_LIBS=OFF
    -DGLFW_BUILD_EXAMPLES=OFF
    -DGLFW_BUILD_TESTS=OFF
    -DGLFW_BUILD_DOCS=OFF
)
link_flags_linux=(-pthread -lrt -lm -ldl)
link_flags_windows=(-lgdi32)
link_flags_macos=(-framework Cocoa -framework IOKit -framework QuartzCore -framework CoreFoundation)