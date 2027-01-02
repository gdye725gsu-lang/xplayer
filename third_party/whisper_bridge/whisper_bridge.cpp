#include "whisper_bridge.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#ifdef _WIN32
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#else
#include <pthread.h>
#endif

#include "whisper.h"

namespace {

constexpr size_t kBridgeWorkerStackBytes = 8 * 1024 * 1024;  // 8 MB

std::mutex g_bridge_mutex;
bool g_log_initialized = false;

void silent_whisper_log(enum ggml_log_level /*level*/,
                        const char* /*text*/,
                        void* /*user_data*/) {}

void ensure_silent_logger_locked() {
  if (!g_log_initialized) {
    whisper_log_set(silent_whisper_log, nullptr);
    g_log_initialized = true;
  }
}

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

struct StackTask {
  std::function<void()> fn;
};

#ifdef _WIN32
DWORD WINAPI stack_task_entry(LPVOID param) {
  auto* task = static_cast<StackTask*>(param);
  try {
    task->fn();
  } catch (...) {
  }
  return 0;
}
#else
void* stack_task_entry(void* param) {
  auto* task = static_cast<StackTask*>(param);
  try {
    task->fn();
  } catch (...) {
  }
  return nullptr;
}
#endif

// Executes heavy GGML model load / graph compute on an explicit 8 MB stack so
// small secondary stacks (e.g. 512 KB on Darwin or 1 MB on Android Bionic /
// Dart worker isolates) can never overflow during whisper.cpp inference.
void run_with_large_stack(std::function<void()> fn) {
  StackTask task{std::move(fn)};
#ifdef _WIN32
  HANDLE thread = CreateThread(nullptr, kBridgeWorkerStackBytes,
                               stack_task_entry, &task, 0, nullptr);
  if (thread != nullptr) {
    WaitForSingleObject(thread, INFINITE);
    CloseHandle(thread);
    return;
  }
#else
  pthread_attr_t attr;
  if (pthread_attr_init(&attr) == 0) {
    (void)pthread_attr_setstacksize(&attr, kBridgeWorkerStackBytes);
    pthread_t thread;
    const int rc = pthread_create(&thread, &attr, stack_task_entry, &task);
    pthread_attr_destroy(&attr);
    if (rc == 0) {
      pthread_join(thread, nullptr);
      return;
    }
  }
#endif
  try {
    task.fn();
  } catch (...) {
  }
}

#ifdef _WIN32
struct WinFileLoaderContext {
  FILE* file = nullptr;
};

size_t win_loader_read(void* ctx, void* output, size_t read_size) {
  auto* fctx = static_cast<WinFileLoaderContext*>(ctx);
  if (!fctx || !fctx->file) return 0;
  return std::fread(output, 1, read_size, fctx->file);
}

bool win_loader_eof(void* ctx) {
  auto* fctx = static_cast<WinFileLoaderContext*>(ctx);
  if (!fctx || !fctx->file) return true;
  return std::feof(fctx->file) != 0;
}

void win_loader_close(void* ctx) {
  auto* fctx = static_cast<WinFileLoaderContext*>(ctx);
  if (fctx && fctx->file) {
    std::fclose(fctx->file);
    fctx->file = nullptr;
  }
}

struct whisper_context* init_whisper_utf8_win32(
    const char* model_path,
    struct whisper_context_params cparams) {
  const int wlen = MultiByteToWideChar(CP_UTF8, 0, model_path, -1, nullptr, 0);
  if (wlen <= 0) {
    return whisper_init_from_file_with_params(model_path, cparams);
  }
  std::wstring wpath(static_cast<size_t>(wlen), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, model_path, -1, &wpath[0], wlen);
  WinFileLoaderContext fctx;
  fctx.file = _wfopen(wpath.c_str(), L"rb");
  if (!fctx.file) {
    return nullptr;
  }
  struct whisper_model_loader loader = {};
  loader.context = &fctx;
  loader.read = win_loader_read;
  loader.eof = win_loader_eof;
  loader.close = win_loader_close;
  struct whisper_context* ctx = whisper_init_with_params(&loader, cparams);
  win_loader_close(&fctx);
  return ctx;
}
#endif

}  // namespace

