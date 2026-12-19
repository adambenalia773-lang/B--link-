cmake_minimum_required(VERSION 3.20)
project(BLinkDesktopCore VERSION 0.9.1 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_library(SODIUM_LIBRARY NAMES sodium libsodium libsodium.so.23 REQUIRED)
find_package(Threads REQUIRED)

add_executable(blink ../tools/blink.cpp)
target_compile_definitions(blink PRIVATE BLP_PRODUCTION=1)
target_include_directories(blink PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/..")
target_link_libraries(blink PRIVATE "${SODIUM_LIBRARY}")
if(WIN32)
  target_link_libraries(blink PRIVATE ws2_32)
endif()

if(MSVC)
  target_compile_options(blink PRIVATE /W4 /permissive-)
else()
  target_compile_options(blink PRIVATE -Wall -Wextra -Wpedantic)
endif()
target_link_libraries(blink PRIVATE Threads::Threads)

install(TARGETS blink RUNTIME DESTINATION bin)
