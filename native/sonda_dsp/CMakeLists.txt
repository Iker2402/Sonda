# Sonda's native sound helpers (libsonda_dsp / sonda_dsp.dll), shared by the
# Android, Windows and Linux builds.
cmake_minimum_required(VERSION 3.10)
project(sonda_dsp LANGUAGES CXX)

add_library(sonda_dsp SHARED sonda_dsp.cpp)
set_target_properties(sonda_dsp PROPERTIES
  CXX_STANDARD 17
  CXX_STANDARD_REQUIRED ON
  CXX_VISIBILITY_PRESET hidden
  POSITION_INDEPENDENT_CODE ON)
target_include_directories(sonda_dsp PRIVATE third_party)
if(MSVC)
  # /O2 only outside Debug: Debug adds the run-time checks (/RTC1), which
  # MSVC refuses next to /O2 (error D8016). The automatic tester builds
  # Debug.
  target_compile_options(sonda_dsp PRIVATE $<$<NOT:$<CONFIG:Debug>>:/O2> /fp:fast /W3)
else()
  target_compile_options(sonda_dsp PRIVATE -O3 -ffast-math -Wno-unused-parameter)
endif()
if(ANDROID)
  # 16 KB pages (Android 15+).
  target_link_options(sonda_dsp PRIVATE "-Wl,-z,max-page-size=16384")
endif()
