import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:xplayer/services/whisper/whisper_audio_sampler.dart';

typedef _VersionNative = Pointer<Uint8> Function();
typedef _VersionDart = Pointer<Uint8> Function();

typedef _InitNative = Pointer<Void> Function(Pointer<Uint8> modelPath);
typedef _InitDart = Pointer<Void> Function(Pointer<Uint8> modelPath);

typedef _FreeNative = Void Function(Pointer<Void> ctx);
typedef _FreeDart = void Function(Pointer<Void> ctx);

typedef _TranscribeNative =
    Pointer<Uint8> Function(
      Pointer<Void> ctx,
      Pointer<Float> samples,
      Int32 nSamples,
      Pointer<Uint8> language,
      Int32 translate,
      Int32 nThreads,
    );
typedef _TranscribeDart =
    Pointer<Uint8> Function(
      Pointer<Void> ctx,
      Pointer<Float> samples,
      int nSamples,
      Pointer<Uint8> language,
      int translate,
      int nThreads,
    );

typedef _DetectedLangNative = Pointer<Uint8> Function(Pointer<Void> ctx);
typedef _DetectedLangDart = Pointer<Uint8> Function(Pointer<Void> ctx);

typedef _FreeTextNative = Void Function(Pointer<Uint8> text);
typedef _FreeTextDart = void Function(Pointer<Uint8> text);

typedef _AllocNative = Pointer<Void> Function(Int32 byteSize);
typedef _AllocDart = Pointer<Void> Function(int byteSize);

typedef _FreeMemNative = Void Function(Pointer<Void> ptr);
typedef _FreeMemDart = void Function(Pointer<Void> ptr);

class WhisperTimedSegment {
  final int startMs;
  final int endMs;
  final String text;

  const WhisperTimedSegment({
    required this.startMs,
    required this.endMs,
    required this.text,
  });
}

class WhisperTranscriptionResult {
  final String text;
  final String detectedLanguage;
  final List<WhisperTimedSegment> segments;

  const WhisperTranscriptionResult({
    required this.text,
    this.detectedLanguage = '',
    this.segments = const [],
  });
}

List<WhisperTimedSegment> parseWhisperTimedSegments(String raw) {
  if (raw.trim().isEmpty) return const [];
  final out = <WhisperTimedSegment>[];
  for (final line in const LineSplitter().convert(raw)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final firstTab = trimmed.indexOf('\t');
    if (firstTab <= 0) continue;
    final secondTab = trimmed.indexOf('\t', firstTab + 1);
    if (secondTab <= firstTab) continue;
    final startMs = int.tryParse(trimmed.substring(0, firstTab));
    final endMs = int.tryParse(trimmed.substring(firstTab + 1, secondTab));
    final text = trimmed.substring(secondTab + 1).trim();
    if (startMs == null || endMs == null || text.isEmpty) continue;
    out.add(
      WhisperTimedSegment(
        startMs: startMs < 0 ? 0 : startMs,
        endMs: endMs < startMs ? startMs : endMs,
        text: text,
      ),
    );
  }
  return out;
}

DynamicLibrary? _openWhisperDynamicLibrary([String? explicitPath]) {
  String? exeDir;
  if (!Platform.isAndroid && !Platform.isIOS) {
    try {
      final resolved = Platform.resolvedExecutable;
      if (resolved.isNotEmpty) {
        exeDir = File(resolved).parent.path;
      }
    } catch (_) {}
  }

  final candidates = <String>[
    if (explicitPath != null && explicitPath.isNotEmpty) explicitPath,
    if (Platform.isWindows) ...[
      if (exeDir != null) '$exeDir\\xplayer_whisper.dll',
      'xplayer_whisper.dll',
    ] else if (Platform.isMacOS || Platform.isIOS) ...[
      if (exeDir != null)
        '$exeDir/../Frameworks/xplayer_whisper.framework/xplayer_whisper',
      'xplayer_whisper.framework/xplayer_whisper',
      if (exeDir != null) '$exeDir/../Frameworks/libxplayer_whisper.dylib',
      'libxplayer_whisper.dylib',
    ] else ...[
      if (exeDir != null) '$exeDir/lib/libxplayer_whisper.so',
      'libxplayer_whisper.so',
    ],
  ];

  for (final candidate in candidates) {
    try {
      final lib = DynamicLibrary.open(candidate);
      lib.lookup('xplayer_whisper_version');
      return lib;
    } catch (_) {}
  }

  try {
    final proc = DynamicLibrary.process();
    proc.lookup('xplayer_whisper_version');
    return proc;
  } catch (_) {
    return null;
  }
}

