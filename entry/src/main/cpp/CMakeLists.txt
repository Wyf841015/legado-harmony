cmake_minimum_required(VERSION 3.5.0)
project(legado_synchttp)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

include_directories(${NATIVERENDER_ROOT_PATH})

# ── mbedTLS：自带 TLS 栈，解决「设备上没有可 dlopen 的 libssl」的问题 ──
# 许可证：Apache-2.0 OR GPL-2.0-or-later（双许可，与 GPL-3.0 兼容）
# 只编库、不编测试和示例程序，否则构建时间会翻好几倍。
# 源码放在项目外（/vol2 空间大，/vol3 只有 17G），跨卷不能用相对路径，
# 所以走一个可覆盖的变量：CI/他人构建时用 -DLEGADO_MBEDTLS_DIR=... 指定即可。
if(NOT DEFINED LEGADO_MBEDTLS_DIR)
  set(LEGADO_MBEDTLS_DIR "/vol2/1000/DevEco/thirdparty/mbedtls-3.6.2")
endif()
set(MBEDTLS_DIR "${LEGADO_MBEDTLS_DIR}")
if(EXISTS "${MBEDTLS_DIR}/CMakeLists.txt")
  set(ENABLE_TESTING OFF CACHE BOOL "" FORCE)
  set(ENABLE_PROGRAMS OFF CACHE BOOL "" FORCE)
  set(USE_SHARED_MBEDTLS_LIBRARY OFF CACHE BOOL "" FORCE)
  set(USE_STATIC_MBEDTLS_LIBRARY ON CACHE BOOL "" FORCE)
  set(MBEDTLS_FATAL_WARNINGS OFF CACHE BOOL "" FORCE)
  add_subdirectory(${MBEDTLS_DIR} ${CMAKE_CURRENT_BINARY_DIR}/mbedtls)
  set(MBEDTLS_AVAILABLE TRUE)
else()
  message(WARNING "找不到 mbedTLS 源码：${MBEDTLS_DIR}，同步 HTTPS 将不可用")
  set(MBEDTLS_AVAILABLE FALSE)
endif()

# N-API 头文件由鸿蒙 SDK 提供（ohos_napi 是系统内建库，无需额外链接）
add_library(entry SHARED
    napi_init.cpp
    sync_http.cpp
    tls_http.cpp
    zip_reader.cpp
    probe.cpp)

target_link_libraries(entry PUBLIC libace_napi.z.so)

if(MBEDTLS_AVAILABLE)
  target_compile_definitions(entry PRIVATE LEGADO_HAVE_MBEDTLS=1)
  target_include_directories(entry PRIVATE ${MBEDTLS_DIR}/include)
  target_link_libraries(entry PUBLIC mbedtls mbedx509 mbedcrypto)
endif()

target_link_libraries(entry PUBLIC dl)

# zlib：NDK sysroot 自带（native/sysroot/usr/lib/<arch>/libz.so），
# 用来做同步 raw-inflate —— @ohos.zlib 的解压全是异步 Promise，同步求值里用不了。
target_link_libraries(entry PUBLIC z)
