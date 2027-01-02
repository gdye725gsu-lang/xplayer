import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xplayer/services/whisper/whisper_audio_sampler.dart';
import 'package:xplayer/services/whisper/whisper_ffi.dart';
import 'package:xplayer/services/whisper/whisper_model_manager.dart';

class WhisperLanguageOption {
  final String code;
  final String badge;
  final String nativeLabel;

  const WhisperLanguageOption({
    required this.code,
    required this.badge,
    required this.nativeLabel,
  });
}

typedef WhisperSamplerFn = Future<Float32List> Function(
  String streamUrl,
  Map<String, String> headers,
);

typedef WhisperTranscribeFn = Future<WhisperTranscriptionResult?> Function({
  required Float32List samples,
  required String language,
  required bool translateToEnglish,
  required String modelId,
  required String serverUrl,
});

/// Manages live `ggml-org/whisper.cpp` voice-to-text state, GGML model readiness,
/// start/stop lifecycle, background suspension, and instant language switching.
class WhisperController extends ChangeNotifier {
  static const String _prefLangKey = 'whisper_cpp_lang';
  static const String _prefTranslateKey = 'whisper_cpp_translate_en';
  static const String _prefModelKey = 'whisper_cpp_model';
  static const String _prefServerKey = 'whisper_cpp_server_url';

  static const List<WhisperLanguageOption> supportedLanguages = [
    WhisperLanguageOption(code: 'auto', badge: 'AUTO', nativeLabel: 'Auto'),
    WhisperLanguageOption(code: 'en', badge: 'EN', nativeLabel: 'English'),
    WhisperLanguageOption(code: 'zh', badge: 'ZH', nativeLabel: '中文'),
    WhisperLanguageOption(code: 'ja', badge: 'JA', nativeLabel: '日本語'),
    WhisperLanguageOption(code: 'ko', badge: 'KO', nativeLabel: '한국어'),
    WhisperLanguageOption(code: 'es', badge: 'ES', nativeLabel: 'Español'),
    WhisperLanguageOption(code: 'fr', badge: 'FR', nativeLabel: 'Français'),
    WhisperLanguageOption(code: 'de', badge: 'DE', nativeLabel: 'Deutsch'),
    WhisperLanguageOption(code: 'ru', badge: 'RU', nativeLabel: 'Русский'),
  ];

  static final RegExp _nonSpeechBracketPattern = RegExp(
    r'(\[(?:blank_audio|music|applause|laughter|silence|noise|inaudible|speaking[^\]]*|sound[^\]]*)\])'
    r'|(\((?:music|applause|laughter|silence|noise|inaudible|speaking[^\)]*)\))'
    r'|[♪♫]+',
    caseSensitive: false,
  );

