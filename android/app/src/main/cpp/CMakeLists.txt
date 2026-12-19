cmake_minimum_required(VERSION 3.22.1)
project(blink_native LANGUAGES CXX)

set(BLINK_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../../../../")
get_filename_component(BLINK_ROOT "${BLINK_ROOT}" ABSOLUTE)

# libsodium is consumed from the official Android AAR through Android Prefab.
# This supplies ABI-correct shared libraries without hand-copying .so files.
find_package(sodium REQUIRED CONFIG)

add_library(blink_native SHARED blink_jni.cpp blink_receiver_jni.cpp)
target_compile_features(blink_native PRIVATE cxx_std_17)
target_compile_definitions(blink_native PRIVATE BLP_PRODUCTION=1)
target_include_directories(blink_native PRIVATE "${BLINK_ROOT}")
target_compile_options(blink_native PRIVATE -Wall -Wextra -Werror=return-type)
find_library(log-lib log)
target_link_libraries(blink_native PRIVATE sodium::sodium ${log-lib})
