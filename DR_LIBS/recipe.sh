repository=https://github.com/mackron/dr_libs.git
build_system=custom
platforms=(linux windows macos)
# Headers that hold their own code: there is nothing to compile.
build_custom() {
    local include_path="$4$3/include"
    mkdir -p "$include_path"
    cp "$source_path"/dr_*.h "$include_path"
}