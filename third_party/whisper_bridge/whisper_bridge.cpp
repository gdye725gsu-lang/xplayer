#include "whisper_bridge.h"

#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>

#include "whisper.h"

namespace {

std::once_flag g_log_init_once;

void silent_whisper_log(enum ggml_log_level /*level*/,
                        const char* /*text*/,
                        void* /*user_data*/) {}

char* copy_c_string(const std::string& value) {
  char* out = static_cast<char*>(std::malloc(value.size() + 1));
  if (!out) return nullptr;
  std::memcpy(out, value.c_str(), value.size() + 1);
  return out;
}

std::string trim_whitespace(const std::string& s) {
  size_t start = 0;
  while (start < s.size() &&
         (s[start] == ' ' || s[start] == '\t' || s[start] == '\r' ||
          s[start] == '\n')) {
    ++start;
  }
  size_t end = s.size();
  while (end > start &&
         (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\r' ||
          s[end - 1] == '\n')) {
    --end;
  }
  return s.substr(start, end - start);
}

}  // namespace

extern "C" {

XPLAYER_WHISPER_API const char* xplayer_whisper_version(void) {
  return whisper_version();
}

XPLAYER_WHISPER_API void* xplayer_whisper_init(const char* model_path) {
  if (!model_path || model_path[0] == '\0') {
    return nullptr;
  }
  std::call_once(g_log_init_once, []() {
    whisper_log_set(silent_whisper_log, nullptr);
  });

  struct whisper_context_params cparams = whisper_context_default_params();
  cparams.use_gpu = false;
  cparams.flash_attn = false;
  struct whisper_context* ctx =
      whisper_init_from_file_with_params(model_path, cparams);
  return static_cast<void*>(ctx);
}

XPLAYER_WHISPER_API void xplayer_whisper_free(void* ctx_ptr) {
  if (!ctx_ptr) return;
  whisper_free(static_cast<struct whisper_context*>(ctx_ptr));
}

XPLAYER_WHISPER_API char* xplayer_whisper_transcribe_pcm(
    void* ctx_ptr,
    const float* samples,
    int32_t n_samples,
    const char* language,
    int32_t translate,
    int32_t n_threads) {
  if (!ctx_ptr || !samples || n_samples <= 0) {
    return copy_c_string("");
  }
  auto* ctx = static_cast<struct whisper_context*>(ctx_ptr);

  struct whisper_full_params wparams =
      whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
  wparams.print_realtime = false;
  wparams.print_progress = false;
  wparams.print_timestamps = false;
  wparams.print_special = false;
  wparams.translate = (translate != 0);
  wparams.no_context = true;
  wparams.no_timestamps = true;
  wparams.single_segment = false;
  wparams.suppress_blank = true;
  wparams.suppress_nst = true;
  wparams.n_threads = n_threads > 0 ? n_threads : 4;
  wparams.detect_language = false;

  const bool multilingual = whisper_is_multilingual(ctx) != 0;
  if (!multilingual) {
    wparams.language = "en";
    wparams.translate = false;
  } else if (!language || language[0] == '\0' ||
             std::strcmp(language, "auto") == 0) {
    wparams.language = "auto";
  } else {
    wparams.language = language;
  }

  if (whisper_full(ctx, wparams, samples, n_samples) != 0) {
    return nullptr;
  }

  const int n_segments = whisper_full_n_segments(ctx);
  std::string combined;
  for (int i = 0; i < n_segments; ++i) {
    const float no_speech = whisper_full_get_segment_no_speech_prob(ctx, i);
    if (no_speech > 0.88f) {
      continue;
    }
    const char* seg = whisper_full_get_segment_text(ctx, i);
    if (!seg) continue;
    const std::string piece = trim_whitespace(seg);
    if (piece.empty()) continue;
    if (!combined.empty()) {
      combined.push_back(' ');
    }
    combined.append(piece);
  }
  return copy_c_string(combined);
}

XPLAYER_WHISPER_API const char* xplayer_whisper_detected_lang(void* ctx_ptr) {
  if (!ctx_ptr) return "";
  auto* ctx = static_cast<struct whisper_context*>(ctx_ptr);
  const int lang_id = whisper_full_lang_id(ctx);
  if (lang_id < 0) return "";
  const char* code = whisper_lang_str(lang_id);
  return code ? code : "";
}

XPLAYER_WHISPER_API void xplayer_whisper_free_text(char* text) {
  if (text) {
    std::free(text);
  }
}

XPLAYER_WHISPER_API void* xplayer_whisper_alloc(int32_t byte_size) {
  if (byte_size <= 0) return nullptr;
  return std::calloc(static_cast<size_t>(byte_size), 1);
}

XPLAYER_WHISPER_API void xplayer_whisper_free_mem(void* ptr) {
  if (ptr) {
    std::free(ptr);
  }
}

}  // extern "C"
