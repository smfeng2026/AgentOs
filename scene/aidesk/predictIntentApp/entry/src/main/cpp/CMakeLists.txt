cmake_minimum_required(VERSION 3.13)
project(predictintent)

set(MNN_ROOT ${CMAKE_CURRENT_SOURCE_DIR}/../../../../.native_build/MNN)
set(MNN_BUILD ${MNN_ROOT}/build-ohos)

add_library(predictintent SHARED napi_bridge.cpp)

target_include_directories(predictintent PRIVATE
    ${MNN_ROOT}/include
    ${MNN_ROOT}/3rd_party
    ${MNN_ROOT}/transformers/llm/engine/include)

target_link_libraries(predictintent PUBLIC
    ${MNN_BUILD}/libMNN.so
    libhilog_ndk.z.so
    libace_napi.z.so)