  /// Strips non-speech Whisper artifacts (`[BLANK_AUDIO]`, `(music)`, `♪`) so
  /// only genuine spoken words are displayed in the live subtitle overlay.
  static String cleanRecognizedSpeech(String raw) {
    if (raw.isEmpty) return '';
    final stripped = raw
        .replaceAll(_nonSpeechBracketPattern, ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (stripped.isEmpty) return '';
    // Ignore pure punctuation / ellipsis hallucinations on background hum.
    if (RegExp(r'^[.\-_,!?;:…~·]+$').hasMatch(stripped)) {
      return '';
    }
    return stripped;
  }

  final WhisperModelManager modelManager;
  final WhisperAudioSampler audioSampler;
  final WhisperEngine engine;
  final WhisperSamplerFn? samplerOverride;
  final WhisperTranscribeFn? transcribeOverride;
  final Duration loopInterval;
  Duration? Function()? playbackOffsetProvider;

  WhisperController({
    WhisperModelManager? modelManager,
    WhisperAudioSampler? audioSampler,
    WhisperEngine? engine,
    this.samplerOverride,
    this.transcribeOverride,
    this.playbackOffsetProvider,
    this.loopInterval = const Duration(milliseconds: 500),
  }) : modelManager = modelManager ?? WhisperModelManager(),
       audioSampler = audioSampler ?? WhisperAudioSampler(),
       engine = engine ?? WhisperEngine();

  bool _isEnabled = false;
  bool _suspendedForBackground = false;
  bool _isDownloadingModel = false;
  double _downloadProgress = 0.0;
  bool _isTranscribing = false;
  bool _modelDownloaded = false;
  String _language = 'auto';
  bool _translateToEnglish = false;
  String _modelId = 'tiny';
  String _serverUrl = '';
  String _currentCaption = '';
  String _detectedLanguage = '';
  bool _hasError = false;

  String _streamUrl = '';
  Map<String, String> _headers = const {};
  int _sessionGeneration = 0;
  bool _disposed = false;
  Timer? _delayTimer;
  Completer<void>? _delayCompleter;

  void _cancelPendingDelay() {
    _delayTimer?.cancel();
    _delayTimer = null;
    final c = _delayCompleter;
    _delayCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  Future<void> _cancellableDelay(Duration duration) {
    _cancelPendingDelay();
    if (_disposed || !_isEnabled) return Future<void>.value();
    final completer = Completer<void>();
    _delayCompleter = completer;
    _delayTimer = Timer(duration, () {
      _delayTimer = null;
      if (identical(_delayCompleter, completer) && !completer.isCompleted) {
        _delayCompleter = null;
        completer.complete();
      }
    });
    return completer.future;
  }

  bool get isEnabled => _isEnabled;
  bool get isDownloadingModel => _isDownloadingModel;
  double get downloadProgress => _downloadProgress;
  bool get isTranscribing => _isTranscribing;
  bool get isModelDownloaded => _modelDownloaded;
  String get language => _language;
  bool get translateToEnglish => _translateToEnglish;
  String get modelId => _modelId;
  String get serverUrl => _serverUrl;
  String get currentCaption => _currentCaption;
  String get detectedLanguage => _detectedLanguage;
  bool get hasError => _hasError;

  String get activeLanguageBadge {
    final match = supportedLanguages
        .where((opt) => opt.code == _language)
        .firstOrNull;
    final base = match?.badge ?? _language.toUpperCase();
    final withDetected = (_language == 'auto' && _detectedLanguage.isNotEmpty)
        ? '$base·${_detectedLanguage.toUpperCase()}'
        : base;
    if (_translateToEnglish && _language != 'en') {
      return '$withDetected→EN';
    }
    return withDetected;
  }

  Future<void> loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedLang = prefs.getString(_prefLangKey);
      if (savedLang != null &&
          supportedLanguages.any((o) => o.code == savedLang)) {
        _language = savedLang;
      }
      _translateToEnglish = prefs.getBool(_prefTranslateKey) ?? false;
      final savedModel = prefs.getString(_prefModelKey);
      if (savedModel != null &&
          WhisperModelManager.models.any((m) => m.id == savedModel)) {
        _modelId = savedModel;
      }
      _serverUrl = prefs.getString(_prefServerKey) ?? '';
      _modelDownloaded = await modelManager.isModelDownloaded(_modelId);
      _notifySafely();
    } catch (_) {}
  }

  Future<void> toggle({
    required String streamUrl,
    Map<String, String> headers = const {},
  }) async {
    if (_isEnabled) {
      await stop();
    } else {
      await start(streamUrl: streamUrl, headers: headers);
    }
  }

  Future<void> start({
    required String streamUrl,
    Map<String, String> headers = const {},
  }) async {
    _cancelPendingDelay();
    _suspendedForBackground = false;
    _streamUrl = streamUrl;
    _headers = Map<String, String>.from(headers);
    _isEnabled = true;
    _hasError = false;
    _currentCaption = '';
    _detectedLanguage = '';
    audioSampler.resetSession();
    final gen = ++_sessionGeneration;
    _notifySafely();

    unawaited(_runSessionLoop(gen));
  }

  Future<void> stop() async {
    ++_sessionGeneration;
    _suspendedForBackground = false;
    _isEnabled = false;
    _cancelPendingDelay();
    _isDownloadingModel = false;
    _isTranscribing = false;
    _currentCaption = '';
    _detectedLanguage = '';
    _hasError = false;
    _notifySafely();
  }

  void pauseForBackground() {
    if (!_isEnabled || _suspendedForBackground) return;
    _suspendedForBackground = true;
    ++_sessionGeneration;
    _cancelPendingDelay();
    _isTranscribing = false;
    _notifySafely();
  }

  void resumeAfterBackground() {
    if (!_isEnabled || !_suspendedForBackground) return;
    _suspendedForBackground = false;
    _hasError = false;
    final gen = ++_sessionGeneration;
    _notifySafely();
    unawaited(_runSessionLoop(gen));
  }

