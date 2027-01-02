#ifndef XPLAYER_WHISPER_BRIDGE_H
#define XPLAYER_WHISPER_BRIDGE_H

#include <stdint.h>

#if defined(_WIN32)
#  if defined(XPLAYER_WHISPER_BUILD)
#    define XPLAYER_WHISPER_API __declspec(dllexport)
#  else
#    define XPLAYER_WHISPER_API __declspec(dllimport)
#  endif
#else
#  define XPLAYER_WHISPER_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

XPLAYER_WHISPER_API const char* xplayer_whisper_version(void);

XPLAYER_WHISPER_API void* xplayer_whisper_init(const char* model_path);

XPLAYER_WHISPER_API void xplayer_whisper_free(void* ctx_ptr);

XPLAYER_WHISPER_API char* xplayer_whisper_transcribe_pcm(
    void* ctx_ptr,
    const float* samples,
    int32_t n_samples,
    const char* language,
    int32_t translate,
    int32_t n_threads);

XPLAYER_WHISPER_API char* xplayer_whisper_transcribe_timed(
    void* ctx_ptr,
    const float* samples,
    int32_t n_samples,
    const char* language,
    int32_t translate,
    int32_t n_threads);

XPLAYER_WHISPER_API const char* xplayer_whisper_detected_lang(void* ctx_ptr);

XPLAYER_WHISPER_API void xplayer_whisper_free_text(char* text);

XPLAYER_WHISPER_API void* xplayer_whisper_alloc(int32_t byte_size);

XPLAYER_WHISPER_API void xplayer_whisper_free_mem(void* ptr);

#ifdef __cplusplus
}
#endif

#endif  // XPLAYER_WHISPER_BRIDGE_H
