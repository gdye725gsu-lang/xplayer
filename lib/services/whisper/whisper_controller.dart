import 'dart:async';
import 'dart:math' as math;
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

/// Real-time snapshot of the active player's media clock and buffer state used
/// to synchronize audio extraction windows and subtitle cue presentation.
class WhisperPlaybackSyncSnapshot {
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final bool isPlaying;
  final bool isBuffering;

  const WhisperPlaybackSyncSnapshot({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.isPlaying = true,
    this.isBuffering = false,
  });

  bool get isSeekableVod =>
      duration > Duration.zero && position > Duration.zero;
}

class _ScheduledSubtitleCue {
  final Duration? mediaStart;
  final Duration? mediaEnd;
  final DateTime? wallShowAt;
  final Duration holdDuration;
  final String text;

  const _ScheduledSubtitleCue({
    this.mediaStart,
    this.mediaEnd,
    this.wallShowAt,
    required this.holdDuration,
    required this.text,
  });
}

class _CapturedAudioWindow {
  final Float32List samples;
  final Duration? mediaStartOffset;
  final Duration liveBufferDelay;
  final int prependedOverlapMs;
  final Duration captureElapsed;

  const _CapturedAudioWindow({
    required this.samples,
    required this.mediaStartOffset,
    required this.liveBufferDelay,
    required this.prependedOverlapMs,
    required this.captureElapsed,
  });
}

typedef WhisperSamplerFn =
    Future<Float32List> Function(String streamUrl, Map<String, String> headers);

typedef WhisperTranscribeFn =
    Future<WhisperTranscriptionResult?> Function({
      required Float32List samples,
      required String language,
      required bool translateToEnglish,
      required String modelId,
      required String serverUrl,
    });

