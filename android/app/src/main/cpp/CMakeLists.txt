cmake_minimum_required(VERSION 3.22)
project(makuplayer LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# ZeroFG (Apache-2.0 OR GPL-2.0-or-later; used under Apache-2.0) is vendored
# under third_party/zerofg. Its shaders ship precompiled (shaders/prebuilt), so
# no Python / glslang is needed at build time. Point it at the NDK's Vulkan
# headers explicitly.
set(ZEROFG_PREBUILT_SHADERS ON CACHE STRING "" FORCE)
set(ZEROFG_VULKAN_HEADERS_DIR "${CMAKE_SYSROOT}/usr/include" CACHE PATH "" FORCE)
add_subdirectory(third_party/zerofg EXCLUDE_FROM_ALL)

# libmpv (the same .so the AAR packages at runtime; here only as a link-time
# import + headers). Linking it also gives the independent subtitle layer access
# to the libass symbols exported by libmpv.so.
set(MPV_DIR "${CMAKE_CURRENT_SOURCE_DIR}/third_party/mpv")
add_library(mpv SHARED IMPORTED)
set_target_properties(mpv PROPERTIES IMPORTED_LOCATION "${MPV_DIR}/arm64-v8a/libmpv.so")
target_include_directories(mpv INTERFACE "${MPV_DIR}/include")

add_library(makuplayer SHARED player_renderer.cpp subtitle_layer.cpp)
target_link_libraries(makuplayer PRIVATE
    zerofg
    mpv
    android
    log
    vulkan
)
target_compile_options(makuplayer PRIVATE -O2 -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers)
# max-page-size=16384: align ELF segments for devices with 16 KB pages (Android 15+).
target_link_options(makuplayer PRIVATE -Wl,--build-id=sha1 -Wl,-z,max-page-size=16384)