  void updateStream({
    required String streamUrl,
    Map<String, String> headers = const {},
  }) {
    if (_streamUrl == streamUrl) return;
    _streamUrl = streamUrl;
    _headers = Map<String, String>.from(headers);
    audioSampler.resetSession();
    if (_isEnabled && !_suspendedForBackground) {
      _cancelPendingDelay();
      _currentCaption = '';
      _detectedLanguage = '';
      _hasError = false;
      final gen = ++_sessionGeneration;
      _notifySafely();
      unawaited(_runSessionLoop(gen));
    }
  }

  Future<void> setLanguage(String newLanguage) async {
    if (!supportedLanguages.any((o) => o.code == newLanguage)) return;
    if (_language == newLanguage) return;
    _language = newLanguage;
    _detectedLanguage = '';
    _hasError = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefLangKey, newLanguage);
    } catch (_) {}

    if (_isEnabled && !_suspendedForBackground) {
      _cancelPendingDelay();
      _currentCaption = '';
      final gen = ++_sessionGeneration;
      _notifySafely();
      unawaited(_runSessionLoop(gen));
    } else {
      _notifySafely();
    }
  }

  Future<void> setTranslateToEnglish(bool value) async {
    if (_translateToEnglish == value) return;
    _translateToEnglish = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefTranslateKey, value);
    } catch (_) {}

    if (_isEnabled && !_suspendedForBackground) {
      _cancelPendingDelay();
      _currentCaption = '';
      final gen = ++_sessionGeneration;
      _notifySafely();
      unawaited(_runSessionLoop(gen));
    } else {
      _notifySafely();
    }
  }

  Future<void> setModelId(String newModelId) async {
    if (!WhisperModelManager.models.any((m) => m.id == newModelId)) return;
    if (_modelId == newModelId) return;
    _modelId = newModelId;
    _modelDownloaded = await modelManager.isModelDownloaded(newModelId);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefModelKey, newModelId);
    } catch (_) {}

    if (_isEnabled && !_suspendedForBackground) {
      _cancelPendingDelay();
      _currentCaption = '';
      final gen = ++_sessionGeneration;
      _notifySafely();
      unawaited(_runSessionLoop(gen));
    } else {
      _notifySafely();
    }
  }

  Future<void> setServerUrl(String url) async {
    final trimmed = url.trim();
    if (_serverUrl == trimmed) return;
    _serverUrl = trimmed;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefServerKey, trimmed);
    } catch (_) {}
    _notifySafely();
  }

  Future<bool> downloadSelectedModel() async {
    if (_isDownloadingModel) return false;
    _isDownloadingModel = true;
    _downloadProgress = 0.0;
    _hasError = false;
    _notifySafely();
    try {
      await modelManager.ensureModelDownloaded(
        _modelId,
        onProgress: (p) {
          _downloadProgress = p;
          _notifySafely();
        },
        isCancelled: () => _disposed,
      );
      _modelDownloaded = true;
      _isDownloadingModel = false;
      _notifySafely();
      return true;
    } catch (_) {
      _isDownloadingModel = false;
      _hasError = true;
      _notifySafely();
      return false;
    }
  }

  Future<String?> _prepareValidatedModelPath(
    int gen, {
    bool forceRedownload = false,
  }) async {
    final targetModel = _modelId;
    if (forceRedownload) {
      await engine.resetLoadedModel();
      await modelManager.invalidateModel(targetModel);
      _modelDownloaded = false;
    }
    final alreadyReady =
        !forceRedownload && await modelManager.isModelDownloaded(targetModel);
    if (gen != _sessionGeneration || !_isEnabled || _disposed) return null;
    if (!alreadyReady) {
      _isDownloadingModel = true;
      _downloadProgress = 0.0;
      _notifySafely();
    }
    try {
      final path = await modelManager.ensureModelDownloaded(
        targetModel,
        onProgress: (p) {
          if (gen == _sessionGeneration && !_disposed) {
            _downloadProgress = p;
            _notifySafely();
          }
        },
        isCancelled: () =>
            _disposed || !_isEnabled || gen != _sessionGeneration,
      );
      _modelDownloaded = true;
      if (gen == _sessionGeneration && !_disposed) {
        _isDownloadingModel = false;
        _notifySafely();
      }
      return path;
    } catch (_) {
      if (gen == _sessionGeneration && !_disposed) {
        _isDownloadingModel = false;
        _hasError = true;
        _notifySafely();
      }
      return null;
    }
  }

  Future<void> _runSessionLoop(int gen) async {
    String? modelPath;
    final usesLocalModel =
        transcribeOverride == null && _serverUrl.trim().isEmpty;
    if (usesLocalModel) {
      modelPath = await _prepareValidatedModelPath(gen);
      if (modelPath == null ||
          gen != _sessionGeneration ||
          !_isEnabled ||
          _disposed) {
        return;
      }
      // Pre-warm native whisper.cpp model context immediately on launch; if a
      // cached file is corrupt on disk, self-heal once by re-downloading.
      if (WhisperEngine.isNativeLibraryAvailable) {
        final loaded = await engine.loadModel(modelPath);
        if (gen != _sessionGeneration || !_isEnabled || _disposed) return;
        if (!loaded) {
          modelPath = await _prepareValidatedModelPath(
            gen,
            forceRedownload: true,
          );
          if (modelPath == null ||
              gen != _sessionGeneration ||
              !_isEnabled ||
              _disposed) {
            return;
          }
        }
      }
    }

    var consecutiveFailures = 0;
    while (!_disposed &&
        _isEnabled &&
        !_suspendedForBackground &&
        gen == _sessionGeneration) {
      if (_streamUrl.trim().isEmpty) {
        await _cancellableDelay(const Duration(seconds: 1));
        continue;
      }

      _isTranscribing = true;
      _notifySafely();

      try {
        final offset = playbackOffsetProvider?.call();
        final samples = samplerOverride != null
            ? await samplerOverride!(_streamUrl, _headers)
            : await audioSampler.sampleStreamWindow(
                _streamUrl,
                headers: _headers,
                startOffset: offset,
              );
        if (_disposed || !_isEnabled || gen != _sessionGeneration) return;

        if (samples.isEmpty) {
          consecutiveFailures++;
          if (consecutiveFailures >= 3) {
            _hasError = true;
          }
          _isTranscribing = false;
          _notifySafely();
          await _cancellableDelay(const Duration(seconds: 2));
          continue;
        }

        // Audio capture succeeded; if this window is pure silence and no test
        // override is injected, skip wasted CPU inference cleanly.
        if (transcribeOverride == null &&
            !WhisperAudioSampler.hasAudibleSpeechEnergy(samples)) {
          consecutiveFailures = 0;
          _hasError = false;
          _isTranscribing = false;
          _notifySafely();
          await _cancellableDelay(loopInterval);
          continue;
        }

        final activeLang = _language;
        final activeTranslate = _translateToEnglish;
        final activeModel = _modelId;
        final activeServer = _serverUrl;

        final res = transcribeOverride != null
            ? await transcribeOverride!(
                samples: samples,
                language: activeLang,
                translateToEnglish: activeTranslate,
                modelId: activeModel,
                serverUrl: activeServer,
              )
            : await engine.transcribe(
                samples: samples,
                language: activeLang,
                translateToEnglish: activeTranslate,
                modelPath: modelPath,
                serverUrl: activeServer,
              );

        if (_disposed || !_isEnabled || gen != _sessionGeneration) return;
        _isTranscribing = false;

        if (res == null) {
          consecutiveFailures++;
          if (consecutiveFailures >= 2) {
            _hasError = true;
          }
        } else {
          consecutiveFailures = 0;
          _hasError = false;
          if (res.detectedLanguage.isNotEmpty) {
            _detectedLanguage = res.detectedLanguage;
          }
          final cleaned = cleanRecognizedSpeech(res.text);
          if (cleaned.isNotEmpty) {
            _currentCaption = cleaned;
          }
        }
        _notifySafely();
      } catch (_) {
        if (_disposed || !_isEnabled || gen != _sessionGeneration) return;
        _isTranscribing = false;
        consecutiveFailures++;
        if (consecutiveFailures >= 2) {
          _hasError = true;
        }
        _notifySafely();
      }

      if (_disposed || !_isEnabled || gen != _sessionGeneration) return;
      await _cancellableDelay(loopInterval);
    }
  }

  void _notifySafely() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ++_sessionGeneration;
    _isEnabled = false;
    _cancelPendingDelay();
    unawaited(engine.dispose());
    super.dispose();
  }
}