/// Manages live `ggml-org/whisper.cpp` voice-to-text state, GGML model readiness,
/// continuous pipelined audio capture with boundary overlap, audio-synchronized
/// subtitle cue presentation, background suspension, and instant language switching.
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

  static final RegExp _wordEdgePunct = RegExp(
    r'''^[\s.,!?;:'"“”‘’()\[\]{}…—–\-·、，。！？；：]+|[\s.,!?;:'"“”‘’()\[\]{}…—–\-·、，。！？；：]+$''',
  );

  static final RegExp _leadingPunct = RegExp(
    r'''^[\s.,!?;:'"“”‘’()\[\]{}…—–\-·、，。！？；：]+''',
  );

  static final RegExp _cjkOrAlphaNum = RegExp(r'[\p{L}\p{N}]', unicode: true);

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
    if (RegExp(r'^[.\-_,!?;:…~·、，。！？；：]+$').hasMatch(stripped)) {
      return '';
    }
    return stripped;
  }

  /// Removes repeated prefix words or CJK characters from [current] when
  /// overlapping audio windows re-decode the tail of [previous].
  static String deduplicateOverlap(String previous, String current) {
    final cleanCur = cleanRecognizedSpeech(current);
    if (cleanCur.isEmpty) return '';
    final cleanPrev = cleanRecognizedSpeech(previous);
    if (cleanPrev.isEmpty) return cleanCur;

    String normChars(String s) {
      final sb = StringBuffer();
      for (final rune in s.runes) {
        final ch = String.fromCharCode(rune);
        if (_cjkOrAlphaNum.hasMatch(ch)) {
          sb.write(ch.toLowerCase());
        }
      }
      return sb.toString();
    }

    final prevNorm = normChars(cleanPrev);
    final curNorm = normChars(cleanCur);
    if (prevNorm.isEmpty || curNorm.isEmpty) return cleanCur;
    if (prevNorm == curNorm) return '';
    if (curNorm.length >= 4 && prevNorm.endsWith(curNorm)) {
      return '';
    }

    // 1. Word-level suffix-prefix deduplication for space-delimited scripts.
    if (cleanPrev.contains(' ') && cleanCur.contains(' ')) {
      final prevWords = cleanPrev.split(RegExp(r'\s+'));
      final curWords = cleanCur.split(RegExp(r'\s+'));
      final prevNormWords = prevWords
          .map((w) => w.replaceAll(_wordEdgePunct, '').toLowerCase())
          .toList();
      final curNormWords = curWords
          .map((w) => w.replaceAll(_wordEdgePunct, '').toLowerCase())
          .toList();

      final maxK = math.min(
        10,
        math.min(prevNormWords.length, curNormWords.length),
      );
      for (var k = maxK; k >= 1; k--) {
        if (k == 1 && curNormWords[0].length < 4) continue;
        var matches = true;
        for (var i = 0; i < k; i++) {
          final pw = prevNormWords[prevNormWords.length - k + i];
          final cw = curNormWords[i];
          if (pw.isEmpty || pw != cw) {
            matches = false;
            break;
          }
        }
        if (matches) {
          if (k >= curWords.length) return '';
          return curWords
              .sublist(k)
              .join(' ')
              .replaceFirst(_leadingPunct, '')
              .trim();
        }
      }
    }

    // 2. Character-level suffix-prefix deduplication (for CJK / mixed text).
    final curRunes = cleanCur.runes.toList();
    final normIndexToRunePos = <int>[];
    final curNormChars = StringBuffer();
    for (var idx = 0; idx < curRunes.length; idx++) {
      final ch = String.fromCharCode(curRunes[idx]);
      if (_cjkOrAlphaNum.hasMatch(ch)) {
        curNormChars.write(ch.toLowerCase());
        normIndexToRunePos.add(idx);
      }
    }
    final curCompact = curNormChars.toString();
    final maxChars = math.min(20, math.min(prevNorm.length, curCompact.length));
    for (var k = maxChars; k >= 2; k--) {
      final suffix = prevNorm.substring(prevNorm.length - k);
      final prefix = curCompact.substring(0, k);
      if (suffix == prefix) {
        if (k >= normIndexToRunePos.length) return '';
        final cutRuneIdx = normIndexToRunePos[k];
        // Avoid cutting inside the middle of an ASCII word.
        if (cutRuneIdx > 0) {
          final prevCh = String.fromCharCode(curRunes[cutRuneIdx - 1]);
          final nextCh = String.fromCharCode(curRunes[cutRuneIdx]);
          final bothAsciiAlpha =
              RegExp(r'^[A-Za-z0-9]$').hasMatch(prevCh) &&
              RegExp(r'^[A-Za-z0-9]$').hasMatch(nextCh);
          if (bothAsciiAlpha) continue;
        }
        final remaining = String.fromCharCodes(
          curRunes.sublist(cutRuneIdx),
        ).replaceFirst(_leadingPunct, '').trim();
        return remaining;
      }
    }

    return cleanCur;
  }

  final WhisperModelManager modelManager;
  final WhisperAudioSampler audioSampler;
  final WhisperEngine engine;
  final WhisperSamplerFn? samplerOverride;
  final WhisperTranscribeFn? transcribeOverride;
  final Duration loopInterval;
  final Duration windowDuration;
  final Duration overlapDuration;
  final Duration captionHoldDuration;
  Duration? Function()? playbackOffsetProvider;
  WhisperPlaybackSyncSnapshot? Function()? playbackSyncProvider;

  WhisperController({
    WhisperModelManager? modelManager,
    WhisperAudioSampler? audioSampler,
    WhisperEngine? engine,
    this.samplerOverride,
    this.transcribeOverride,
    this.playbackOffsetProvider,
    this.playbackSyncProvider,
    this.loopInterval = const Duration(milliseconds: 500),
    this.windowDuration = const Duration(milliseconds: 3600),
    this.overlapDuration = const Duration(milliseconds: 600),
    this.captionHoldDuration = const Duration(milliseconds: 3600),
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

  // Audio-text synchronization & overlap state.
  String _lastCommittedTranscript = '';
  Float32List _liveOverlapTail = Float32List(0);
  Duration? _vodNextCursor;
  Duration? _lastObservedPosition;
  DateTime? _lastObservedPositionAt;
  final List<_ScheduledSubtitleCue> _pendingCues = <_ScheduledSubtitleCue>[];
  Timer? _cueTimer;
  Timer? _captionExpiryTimer;

  void _cancelPendingDelay() {
    _delayTimer?.cancel();
    _delayTimer = null;
    final c = _delayCompleter;
    _delayCompleter = null;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  void _clearSyncState({bool clearCaption = true}) {
    _cueTimer?.cancel();
    _cueTimer = null;
    _captionExpiryTimer?.cancel();
    _captionExpiryTimer = null;
    _pendingCues.clear();
    _lastCommittedTranscript = '';
    _liveOverlapTail = Float32List(0);
    _vodNextCursor = null;
    _lastObservedPosition = null;
    _lastObservedPositionAt = null;
    if (clearCaption) {
      _currentCaption = '';
    }
  }

  Future<void> _cancellableDelay(Duration duration) {
    _cancelPendingDelay();
    if (_disposed || !_isEnabled || duration <= Duration.zero) {
      return Future<void>.value();
    }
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

  WhisperPlaybackSyncSnapshot? _readSyncSnapshot() {
    final snap = playbackSyncProvider?.call();
    if (snap != null) return snap;
    final legacyOffset = playbackOffsetProvider?.call();
    if (legacyOffset != null && legacyOffset > Duration.zero) {
      return WhisperPlaybackSyncSnapshot(
        position: legacyOffset,
        duration: legacyOffset + const Duration(hours: 1),
      );
    }
    return null;
  }

  /// Notifies the controller that playback was seeked or reset so pending
  /// future subtitle cues are flushed immediately.
  void notifyPlaybackDiscontinuity() {
    if (!_isEnabled || _disposed) return;
    _cueTimer?.cancel();
    _cueTimer = null;
    _captionExpiryTimer?.cancel();
    _captionExpiryTimer = null;
    _pendingCues.clear();
    _lastCommittedTranscript = '';
    _liveOverlapTail = Float32List(0);
    _vodNextCursor = null;
    _lastObservedPosition = null;
    _lastObservedPositionAt = null;
    if (_currentCaption.isNotEmpty) {
      _currentCaption = '';
      _notifySafely();
    }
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
    _clearSyncState();
    _suspendedForBackground = false;
    _streamUrl = streamUrl;
    _headers = Map<String, String>.from(headers);
    _isEnabled = true;
    _hasError = false;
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
    _clearSyncState();
    _isDownloadingModel = false;
    _isTranscribing = false;
    _detectedLanguage = '';
    _hasError = false;
    _notifySafely();
  }

  void pauseForBackground() {
    if (!_isEnabled || _suspendedForBackground) return;
    _suspendedForBackground = true;
    ++_sessionGeneration;
    _cancelPendingDelay();
    _cueTimer?.cancel();
    _cueTimer = null;
    _captionExpiryTimer?.cancel();
    _captionExpiryTimer = null;
    _isTranscribing = false;
    _notifySafely();
  }

  void resumeAfterBackground() {
    if (!_isEnabled || !_suspendedForBackground) return;
    _suspendedForBackground = false;
    _hasError = false;
    _clearSyncState(clearCaption: false);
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
    _clearSyncState();
    if (_isEnabled && !_suspendedForBackground) {
      _cancelPendingDelay();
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
      _clearSyncState();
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
      _clearSyncState();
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
      _clearSyncState();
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

  Duration? _interpolatedPlaybackPosition() {
    final snap = _readSyncSnapshot();
    if (snap == null || !snap.isSeekableVod) return null;
    final now = DateTime.now();
    if (_lastObservedPosition != snap.position) {
      _lastObservedPosition = snap.position;
      _lastObservedPositionAt = now;
      return snap.position;
    }
    if (!snap.isPlaying ||
        snap.isBuffering ||
        _lastObservedPositionAt == null) {
      return snap.position;
    }
    final extra = now.difference(_lastObservedPositionAt!);
    final clampedExtra = extra > const Duration(milliseconds: 650)
        ? const Duration(milliseconds: 650)
        : extra;
    return snap.position + clampedExtra;
  }

  /// Checks whether the user seeked on a VOD stream since the previous cycle,
  /// flushing outdated cues and re-anchoring the contiguous extraction cursor.
  void _checkForSeekDiscontinuity(WhisperPlaybackSyncSnapshot? snap) {
    if (snap == null || !snap.isSeekableVod || _vodNextCursor == null) return;
    final driftMs = (snap.position - _vodNextCursor!).inMilliseconds;
    // If playback jumped backward beyond overlap or jumped far ahead (> 4.5s),
    // treat as a seek/discontinuity and immediately resync.
    if (driftMs < -2200 || driftMs > 4500) {
      _cueTimer?.cancel();
      _cueTimer = null;
      _pendingCues.clear();
      _lastCommittedTranscript = '';
      _vodNextCursor = snap.position;
      if (_currentCaption.isNotEmpty) {
        _currentCaption = '';
        _notifySafely();
      }
    }
  }

  /// Computes the next contiguous media start offset for seekable streams so
  /// consecutive windows overlap by [overlapDuration] without leaving gaps or
  /// lagging behind real-time playback.
  Duration? _nextExtractionStartOffset(WhisperPlaybackSyncSnapshot? snap) {
    if (snap == null || !snap.isSeekableVod) {
      _vodNextCursor = null;
      return null;
    }
    _checkForSeekDiscontinuity(snap);
    final stride = windowDuration > overlapDuration
        ? windowDuration - overlapDuration
        : windowDuration;

    if (_vodNextCursor == null) {
      final start = snap.position;
      _vodNextCursor = start + stride;
      return start;
    }

    var start = _vodNextCursor!;
    // If inference fell behind actual playhead by > 900ms, pull cursor forward
    // (preserving overlap before playhead) so subtitles never stay permanently delayed.
    final minAllowed = snap.position > overlapDuration
        ? snap.position - overlapDuration
        : Duration.zero;
    if (start + const Duration(milliseconds: 900) < minAllowed) {
      start = minAllowed;
    }
    if (snap.duration > Duration.zero && start >= snap.duration) {
      start = snap.position;
    }
    _vodNextCursor = start + stride;
    return start;
  }

  Future<_CapturedAudioWindow> _captureNextWindow() async {
    final watch = Stopwatch()..start();
    final snap = _readSyncSnapshot();
    final startOffset = _nextExtractionStartOffset(snap);
    final liveBuffer = (snap != null && !snap.isSeekableVod)
        ? snap.buffered
        : Duration.zero;

    if (samplerOverride != null) {
      final raw = await samplerOverride!(_streamUrl, _headers);
      watch.stop();
      return _CapturedAudioWindow(
        samples: raw,
        mediaStartOffset: startOffset,
        liveBufferDelay: liveBuffer,
        prependedOverlapMs: 0,
        captureElapsed: watch.elapsed,
      );
    }

    final raw = await audioSampler.sampleStreamWindow(
      _streamUrl,
      headers: _headers,
      duration: windowDuration,
      startOffset: startOffset,
      liveBufferDelay: liveBuffer,
    );
    watch.stop();

    if (raw.isEmpty) {
      return _CapturedAudioWindow(
        samples: raw,
        mediaStartOffset: startOffset,
        liveBufferDelay: liveBuffer,
        prependedOverlapMs: 0,
        captureElapsed: watch.elapsed,
      );
    }

    // For live streams (startOffset == null), stitch the tail overlap from the
    // previous window onto the front of this window so words spoken across
    // capture boundaries are never cut in half.
    if (startOffset == null) {
      final overlapSamples =
          ((overlapDuration.inMilliseconds *
                      WhisperAudioSampler.targetSampleRate) ~/
                  1000)
              .clamp(0, raw.length ~/ 2);
      final prevTail = _liveOverlapTail;
      if (overlapSamples > 0 && raw.length > overlapSamples) {
        _liveOverlapTail = Float32List.fromList(
          raw.sublist(raw.length - overlapSamples),
        );
      } else {
        _liveOverlapTail = Float32List(0);
      }

      if (prevTail.isNotEmpty) {
        final combined = Float32List(prevTail.length + raw.length);
        combined.setRange(0, prevTail.length, prevTail);
        combined.setRange(prevTail.length, combined.length, raw);
        final prependedMs =
            (prevTail.length * 1000) ~/ WhisperAudioSampler.targetSampleRate;
        return _CapturedAudioWindow(
          samples: combined,
          mediaStartOffset: null,
          liveBufferDelay: liveBuffer,
          prependedOverlapMs: prependedMs,
          captureElapsed: watch.elapsed,
        );
      }
    }

    return _CapturedAudioWindow(
      samples: raw,
      mediaStartOffset: startOffset,
      liveBufferDelay: liveBuffer,
      prependedOverlapMs: 0,
      captureElapsed: watch.elapsed,
    );
  }

  void _scheduleCaptionExpiry(Duration hold) {
    _captionExpiryTimer?.cancel();
    _captionExpiryTimer = null;
    // Only run an expiry timer when synchronized with a real playback clock or
    // multi-cue stream so static mock tests without timers remain deterministic.
    final hasClock =
        playbackSyncProvider != null || playbackOffsetProvider != null;
    if (!hasClock || hold <= Duration.zero || _disposed || !_isEnabled) return;
    _captionExpiryTimer = Timer(hold, () {
      _captionExpiryTimer = null;
      if (_disposed || !_isEnabled || _pendingCues.isNotEmpty) return;
      if (_currentCaption.isNotEmpty) {
        _currentCaption = '';
        _notifySafely();
      }
    });
  }

  void _presentCueNow(String text, {Duration? hold}) {
    if (_disposed || !_isEnabled || text.isEmpty) return;
    if (_currentCaption != text) {
      _currentCaption = text;
      _notifySafely();
    }
    _scheduleCaptionExpiry(hold ?? captionHoldDuration);
  }

  void _pumpScheduledCues(int gen) {
    _cueTimer?.cancel();
    _cueTimer = null;
    if (_disposed ||
        !_isEnabled ||
        _suspendedForBackground ||
        gen != _sessionGeneration ||
        _pendingCues.isEmpty) {
      return;
    }

    final snap = _readSyncSnapshot();
    if (snap != null && (!snap.isPlaying || snap.isBuffering)) {
      _cueTimer = Timer(
        const Duration(milliseconds: 150),
        () => _pumpScheduledCues(gen),
      );
      return;
    }

    final now = DateTime.now();
    final mediaPos = _interpolatedPlaybackPosition();
    _ScheduledSubtitleCue? readyCue;

    while (_pendingCues.isNotEmpty) {
      final head = _pendingCues.first;
      if (head.mediaStart != null && mediaPos != null) {
        if (mediaPos + const Duration(milliseconds: 80) >= head.mediaStart!) {
          readyCue = _pendingCues.removeAt(0);
          continue;
        }
        final waitMs = (head.mediaStart! - mediaPos).inMilliseconds.clamp(
          40,
          400,
        );
        if (readyCue != null) {
          _presentCueNow(readyCue.text, hold: readyCue.holdDuration);
        }
        _cueTimer = Timer(
          Duration(milliseconds: waitMs),
          () => _pumpScheduledCues(gen),
        );
        return;
      } else if (head.wallShowAt != null) {
        if (!now.isBefore(head.wallShowAt!)) {
          readyCue = _pendingCues.removeAt(0);
          continue;
        }
        final waitMs = head.wallShowAt!
            .difference(now)
            .inMilliseconds
            .clamp(40, 400);
        if (readyCue != null) {
          _presentCueNow(readyCue.text, hold: readyCue.holdDuration);
        }
        _cueTimer = Timer(
          Duration(milliseconds: waitMs),
          () => _pumpScheduledCues(gen),
        );
        return;
      } else {
        readyCue = _pendingCues.removeAt(0);
      }
    }

    if (readyCue != null) {
      _presentCueNow(readyCue.text, hold: readyCue.holdDuration);
    }
  }

  void _commitTranscriptionResult(
    int gen,
    _CapturedAudioWindow window,
    WhisperTranscriptionResult res,
    Duration inferenceElapsed,
  ) {
    if (res.detectedLanguage.isNotEmpty) {
      _detectedLanguage = res.detectedLanguage;
    }

    final rawSegments = res.segments;
    if (rawSegments.isEmpty) {
      final deduped = deduplicateOverlap(_lastCommittedTranscript, res.text);
      if (deduped.isNotEmpty) {
        _lastCommittedTranscript = cleanRecognizedSpeech(res.text);
        final mediaStart = window.mediaStartOffset;
        final mediaPos = _interpolatedPlaybackPosition();
        if (mediaStart != null &&
            mediaPos != null &&
            mediaStart > mediaPos + const Duration(milliseconds: 140)) {
          _pendingCues.add(
            _ScheduledSubtitleCue(
              mediaStart: mediaStart,
              mediaEnd: mediaStart + windowDuration,
              holdDuration: captionHoldDuration,
              text: deduped,
            ),
          );
          _pumpScheduledCues(gen);
        } else {
          _presentCueNow(deduped);
        }
      }
      return;
    }

    // Multi-segment timestamped cues: filter already-covered prepended overlap,
    // deduplicate boundary words, and align each cue to either exact VOD media
    // timestamps or live buffer playout timing.
    final now = DateTime.now();
    final totalProcessingMs =
        (window.captureElapsed + inferenceElapsed).inMilliseconds;
    final liveLeadRemainingMs = math.max(
      0,
      window.liveBufferDelay.inMilliseconds - totalProcessingMs,
    );

    var enqueuedAny = false;
    for (final seg in rawSegments) {
      // If this segment lies entirely inside the prepended live overlap that
      // was already transcribed in the previous cycle, skip it.
      if (window.prependedOverlapMs > 0 &&
          seg.endMs <= window.prependedOverlapMs - 80 &&
          _lastCommittedTranscript.isNotEmpty) {
        continue;
      }
      final cleaned = cleanRecognizedSpeech(seg.text);
      if (cleaned.isEmpty) continue;
      final deduped = deduplicateOverlap(_lastCommittedTranscript, cleaned);
      if (deduped.isEmpty) continue;
      _lastCommittedTranscript = cleaned;

      final adjustedStartMs = math.max(
        0,
        seg.startMs - window.prependedOverlapMs,
      );
      final adjustedEndMs = math.max(
        adjustedStartMs,
        seg.endMs - window.prependedOverlapMs,
      );
      final segDurationMs = math.max(900, adjustedEndMs - adjustedStartMs);
      final hold = Duration(
        milliseconds: math.max(
          captionHoldDuration.inMilliseconds,
          segDurationMs + 1600,
        ),
      );

      if (window.mediaStartOffset != null) {
        final cueStart =
            window.mediaStartOffset! + Duration(milliseconds: adjustedStartMs);
        final cueEnd =
            window.mediaStartOffset! + Duration(milliseconds: adjustedEndMs);
        // Drop cues that are stale by more than 2.8s if a newer segment follows.
        final curMediaPos = _interpolatedPlaybackPosition();
        if (curMediaPos != null &&
            cueEnd + const Duration(milliseconds: 2800) < curMediaPos &&
            seg != rawSegments.last) {
          continue;
        }
        _pendingCues.add(
          _ScheduledSubtitleCue(
            mediaStart: cueStart,
            mediaEnd: cueEnd,
            holdDuration: hold,
            text: deduped,
          ),
        );
        enqueuedAny = true;
      } else {
        // Live stream: pace relative to remaining playout buffer lead and
        // segment offset inside the captured window.
        final relativeShowMs = (liveLeadRemainingMs + adjustedStartMs).clamp(
          0,
          4500,
        );
        _pendingCues.add(
          _ScheduledSubtitleCue(
            wallShowAt: now.add(Duration(milliseconds: relativeShowMs)),
            holdDuration: hold,
            text: deduped,
          ),
        );
        enqueuedAny = true;
      }
    }

    if (enqueuedAny) {
      _pumpScheduledCues(gen);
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
    Future<_CapturedAudioWindow>? pipelinedNextCapture;

    while (!_disposed &&
        _isEnabled &&
        !_suspendedForBackground &&
        gen == _sessionGeneration) {
      if (_streamUrl.trim().isEmpty) {
        pipelinedNextCapture = null;
        await _cancellableDelay(const Duration(seconds: 1));
        continue;
      }

      // Pause audio extraction while video playback is explicitly paused or
      // stalled in buffering so subtitles never drift ahead of frozen video.
      final preSnap = _readSyncSnapshot();
      if (preSnap != null && (!preSnap.isPlaying || preSnap.isBuffering)) {
        pipelinedNextCapture = null;
        if (_isTranscribing) {
          _isTranscribing = false;
          _notifySafely();
        }
        await _cancellableDelay(const Duration(milliseconds: 250));
        continue;
      }

      // On VOD streams, don't extract more than 4.2s ahead of the playhead.
      if (preSnap != null && preSnap.isSeekableVod && _vodNextCursor != null) {
        _checkForSeekDiscontinuity(preSnap);
        if (_vodNextCursor != null &&
            _vodNextCursor! >
                preSnap.position + const Duration(milliseconds: 4200)) {
          pipelinedNextCapture = null;
          await _cancellableDelay(const Duration(milliseconds: 200));
          continue;
        }
      }

      _isTranscribing = true;
      _notifySafely();

      try {
        final currentWindow = pipelinedNextCapture != null
            ? await pipelinedNextCapture
            : await _captureNextWindow();
        pipelinedNextCapture = null;

        if (_disposed || !_isEnabled || gen != _sessionGeneration) return;

        if (currentWindow.samples.isEmpty) {
          consecutiveFailures++;
          if (consecutiveFailures >= 3) {
            _hasError = true;
          }
          _isTranscribing = false;
          _notifySafely();
          await _cancellableDelay(const Duration(milliseconds: 1200));
          continue;
        }

        // Audio capture succeeded; if this window is pure silence and no test
        // override is injected, skip wasted CPU inference cleanly and expire
        // stale captions after hold window.
        if (transcribeOverride == null &&
            !WhisperAudioSampler.hasAudibleSpeechEnergy(
              currentWindow.samples,
            )) {
          consecutiveFailures = 0;
          _hasError = false;
          _isTranscribing = false;
          if (_pendingCues.isEmpty && _currentCaption.isNotEmpty) {
            _scheduleCaptionExpiry(const Duration(milliseconds: 1400));
          }
          _notifySafely();
          if (samplerOverride != null) {
            await _cancellableDelay(loopInterval);
          }
          continue;
        }

        // Pipeline the next real-stream audio capture concurrently while
        // whisper.cpp runs inference on the background Isolate so 0 ms of live
        // speech is missed between windows.
        final canPipeline =
            samplerOverride == null &&
            !_disposed &&
            _isEnabled &&
            !_suspendedForBackground &&
            gen == _sessionGeneration;
        if (canPipeline) {
          final midSnap = _readSyncSnapshot();
          final tooFarAhead =
              midSnap != null &&
              midSnap.isSeekableVod &&
              _vodNextCursor != null &&
              _vodNextCursor! >
                  midSnap.position + const Duration(milliseconds: 4200);
          if (!tooFarAhead &&
              (midSnap == null ||
                  (midSnap.isPlaying && !midSnap.isBuffering))) {
            pipelinedNextCapture = _captureNextWindow();
          }
        }

        final activeLang = _language;
        final activeTranslate = _translateToEnglish;
        final activeModel = _modelId;
        final activeServer = _serverUrl;

        final inferWatch = Stopwatch()..start();
        final res = transcribeOverride != null
            ? await transcribeOverride!(
                samples: currentWindow.samples,
                language: activeLang,
                translateToEnglish: activeTranslate,
                modelId: activeModel,
                serverUrl: activeServer,
              )
            : await engine.transcribe(
                samples: currentWindow.samples,
                language: activeLang,
                translateToEnglish: activeTranslate,
                modelPath: modelPath,
                serverUrl: activeServer,
              );
        inferWatch.stop();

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
          _commitTranscriptionResult(
            gen,
            currentWindow,
            res,
            inferWatch.elapsed,
          );
        }
        _notifySafely();
      } catch (_) {
        pipelinedNextCapture = null;
        if (_disposed || !_isEnabled || gen != _sessionGeneration) return;
        _isTranscribing = false;
        consecutiveFailures++;
        if (consecutiveFailures >= 2) {
          _hasError = true;
        }
        _notifySafely();
      }

      if (_disposed || !_isEnabled || gen != _sessionGeneration) return;
      // When real stream capture is pipelined, immediately process the next
      // window without inserting artificial dead-air gaps; keep loopInterval
      // when a synthetic test samplerOverride is used or no pipeline is active.
      if (samplerOverride != null || pipelinedNextCapture == null) {
        await _cancellableDelay(
          samplerOverride != null
              ? loopInterval
              : const Duration(milliseconds: 60),
        );
      }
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
    _clearSyncState();
    unawaited(engine.dispose());
    super.dispose();
  }
}