String _readNullTerminatedUtf8(Pointer<Uint8> ptr) {
  if (ptr == nullptr) return '';
  var len = 0;
  while (ptr[len] != 0) {
    len++;
    if (len > 1024 * 1024) break;
  }
  if (len == 0) return '';
  return utf8.decode(ptr.asTypedList(len), allowMalformed: true);
}

/// FFI bindings for `libxplayer_whisper` (`ggml-org/whisper.cpp`), executing
/// model loading and transcription on a serialized background Isolate, with
/// optional `whisper-cli` / `whisper-server` (`/inference`) fallback.
class WhisperEngine {
  static String? customLibraryPath;

  static DynamicLibrary? _tryOpenLibrary([String? explicitPath]) =>
      _openWhisperDynamicLibrary(explicitPath ?? customLibraryPath);

  static bool get isNativeLibraryAvailable => _tryOpenLibrary() != null;

  static String? get nativeVersion {
    final lib = _tryOpenLibrary();
    if (lib == null) return null;
    final fn = lib.lookupFunction<_VersionNative, _VersionDart>(
      'xplayer_whisper_version',
    );
    return _readNullTerminatedUtf8(fn());
  }

  Isolate? _isolate;
  SendPort? _commandPort;
  String? _loadedModelPath;
  bool _disposed = false;
  Future<void> _serialQueue = Future<void>.value();

  /// Serializes all native isolate commands so concurrent `transcribe`,
  /// `loadModel`, and `dispose` calls can never overlap or kill the isolate
  /// mid-C++ graph compute.
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serialQueue = _serialQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<bool> loadModel(String modelPath) {
    return _enqueue<bool>(() => _loadModelInternal(modelPath));
  }

  Future<bool> _loadModelInternal(String modelPath) async {
    if (_disposed) return false;
    if (_loadedModelPath == modelPath && _commandPort != null) {
      return true;
    }
    await _shutdownIsolateInternal();
    if (_disposed || !isNativeLibraryAvailable) {
      return false;
    }

    final readyPort = ReceivePort();
    try {
      _isolate = await Isolate.spawn<List<Object?>>(
        _whisperWorkerMain,
        <Object?>[readyPort.sendPort, customLibraryPath],
        debugName: 'xplayer_whisper_worker',
      );
      final port =
          await readyPort.first.timeout(const Duration(seconds: 8)) as SendPort;
      _commandPort = port;
    } catch (_) {
      readyPort.close();
      await _shutdownIsolateInternal();
      return false;
    } finally {
      readyPort.close();
    }

    final reply = ReceivePort();
    try {
      _commandPort!.send({
        'cmd': 'init',
        'modelPath': modelPath,
        'reply': reply.sendPort,
      });
      final ok =
          await reply.first.timeout(const Duration(seconds: 30)) as bool? ??
          false;
      if (ok) {
        _loadedModelPath = modelPath;
        return true;
      }
    } catch (_) {
      // Model initialization failed or timed out.
    } finally {
      reply.close();
    }

    await _shutdownIsolateInternal();
    return false;
  }

  /// Drops any currently loaded native model context so a re-downloaded model
  /// file can be loaded cleanly.
  Future<void> resetLoadedModel() {
    return _enqueue<void>(() async {
      await _shutdownIsolateInternal();
    });
  }

