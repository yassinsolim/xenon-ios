# The C++ core and its tests on any system. Apple platforms build the whole package from Package.swift.
cmake_minimum_required(VERSION 3.20)
project(xenon_ios_core CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
option(XENON_SANITIZE "AddressSanitizer and UndefinedBehaviorSanitizer" OFF)
find_package(Threads REQUIRED)

file(GLOB core_sources CONFIGURE_DEPENDS Sources/CXenonCore/*.cpp)
add_library(xenon_core STATIC ${core_sources})
target_include_directories(xenon_core PUBLIC Sources/CXenonCore/include Sources/CXenonCore)
target_link_libraries(xenon_core PUBLIC Threads::Threads)
target_compile_options(xenon_core PUBLIC -Wall -Wextra -Wpedantic -Wconversion -Werror)
if(XENON_SANITIZE)
    target_compile_options(xenon_core PUBLIC -fsanitize=address,undefined -fno-sanitize-recover=all)
    target_link_options(xenon_core PUBLIC -fsanitize=address,undefined)
endif()

add_executable(core_tests Tests/CoreTests/core_tests.cpp)
target_link_libraries(core_tests PRIVATE xenon_core)
enable_testing()
add_test(NAME core_tests COMMAND core_tests)
