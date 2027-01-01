Pod::Spec.new do |s|
  s.name             = 'xplayer_whisper'
  s.version          = '1.9.6'
  s.summary          = 'Native ggml-org/whisper.cpp voice-to-text FFI bridge for XPlayer'
  s.description      = 'Compiles ggml-org/whisper.cpp and exposes C ABI symbols for XPlayer Dart FFI.'
  s.homepage         = 'https://github.com/gdye725gsu-lang/xplayer'
  s.license          = { :file => 'whisper.cpp/LICENSE' }
  s.author           = 'gdye725gsu-lang'
  s.source           = { :path => '.' }

  s.public_header_files = 'whisper_bridge/whisper_bridge.h'
  s.source_files = [
    'whisper_bridge/whisper_bridge.h',
    'whisper_bridge/whisper_bridge.cpp',
    'whisper_bridge/arch_quants.c',
    'whisper_bridge/arch_repack.cpp',
    'whisper_bridge/c_ggml_cpu.c',
    'whisper.cpp/include/whisper.h',
    'whisper.cpp/src/whisper.cpp',
    'whisper.cpp/src/whisper-arch.h',
    'whisper.cpp/src/whisper-logging.h',
    'whisper.cpp/src/aneforge/whisper-aneforge.h',
    'whisper.cpp/src/aneforge/whisper-aneforge.cpp',
    'whisper.cpp/ggml/include/*.h',
    'whisper.cpp/ggml/src/ggml.c',
    'whisper.cpp/ggml/src/ggml-alloc.c',
    'whisper.cpp/ggml/src/ggml-backend.cpp',
    'whisper.cpp/ggml/src/ggml-backend-meta.cpp',
    'whisper.cpp/ggml/src/ggml-backend-reg.cpp',
    'whisper.cpp/ggml/src/ggml-backend-dl.cpp',
    'whisper.cpp/ggml/src/ggml-opt.cpp',
    'whisper.cpp/ggml/src/ggml-quants.c',
    'whisper.cpp/ggml/src/ggml-threading.cpp',
    'whisper.cpp/ggml/src/gguf.cpp',
    'whisper.cpp/ggml/src/*.h',
    'whisper.cpp/ggml/src/ggml-cpu/ggml-cpu.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/repack.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/hbm.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/quants.c',
    'whisper.cpp/ggml/src/ggml-cpu/traits.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/binary-ops.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/unary-ops.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/vec.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/ops.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/*.h',
    'whisper.cpp/ggml/src/ggml-cpu/amx/*.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/amx/*.h',
    'whisper.cpp/ggml/src/ggml-cpu/tiled/*.cpp',
    'whisper.cpp/ggml/src/ggml-cpu/tiled/*.h',
  ]
  s.preserve_paths = [
    'whisper.cpp/ggml/src/ggml-cpu/ggml-cpu.c',
    'whisper.cpp/ggml/src/ggml-cpu/arch/**/*',
  ]

  s.frameworks = 'Accelerate', 'Foundation'
  s.libraries = 'c++'
  s.osx.deployment_target = '10.15'
  s.ios.deployment_target = '13.0'

  inc_flags = [
    '"$(PODS_TARGET_SRCROOT)/whisper_bridge"',
    '"$(PODS_TARGET_SRCROOT)/whisper.cpp/include"',
    '"$(PODS_TARGET_SRCROOT)/whisper.cpp/src"',
    '"$(PODS_TARGET_SRCROOT)/whisper.cpp/ggml/include"',
    '"$(PODS_TARGET_SRCROOT)/whisper.cpp/ggml/src"',
    '"$(PODS_TARGET_SRCROOT)/whisper.cpp/ggml/src/ggml-cpu"',
  ].join(' ')

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_C_LANGUAGE_STANDARD' => 'c11',
    'HEADER_SEARCH_PATHS' => "$(inherited) #{inc_flags}",
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) XPLAYER_WHISPER_BUILD=1 GGML_USE_CPU=1 GGML_USE_ACCELERATE=1 GGML_SCHED_MAX_COPIES=4 _DARWIN_C_SOURCE=1',
    'OTHER_CFLAGS' => '$(inherited) -O3 -w',
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -O3 -w',
  }
end