  Future<WhisperTranscriptionResult?> transcribe({
    required Float32List samples,
    required String language,
    required bool translateToEnglish,
    String? modelPath,
    String? serverUrl,
  }) async {
    if (_disposed) return null;
    if (samples.isEmpty) {
      return const WhisperTranscriptionResult(text: '');
    }

    // 1. Optional remote whisper.cpp `whisper-server` (`/inference`) if configured.
    final trimmedServer = serverUrl?.trim() ?? '';
    if (trimmedServer.isNotEmpty) {
      final serverRes = await _transcribeViaWhisperServer(
        serverUrl: trimmedServer,
        samples: samples,
        language: language,
        translateToEnglish: translateToEnglish,
      );
      if (serverRes != null) return serverRes;
    }

    // 2. Built-in native ggml-org/whisper.cpp FFI Isolate engine.
    if (modelPath != null && modelPath.isNotEmpty) {
      final ffiRes = await _enqueue<WhisperTranscriptionResult?>(() async {
        if (_disposed) return null;
        final loaded = await _loadModelInternal(modelPath);
        final port = _commandPort;
        if (!loaded || port == null || _disposed) return null;

        final reply = ReceivePort();
        try {
          port.send({
            'cmd': 'transcribe',
            'samples': TransferableTypedData.fromList([samples]),
            'nSamples': samples.length,
            'language': language,
            'translate': translateToEnglish,
            'threads': _recommendedThreads(),
            'reply': reply.sendPort,
          });
          final raw =
              await reply.first.timeout(const Duration(seconds: 30)) as Map?;
          if (raw != null && raw['ok'] == true) {
            final timedRaw = raw['timed'] as String? ?? '';
            final segments = parseWhisperTimedSegments(timedRaw);
            final textFromTimed = segments.isNotEmpty
                ? segments.map((s) => s.text).join(' ').trim()
                : '';
            final rawText = (raw['text'] as String? ?? '').trim();
            return WhisperTranscriptionResult(
              text: rawText.isNotEmpty ? rawText : textFromTimed,
              detectedLanguage: (raw['lang'] as String? ?? '').trim(),
              segments: segments,
            );
          }
        } catch (_) {
          // Recover cleanly on next cycle if native worker timed out.
          await _shutdownIsolateInternal();
        } finally {
          reply.close();
        }
        return null;
      });
      if (ffiRes != null) return ffiRes;

      if (_disposed) return null;
      // 3. Fallback to `whisper-cli` binary on PATH if present on desktop.
      final cliRes = await _transcribeViaWhisperCli(
        modelPath: modelPath,
        samples: samples,
        language: language,
        translateToEnglish: translateToEnglish,
      );
      if (cliRes != null) return cliRes;
    }

    return null;
  }

  int _recommendedThreads() {
    final cores = Platform.numberOfProcessors;
    if (cores <= 2) return 2;
    if (cores >= 8) return 4;
    return cores - 1;
  }

