Pod::Spec.new do |s|
  s.name             = 'xplayer_whisper'
  s.version          = '1.9.6'
  s.summary          = 'Native ggml-org/whisper.cpp voice-to-text FFI bridge for XPlayer'
  s.description      = 'Compiles ggml-org/whisper.cpp and exposes C ABI symbols for XPlayer Dart FFI.'
  s.homepage         = 'https://github.com/gdye725gsu-lang/xplayer'
  s.license          = { :file => '../../whisper.cpp/LICENSE' }
  s.author           = 'gdye725gsu-lang'
  s.source           = { :path => '.' }

  bridge_link = File.join(__dir__, 'src_bridge')
  whisper_link = File.join(__dir__, 'src_whisper')
  File.symlink('..', bridge_link) unless File.exist?(bridge_link) || File.symlink?(bridge_link)
  File.symlink('../../whisper.cpp', whisper_link) unless File.exist?(whisper_link) || File.symlink?(whisper_link)

  s.public_header_files = 'src_bridge/whisper_bridge.h'
  s.source_files = [
    'src_bridge/whisper_bridge.h',
    'src_bridge/whisper_bridge.cpp',
    'src_bridge/arch_quants.c',
    'src_bridge/arch_repack.cpp',
    'src_bridge/c_ggml_cpu.c',
    'src_whisper/include/whisper.h',
    'src_whisper/src/whisper.cpp',
    'src_whisper/src/whisper-arch.h',
    'src_whisper/src/whisper-logging.h',
    'src_whisper/src/aneforge/whisper-aneforge.h',
    'src_whisper/src/aneforge/whisper-aneforge.cpp',
    'src_whisper/ggml/include/*.h',
    'src_whisper/ggml/src/ggml.c',
    'src_whisper/ggml/src/ggml-alloc.c',
    'src_whisper/ggml/src/ggml-backend.cpp',
    'src_whisper/ggml/src/ggml-backend-meta.cpp',
    'src_whisper/ggml/src/ggml-backend-reg.cpp',
    'src_whisper/ggml/src/ggml-backend-dl.cpp',
    'src_whisper/ggml/src/ggml-opt.cpp',
    'src_whisper/ggml/src/ggml-quants.c',
    'src_whisper/ggml/src/ggml-threading.cpp',
    'src_whisper/ggml/src/gguf.cpp',
    'src_whisper/ggml/src/*.h',
    'src_whisper/ggml/src/ggml-cpu/ggml-cpu.cpp',
    'src_whisper/ggml/src/ggml-cpu/repack.cpp',
    'src_whisper/ggml/src/ggml-cpu/hbm.cpp',
    'src_whisper/ggml/src/ggml-cpu/quants.c',
    'src_whisper/ggml/src/ggml-cpu/traits.cpp',
    'src_whisper/ggml/src/ggml-cpu/binary-ops.cpp',
    'src_whisper/ggml/src/ggml-cpu/unary-ops.cpp',
    'src_whisper/ggml/src/ggml-cpu/vec.cpp',
    'src_whisper/ggml/src/ggml-cpu/ops.cpp',
    'src_whisper/ggml/src/ggml-cpu/*.h',
    'src_whisper/ggml/src/ggml-cpu/amx/*.cpp',
    'src_whisper/ggml/src/ggml-cpu/amx/*.h',
    'src_whisper/ggml/src/ggml-cpu/tiled/*.cpp',
    'src_whisper/ggml/src/ggml-cpu/tiled/*.h',
  ]
  s.preserve_paths = [
    'src_whisper/ggml/src/ggml-cpu/ggml-cpu.c',
    'src_whisper/ggml/src/ggml-cpu/arch/**/*',
  ]

  s.frameworks = 'Accelerate', 'Foundation'
  s.libraries = 'c++'
  s.platform = :osx, '10.15'

  inc_flags = [
    '"$(PODS_TARGET_SRCROOT)/src_bridge"',
    '"$(PODS_TARGET_SRCROOT)/src_whisper/include"',
    '"$(PODS_TARGET_SRCROOT)/src_whisper/src"',
    '"$(PODS_TARGET_SRCROOT)/src_whisper/ggml/include"',
    '"$(PODS_TARGET_SRCROOT)/src_whisper/ggml/src"',
    '"$(PODS_TARGET_SRCROOT)/src_whisper/ggml/src/ggml-cpu"',
  ].join(' ')

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17',
    'GCC_C_LANGUAGE_STANDARD' => 'c11',
    'HEADER_SEARCH_PATHS' => "$(inherited) #{inc_flags}",
    'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) XPLAYER_WHISPER_BUILD=1 GGML_USE_CPU=1 GGML_USE_ACCELERATE=1 ACCELERATE_NEW_LAPACK=1 ACCELERATE_LAPACK_ILP64=1 GGML_SCHED_MAX_COPIES=4 _DARWIN_C_SOURCE=1',
    'OTHER_CFLAGS' => '$(inherited) -O3 -w',
    'OTHER_CPLUSPLUSFLAGS' => '$(inherited) -O3 -w',
  }
end
