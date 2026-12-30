cmake_minimum_required(VERSION 3.18)
project(libretro_host LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

add_library(libretro_host SHARED
  libretro_host.cpp
)

target_include_directories(libretro_host PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})

if(ANDROID)
  # Google Play 16 KB memory page size alignment requirement (Android 15/16+)
  target_link_options(libretro_host PRIVATE "-Wl,-z,max-page-size=16384")
  target_link_libraries(libretro_host PRIVATE log dl OpenSLES)
elseif(WIN32)
  target_compile_definitions(libretro_host PRIVATE _CRT_SECURE_NO_WARNINGS)
  target_link_libraries(libretro_host PRIVATE winmm)
else()
  target_link_libraries(libretro_host PRIVATE dl pthread)
endif()