  Future<WhisperTranscriptionResult?> _transcribeViaWhisperServer({
    required String serverUrl,
    required Float32List samples,
    required String language,
    required bool translateToEnglish,
  }) async {
    try {
      final base = serverUrl.endsWith('/')
          ? serverUrl.substring(0, serverUrl.length - 1)
          : serverUrl;
      final endpoint = base.endsWith('/inference') ? base : '$base/inference';
      final wavBytes = WhisperAudioSampler.float32ToWav16kMono(samples);

      final request = http.MultipartRequest('POST', Uri.parse(endpoint));
      request.fields['response_format'] = 'verbose_json';
      request.fields['temperature'] = '0.0';
      request.fields['language'] = language.isEmpty ? 'auto' : language;
      if (translateToEnglish) {
        request.fields['translate'] = 'true';
      }
      request.files.add(
        http.MultipartFile.fromBytes('file', wavBytes, filename: 'audio.wav'),
      );

      final streamed = await request.send().timeout(
        const Duration(seconds: 12),
      );
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        return null;
      }
      final body = await streamed.stream.bytesToString();
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final text = (decoded['text']?.toString() ?? '').trim();
        final lang = (decoded['language']?.toString() ?? '').trim();
        final segments = <WhisperTimedSegment>[];
        final rawSegs = decoded['segments'];
        if (rawSegs is List) {
          for (final item in rawSegs) {
            if (item is! Map) continue;
            final segText = (item['text']?.toString() ?? '').trim();
            if (segText.isEmpty) continue;
            final t0 = (item['t0'] as num?)?.toInt() != null
                ? ((item['t0'] as num).toInt() * 10)
                : (((item['start'] as num?)?.toDouble() ?? 0.0) * 1000).round();
            final t1 = (item['t1'] as num?)?.toInt() != null
                ? ((item['t1'] as num).toInt() * 10)
                : (((item['end'] as num?)?.toDouble() ?? (t0 / 1000.0)) * 1000)
                      .round();
            segments.add(
              WhisperTimedSegment(
                startMs: t0 < 0 ? 0 : t0,
                endMs: t1 < t0 ? t0 : t1,
                text: segText,
              ),
            );
          }
        }
        return WhisperTranscriptionResult(
          text: text.isNotEmpty
              ? text
              : segments.map((s) => s.text).join(' ').trim(),
          detectedLanguage: lang,
          segments: segments,
        );
      }
      return WhisperTranscriptionResult(text: body.trim());
    } catch (_) {
      return null;
    }
  }

  Future<WhisperTranscriptionResult?> _transcribeViaWhisperCli({
    required String modelPath,
    required Float32List samples,
    required String language,
    required bool translateToEnglish,
  }) async {
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) return null;
    File? tmpWav;
    try {
      final wavBytes = WhisperAudioSampler.float32ToWav16kMono(samples);
      tmpWav = File(
        '${Directory.systemTemp.path}/xplayer_whisper_${DateTime.now().microsecondsSinceEpoch}.wav',
      );
      await tmpWav.writeAsBytes(wavBytes, flush: true);

      for (final bin in const ['whisper-cli', 'whisper-cpp']) {
        try {
          final args = <String>[
            '-m',
            modelPath,
            '-f',
            tmpWav.path,
            '-nt',
            '-np',
            '-l',
            language.isEmpty ? 'auto' : language,
            if (translateToEnglish) '-tr',
          ];
          final res = await Process.run(
            bin,
            args,
          ).timeout(const Duration(seconds: 15));
          if (res.exitCode == 0) {
            final text = (res.stdout?.toString() ?? '').trim();
            return WhisperTranscriptionResult(text: text);
          }
        } catch (_) {}
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      try {
        if (tmpWav != null && await tmpWav.exists()) {
          await tmpWav.delete();
        }
      } catch (_) {}
    }
  }

  Future<void> _shutdownIsolateInternal() async {
    final port = _commandPort;
    final iso = _isolate;
    _commandPort = null;
    _isolate = null;
    _loadedModelPath = null;
    if (port != null) {
      final reply = ReceivePort();
      try {
        port.send({'cmd': 'dispose', 'reply': reply.sendPort});
        await reply.first.timeout(const Duration(seconds: 10));
      } catch (_) {
      } finally {
        reply.close();
      }
    }
    iso?.kill(priority: Isolate.beforeNextEvent);
  }

  Future<void> dispose() {
    _disposed = true;
    return _enqueue<void>(_shutdownIsolateInternal);
  }
}