extern "C" {

XPLAYER_WHISPER_API const char* xplayer_whisper_version(void) {
  return whisper_version();
}

XPLAYER_WHISPER_API void* xplayer_whisper_init(const char* model_path) {
  if (!model_path || model_path[0] == '\0') {
    return nullptr;
  }
  std::lock_guard<std::mutex> lock(g_bridge_mutex);
  ensure_silent_logger_locked();

  struct whisper_context* ctx = nullptr;
  run_with_large_stack([&]() {
    struct whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = false;
    cparams.flash_attn = false;
#ifdef _WIN32
    ctx = init_whisper_utf8_win32(model_path, cparams);
#else
    ctx = whisper_init_from_file_with_params(model_path, cparams);
#endif
  });
  return static_cast<void*>(ctx);
}

XPLAYER_WHISPER_API void xplayer_whisper_free(void* ctx_ptr) {
  if (!ctx_ptr) return;
  std::lock_guard<std::mutex> lock(g_bridge_mutex);
  run_with_large_stack([&]() {
    whisper_free(static_cast<struct whisper_context*>(ctx_ptr));
  });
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
  std::lock_guard<std::mutex> lock(g_bridge_mutex);
  auto* ctx = static_cast<struct whisper_context*>(ctx_ptr);

  char* output = nullptr;
  run_with_large_stack([&]() {
    struct whisper_full_params wparams =
        whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wparams.print_realtime = false;
    wparams.print_progress = false;
    wparams.print_timestamps = false;
    wparams.print_special = false;
    wparams.translate = (translate != 0);
    wparams.no_context = true;
    wparams.no_timestamps = false;
    wparams.single_segment = false;
    wparams.suppress_blank = true;
    wparams.suppress_nst = true;
    wparams.temperature = 0.0f;
    wparams.temperature_inc = 0.2f;
    wparams.entropy_thold = 2.4f;
    wparams.logprob_thold = -1.2f;
    wparams.no_speech_thold = 0.72f;
    wparams.max_tokens = 0;
    wparams.n_threads =
        n_threads > 0 ? (n_threads > 8 ? 8 : n_threads) : 4;
    wparams.detect_language = false;

    std::string lang_storage;
    const bool multilingual = whisper_is_multilingual(ctx) != 0;
    if (!multilingual) {
      wparams.language = "en";
      wparams.translate = false;
    } else if (!language || language[0] == '\0' ||
               std::strcmp(language, "auto") == 0) {
      wparams.language = "auto";
    } else {
      lang_storage = language;
      if (whisper_lang_id(lang_storage.c_str()) < 0) {
        wparams.language = "auto";
      } else {
        wparams.language = lang_storage.c_str();
      }
    }

    // Pad at least 240 ms of trailing silence (and ensure minimum 1.25 s total
    // buffer) so STFT mel frames at the window tail never clip final syllables.
    constexpr int32_t kTailPadSamples = 3840;   // 240 ms @ 16 kHz
    constexpr int32_t kMinTotalSamples = 20000; // 1.25 s @ 16 kHz
    const int32_t target_len =
        (n_samples + kTailPadSamples) < kMinTotalSamples
            ? kMinTotalSamples
            : (n_samples + kTailPadSamples);
    std::vector<float> padded(static_cast<size_t>(target_len), 0.0f);
    std::memcpy(padded.data(), samples,
                static_cast<size_t>(n_samples) * sizeof(float));

    if (whisper_full(ctx, wparams, padded.data(), target_len) != 0) {
      output = nullptr;
      return;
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
    output = copy_c_string(combined);
  });
  return output;
}

XPLAYER_WHISPER_API char* xplayer_whisper_transcribe_timed(
    void* ctx_ptr,
    const float* samples,
    int32_t n_samples,
    const char* language,
    int32_t translate,
    int32_t n_threads) {
  if (!ctx_ptr || !samples || n_samples <= 0) {
    return copy_c_string("");
  }
  std::lock_guard<std::mutex> lock(g_bridge_mutex);
  auto* ctx = static_cast<struct whisper_context*>(ctx_ptr);

  char* output = nullptr;
  run_with_large_stack([&]() {
    struct whisper_full_params wparams =
        whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wparams.print_realtime = false;
    wparams.print_progress = false;
    wparams.print_timestamps = false;
    wparams.print_special = false;
    wparams.translate = (translate != 0);
    wparams.no_context = true;
    wparams.no_timestamps = false;
    wparams.single_segment = false;
    wparams.suppress_blank = true;
    wparams.suppress_nst = true;
    wparams.temperature = 0.0f;
    wparams.temperature_inc = 0.2f;
    wparams.entropy_thold = 2.4f;
    wparams.logprob_thold = -1.2f;
    wparams.no_speech_thold = 0.72f;
    wparams.max_tokens = 0;
    wparams.n_threads =
        n_threads > 0 ? (n_threads > 8 ? 8 : n_threads) : 4;
    wparams.detect_language = false;

    std::string lang_storage;
    const bool multilingual = whisper_is_multilingual(ctx) != 0;
    if (!multilingual) {
      wparams.language = "en";
      wparams.translate = false;
    } else if (!language || language[0] == '\0' ||
               std::strcmp(language, "auto") == 0) {
      wparams.language = "auto";
    } else {
      lang_storage = language;
      if (whisper_lang_id(lang_storage.c_str()) < 0) {
        wparams.language = "auto";
      } else {
        wparams.language = lang_storage.c_str();
      }
    }

    const int32_t max_audio_ms =
        static_cast<int32_t>((static_cast<int64_t>(n_samples) * 1000) / 16000);
    constexpr int32_t kTailPadSamples = 3840;
    constexpr int32_t kMinTotalSamples = 20000;
    const int32_t target_len =
        (n_samples + kTailPadSamples) < kMinTotalSamples
            ? kMinTotalSamples
            : (n_samples + kTailPadSamples);
    std::vector<float> padded(static_cast<size_t>(target_len), 0.0f);
    std::memcpy(padded.data(), samples,
                static_cast<size_t>(n_samples) * sizeof(float));

    if (whisper_full(ctx, wparams, padded.data(), target_len) != 0) {
      output = nullptr;
      return;
    }

    const int n_segments = whisper_full_n_segments(ctx);
    std::string encoded;
    for (int i = 0; i < n_segments; ++i) {
      const float no_speech = whisper_full_get_segment_no_speech_prob(ctx, i);
      if (no_speech > 0.88f) {
        continue;
      }
      const char* seg = whisper_full_get_segment_text(ctx, i);
      if (!seg) continue;
      std::string piece = trim_whitespace(seg);
      for (char& ch : piece) {
        if (ch == '\t' || ch == '\r' || ch == '\n') {
          ch = ' ';
        }
      }
      piece = trim_whitespace(piece);
      if (piece.empty()) continue;

      int64_t t0_ms = whisper_full_get_segment_t0(ctx, i) * 10;
      int64_t t1_ms = whisper_full_get_segment_t1(ctx, i) * 10;
      if (t0_ms < 0) t0_ms = 0;
      if (max_audio_ms > 0 && t0_ms > max_audio_ms) t0_ms = max_audio_ms;
      if (t1_ms < t0_ms) t1_ms = t0_ms;
      if (max_audio_ms > 0 && t1_ms > max_audio_ms + 300) {
        t1_ms = max_audio_ms + 300;
      }

      encoded.append(std::to_string(t0_ms));
      encoded.push_back('\t');
      encoded.append(std::to_string(t1_ms));
      encoded.push_back('\t');
      encoded.append(piece);
      encoded.push_back('\n');
    }
    output = copy_c_string(encoded);
  });
  return output;
}

XPLAYER_WHISPER_API const char* xplayer_whisper_detected_lang(void* ctx_ptr) {
  if (!ctx_ptr) return "";
  std::lock_guard<std::mutex> lock(g_bridge_mutex);
  try {
    auto* ctx = static_cast<struct whisper_context*>(ctx_ptr);
    const int lang_id = whisper_full_lang_id(ctx);
    if (lang_id < 0) return "";
    const char* code = whisper_lang_str(lang_id);
    return code ? code : "";
  } catch (...) {
    return "";
  }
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
