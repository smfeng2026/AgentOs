#!/usr/bin/env bash
# 获取 Vulkan 后端需要的三样外部东西到 third_party/：
#   vulkan-headers  Vulkan-Hpp（vulkan/vulkan.hpp）与 vk_video 头
#   spirv-headers   spirv/unified1/spirv.hpp
#   SPIRV-Headers 的 CMake 配置替身（ggml-vulkan 只 find_package 它）
#
# 另外需要 glslc 把 GLSL 编成 SPIR-V：brew install shaderc
# 用法：scripts/fetch_vulkan_headers.sh [版本]     默认 1.4.363.0
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VER="${1:-1.4.363.0}"
DEST="$ROOT/third_party/vulkan"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() { # url 目标目录
  local url="$1" out="$2"
  echo "[get ] $url"
  curl -fsSL --retry 5 --retry-delay 3 -o "$TMP/pkg.tar.gz" "$url"
  rm -rf "$out"; mkdir -p "$out"
  tar -xzf "$TMP/pkg.tar.gz" -C "$out" --strip-components=1
}

if [[ ! -f "$DEST/include/vulkan/vulkan.hpp" ]]; then
  fetch "https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/refs/tags/vulkan-sdk-$VER" "$DEST"
  [[ -d "$DEST/include/vk_video" ]] || fetch "https://codeload.github.com/KhronosGroup/Vulkan-Headers/tar.gz/refs/tags/vulkan-sdk-$VER" "$DEST"
else
  echo "[skip] $DEST/include/vulkan/vulkan.hpp"
fi

if [[ ! -f "$DEST/spirv/include/spirv/unified1/spirv.hpp" ]]; then
  fetch "https://codeload.github.com/KhronosGroup/SPIRV-Headers/tar.gz/refs/tags/vulkan-sdk-$VER" "$DEST/spirv"
  [[ -d "$DEST/spirv/include" ]] || { echo "spirv-headers 布局不符：缺 include/" >&2; exit 1; }
else
  echo "[skip] spirv-headers"
fi

# ggml-vulkan 里是 find_package(SPIRV-Headers CONFIG REQUIRED)，这里给一个最小配置包
CFG="$DEST/spirv-cmake/lib/cmake/SPIRV-Headers"
mkdir -p "$CFG"
cat > "$CFG/SPIRV-HeadersConfig.cmake" <<EOF
if(NOT TARGET SPIRV-Headers::SPIRV-Headers)
  add_library(SPIRV-Headers::SPIRV-Headers INTERFACE IMPORTED)
  set_target_properties(SPIRV-Headers::SPIRV-Headers PROPERTIES
    INTERFACE_INCLUDE_DIRECTORIES "$DEST/spirv/include")
endif()
EOF

echo "[ok  ] Vulkan 头与 SPIRV 头就绪：$DEST"
echo "       还需要 glslc：brew install shaderc"