@pragma('vm:entry-point')
void _whisperWorkerMain(List<Object?> initArgs) {
  final readyPort = initArgs[0] as SendPort;
  final explicitLibPath = initArgs.length > 1 ? initArgs[1] as String? : null;

  final commands = ReceivePort();
  readyPort.send(commands.sendPort);

  final lib = _openWhisperDynamicLibrary(explicitLibPath);
  if (lib == null) {
    commands.listen((msg) {
      if (msg is Map && msg['reply'] is SendPort) {
        final reply = msg['reply'] as SendPort;
        if (msg['cmd'] == 'init') {
          reply.send(false);
        } else if (msg['cmd'] == 'dispose') {
          reply.send(true);
          commands.close();
        } else {
          reply.send({'ok': false});
        }
      }
    });
    return;
  }

  late final _InitDart initFn;
  late final _FreeDart freeFn;
  late final _TranscribeDart transcribeFn;
  _TranscribeDart? transcribeTimedFn;
  late final _DetectedLangDart detectedLangFn;
  late final _FreeTextDart freeTextFn;
  late final _AllocDart allocFn;
  late final _FreeMemDart freeMemFn;

  try {
    initFn = lib.lookupFunction<_InitNative, _InitDart>('xplayer_whisper_init');
    freeFn = lib.lookupFunction<_FreeNative, _FreeDart>('xplayer_whisper_free');
    transcribeFn = lib.lookupFunction<_TranscribeNative, _TranscribeDart>(
      'xplayer_whisper_transcribe_pcm',
    );
    try {
      transcribeTimedFn = lib
          .lookupFunction<_TranscribeNative, _TranscribeDart>(
            'xplayer_whisper_transcribe_timed',
          );
    } catch (_) {
      transcribeTimedFn = null;
    }
    detectedLangFn = lib.lookupFunction<_DetectedLangNative, _DetectedLangDart>(
      'xplayer_whisper_detected_lang',
    );
    freeTextFn = lib.lookupFunction<_FreeTextNative, _FreeTextDart>(
      'xplayer_whisper_free_text',
    );
    allocFn = lib.lookupFunction<_AllocNative, _AllocDart>(
      'xplayer_whisper_alloc',
    );
    freeMemFn = lib.lookupFunction<_FreeMemNative, _FreeMemDart>(
      'xplayer_whisper_free_mem',
    );
  } catch (_) {
    commands.listen((msg) {
      if (msg is Map && msg['reply'] is SendPort) {
        final reply = msg['reply'] as SendPort;
        if (msg['cmd'] == 'init') {
          reply.send(false);
        } else if (msg['cmd'] == 'dispose') {
          reply.send(true);
          commands.close();
        } else {
          reply.send({'ok': false});
        }
      }
    });
    return;
  }

  Pointer<Uint8> allocCString(String s) {
    final encoded = utf8.encode(s);
    final ptr = allocFn(encoded.length + 1).cast<Uint8>();
    if (ptr == nullptr) return nullptr;
    ptr.asTypedList(encoded.length).setRange(0, encoded.length, encoded);
    ptr[encoded.length] = 0;
    return ptr;
  }

  Pointer<Void> ctx = nullptr;

  commands.listen((msg) {
    if (msg is! Map) return;
    final cmd = msg['cmd'] as String?;
    final reply = msg['reply'] as SendPort?;

    try {
      if (cmd == 'init') {
        if (ctx != nullptr) {
          freeFn(ctx);
          ctx = nullptr;
        }
        final pathStr = msg['modelPath'] as String? ?? '';
        final cPath = allocCString(pathStr);
        if (cPath != nullptr) {
          ctx = initFn(cPath);
          freeMemFn(cPath.cast<Void>());
        }
        reply?.send(ctx != nullptr);
      } else if (cmd == 'transcribe') {
        if (ctx == nullptr) {
          reply?.send({'ok': false});
          return;
        }
        final transferable = msg['samples'] as TransferableTypedData;
        final byteBuffer = transferable.materialize();
        final floatList = byteBuffer.asFloat32List();
        final rawCount = msg['nSamples'] as int? ?? floatList.length;
        final count = rawCount.clamp(0, floatList.length);
        if (count <= 0) {
          reply?.send({'ok': true, 'text': '', 'timed': '', 'lang': ''});
          return;
        }
        final lang = msg['language'] as String? ?? 'auto';
        final translate = (msg['translate'] as bool? ?? false) ? 1 : 0;
        final threads = msg['threads'] as int? ?? 4;

        final cSamples = allocFn(count * 4).cast<Float>();
        final cLang = allocCString(lang);
        if (cSamples == nullptr || cLang == nullptr) {
          if (cSamples != nullptr) freeMemFn(cSamples.cast<Void>());
          if (cLang != nullptr) freeMemFn(cLang.cast<Void>());
          reply?.send({'ok': false});
          return;
        }

        Pointer<Uint8> resPtr = nullptr;
        final usedTimed = transcribeTimedFn != null;
        try {
          cSamples.asTypedList(count).setRange(0, count, floatList);
          final fn = transcribeTimedFn ?? transcribeFn;
          resPtr = fn(ctx, cSamples, count, cLang, translate, threads);
        } finally {
          freeMemFn(cSamples.cast<Void>());
          freeMemFn(cLang.cast<Void>());
        }

        if (resPtr == nullptr) {
          reply?.send({'ok': false});
          return;
        }
        final rawOutput = _readNullTerminatedUtf8(resPtr);
        freeTextFn(resPtr);
        final detected = _readNullTerminatedUtf8(detectedLangFn(ctx));
        if (usedTimed) {
          final parsed = parseWhisperTimedSegments(rawOutput);
          final joined = parsed.map((s) => s.text).join(' ').trim();
          reply?.send({
            'ok': true,
            'text': joined,
            'timed': rawOutput,
            'lang': detected,
          });
        } else {
          reply?.send({
            'ok': true,
            'text': rawOutput,
            'timed': '',
            'lang': detected,
          });
        }
      } else if (cmd == 'dispose') {
        if (ctx != nullptr) {
          freeFn(ctx);
          ctx = nullptr;
        }
        reply?.send(true);
        commands.close();
      }
    } catch (_) {
      if (cmd == 'init') {
        reply?.send(false);
      } else if (cmd == 'dispose') {
        reply?.send(true);
        commands.close();
      } else {
        reply?.send({'ok': false});
      }
    }
  });
}
