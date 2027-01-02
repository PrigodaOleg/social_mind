cmake_minimum_required(VERSION 3.18)
project(kinnee_stt LANGUAGES C CXX)

# whisper.cpp — пин тега v1.7.6 (спайк 8.4: >= 1.5.2, abort-колбэк и
# whisper_lang_auto_detect в API). CPU-only, без примеров и тестов.
include(FetchContent)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP ON CACHE BOOL "" FORCE)
FetchContent_Declare(
  whisper_cpp
  URL https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v1.7.6.tar.gz
)
FetchContent_MakeAvailable(whisper_cpp)

add_library(kinnee_stt SHARED ../src/kinnee_stt_shim.c)

target_include_directories(kinnee_stt PRIVATE
  ${CMAKE_CURRENT_SOURCE_DIR}/../src
  ${whisper_cpp_SOURCE_DIR}/include
  ${whisper_cpp_SOURCE_DIR}/ggml/include)

target_link_libraries(kinnee_stt PRIVATE whisper)

# OpenMP статически (спайк 8.4 п.6: libomp в линковку плагина явно) —
# иначе динамический libomp.so не попадает в APK.
target_link_options(kinnee_stt PRIVATE "-static-openmp")

if(ANDROID)
  target_link_libraries(kinnee_stt PRIVATE log)
endif()
