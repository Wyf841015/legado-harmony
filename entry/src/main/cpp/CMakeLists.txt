cmake_minimum_required(VERSION 3.5.0)
project(legado_synchttp)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

include_directories(${NATIVERENDER_ROOT_PATH})

# N-API 头文件由鸿蒙 SDK 提供（ohos_napi 是系统内建库，无需额外链接）
add_library(entry SHARED
    napi_init.cpp
    sync_http.cpp
    probe.cpp)

target_link_libraries(entry PUBLIC libace_napi.z.so)
