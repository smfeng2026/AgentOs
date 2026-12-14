# libgemma.so：gemma-4-E2B 端侧推理（llama.cpp + libmtmd + N-API 绑定）
cmake_minimum_required(VERSION 3.5.0)
project(gemma CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(LLAMA_CPP_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../../../third_party/llama.cpp)
if(NOT EXISTS ${LLAMA_CPP_DIR}/CMakeLists.txt)
    message(FATAL_ERROR "缺少 llama.cpp 源码，请先运行 scripts/fetch_llama_cpp.sh")
endif()

# OHOS musl 适配，必须在加入 llama.cpp 之前声明（见 ohos_compat.h）
add_compile_options(-include ${CMAKE_CURRENT_SOURCE_DIR}/ohos_compat.h)
# hvigor 的 debug 构建用 CMAKE_BUILD_TYPE=Debug（-O0），推理必须开优化
add_compile_options(-O2)
add_compile_definitions(NDEBUG)

# ARMv8.2 + dotprod + fp16：麒麟 9000S 及近几年的手机 SoC 都支持。
# 不开的话 ggml 只编基线 NEON，量化矩阵乘慢一半以上。
# 全局 march 覆盖 ggml-base 的量化内核；GGML_CPU_ARM_ARCH 让 ggml-cpu 的特性探测通过。
add_compile_options(-march=armv8.2-a+dotprod+fp16)
set(GGML_CPU_ARM_ARCH "armv8.2-a+dotprod+fp16" CACHE STRING "" FORCE)

# 只构建推理需要的静态库：llama / ggml / llama-common / mtmd
set(BUILD_SHARED_LIBS   OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TESTS   OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_TOOLS   OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_SERVER  OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_APP     OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_UI      OFF CACHE BOOL "" FORCE)
set(LLAMA_BUILD_COMMON  ON  CACHE BOOL "" FORCE)
set(LLAMA_BUILD_MTMD    ON  CACHE BOOL "" FORCE)
set(LLAMA_SUBPROCESS    OFF CACHE BOOL "" FORCE)
set(LLAMA_OPENSSL       OFF CACHE BOOL "" FORCE)
set(LLAMA_CURL          OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP         OFF CACHE BOOL "" FORCE)
set(GGML_NATIVE         OFF CACHE BOOL "" FORCE)
set(GGML_CPU_KLEIDIAI   OFF CACHE BOOL "" FORCE)

# Vulkan 后端（可选）。开启条件：
#   - scripts/fetch_vulkan_headers.sh 取到 Vulkan-Hpp 与 SPIRV 头
#   - 宿主机有 glslc（brew install shaderc），构建期把 GLSL 编成 SPIR-V
option(GEMMA_VULKAN "build ggml vulkan backend" OFF)
if(GEMMA_VULKAN)
    set(VULKAN_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../../../../third_party/vulkan)
    if(NOT EXISTS ${VULKAN_DIR}/include/vulkan/vulkan.hpp)
        message(FATAL_ERROR "缺少 Vulkan 头，请先运行 scripts/fetch_vulkan_headers.sh")
    endif()
    find_program(GLSLC_EXECUTABLE NAMES glslc HINTS /opt/homebrew/bin /usr/local/bin)
    if(NOT GLSLC_EXECUTABLE)
        message(FATAL_ERROR "缺少 glslc，请先 brew install shaderc")
    endif()

    set(GGML_VULKAN ON CACHE BOOL "" FORCE)
    # 交叉编译时 find_package 默认只在 sysroot 里找，而 SPIRV-Headers 在宿主机上
    set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE BOTH)
    list(APPEND CMAKE_PREFIX_PATH ${VULKAN_DIR}/spirv-cmake)
    set(Vulkan_GLSLC_EXECUTABLE ${GLSLC_EXECUTABLE} CACHE FILEPATH "" FORCE)
    # vulkan-hpp 与 NDK 的 vulkan 头版本要对齐，统一用 fetch 下来的那份
    include_directories(SYSTEM ${VULKAN_DIR}/include)
    add_compile_definitions(GEMMA_HAVE_VULKAN)

    # 构建期要跑宿主机工具 vulkan-shaders-gen：给它主机工具链并指明 ninja，
    # 否则 ExternalProject 找不到构建程序。
    find_program(HOST_CC NAMES clang HINTS /usr/bin)
    find_program(HOST_CXX NAMES clang++ HINTS /usr/bin)
    # 必须写成 CACHE：工具链文件里设普通变量对 CMAKE_MAKE_PROGRAM 无效
    file(WRITE ${CMAKE_BINARY_DIR}/host-toolchain.cmake
        "set(CMAKE_C_COMPILER \"${HOST_CC}\" CACHE FILEPATH \"\")\n"
        "set(CMAKE_CXX_COMPILER \"${HOST_CXX}\" CACHE FILEPATH \"\")\n"
        "set(CMAKE_MAKE_PROGRAM \"${CMAKE_MAKE_PROGRAM}\" CACHE FILEPATH \"\")\n")
    set(GGML_VULKAN_SHADERS_GEN_TOOLCHAIN ${CMAKE_BINARY_DIR}/host-toolchain.cmake CACHE FILEPATH "" FORCE)
    # 再往子工程的 CMAKE_ARGS 里补一次，双保险
    set(VULKAN_SHADER_GEN_CMAKE_ARGS "-DCMAKE_MAKE_PROGRAM=${CMAKE_MAKE_PROGRAM}" CACHE STRING "" FORCE)
endif()

add_subdirectory(${LLAMA_CPP_DIR} llama.cpp)

add_library(gemma SHARED
    napi_init.cpp
    gemma_engine.cpp
)

target_link_libraries(gemma PRIVATE
    llama-common
    mtmd
    llama
    ggml
    libace_napi.z.so
)
