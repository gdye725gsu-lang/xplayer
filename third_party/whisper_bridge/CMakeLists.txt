cmake_minimum_required(VERSION 3.10)
project(xplayer_whisper LANGUAGES C CXX)

set(WHISPER_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../whisper.cpp")

set(XPLAYER_WHISPER_SOURCES
  "${CMAKE_CURRENT_SOURCE_DIR}/whisper_bridge.cpp"
  "${CMAKE_CURRENT_SOURCE_DIR}/arch_quants.c"
  "${CMAKE_CURRENT_SOURCE_DIR}/arch_repack.cpp"
  "${CMAKE_CURRENT_SOURCE_DIR}/c_ggml_cpu.c"
  "${WHISPER_ROOT}/src/whisper.cpp"
  "${WHISPER_ROOT}/src/aneforge/whisper-aneforge.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml.c"
  "${WHISPER_ROOT}/ggml/src/ggml-alloc.c"
  "${WHISPER_ROOT}/ggml/src/ggml-backend.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-backend-meta.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-backend-reg.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-backend-dl.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-opt.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-quants.c"
  "${WHISPER_ROOT}/ggml/src/ggml-threading.cpp"
  "${WHISPER_ROOT}/ggml/src/gguf.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/ggml-cpu.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/repack.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/hbm.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/quants.c"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/traits.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/amx/amx.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/amx/mmq.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/tiled/tiled.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/tiled/tiled-kernel.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/binary-ops.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/unary-ops.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/vec.cpp"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu/ops.cpp"
)

add_library(xplayer_whisper SHARED ${XPLAYER_WHISPER_SOURCES})

set_target_properties(xplayer_whisper PROPERTIES
  C_STANDARD 11
  C_STANDARD_REQUIRED ON
  CXX_STANDARD 17
  CXX_STANDARD_REQUIRED ON
  POSITION_INDEPENDENT_CODE ON
  C_VISIBILITY_PRESET hidden
  CXX_VISIBILITY_PRESET hidden
)

target_include_directories(xplayer_whisper PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}"
  "${WHISPER_ROOT}/include"
  "${WHISPER_ROOT}/src"
  "${WHISPER_ROOT}/ggml/include"
  "${WHISPER_ROOT}/ggml/src"
  "${WHISPER_ROOT}/ggml/src/ggml-cpu"
)

target_compile_definitions(xplayer_whisper PRIVATE
  XPLAYER_WHISPER_BUILD=1
  GGML_USE_CPU=1
  GGML_SCHED_MAX_COPIES=4
)

if(WIN32)
  target_compile_definitions(xplayer_whisper PRIVATE
    _CRT_SECURE_NO_WARNINGS
    _DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR
    NOMINMAX
  )
  if(MSVC)
    target_compile_options(xplayer_whisper PRIVATE /EHsc /O2 /W0)
  endif()
  target_link_libraries(xplayer_whisper PRIVATE advapi32)
else()
  target_compile_options(xplayer_whisper PRIVATE -O3 -pthread -w)
  if(CMAKE_SYSTEM_NAME MATCHES "Linux|Android")
    target_compile_definitions(xplayer_whisper PRIVATE _GNU_SOURCE _XOPEN_SOURCE=600)
  elseif(APPLE)
    target_compile_definitions(xplayer_whisper PRIVATE _DARWIN_C_SOURCE)
  endif()
endif()

find_package(Threads REQUIRED)
target_link_libraries(xplayer_whisper PRIVATE Threads::Threads)

if(APPLE)
  find_library(ACCELERATE_FRAMEWORK Accelerate)
  if(ACCELERATE_FRAMEWORK)
    target_compile_definitions(xplayer_whisper PRIVATE
      GGML_USE_ACCELERATE
    )
    target_link_libraries(xplayer_whisper PRIVATE ${ACCELERATE_FRAMEWORK})
  endif()
elseif(NOT WIN32)
  target_link_libraries(xplayer_whisper PRIVATE m dl)
endif()

if(ANDROID)
  if(ANDROID_ABI STREQUAL "armeabi-v7a")
    target_compile_options(xplayer_whisper PRIVATE -mfpu=neon)
  endif()
  target_link_libraries(xplayer_whisper PRIVATE log)
  target_link_options(xplayer_whisper PRIVATE
    "-Wl,-z,max-page-size=16384"
    "-Wl,--exclude-libs,ALL"
  )
endif()
