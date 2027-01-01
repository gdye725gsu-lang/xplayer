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

class WhisperTranscriptionResult {
  final String text;
  final String detectedLanguage;

  const WhisperTranscriptionResult({
    required this.text,
    this.detectedLanguage = '',
  });
}

/// FFI bindings for `libxplayer_whisper` (`ggml-org/whisper.cpp`), executing
/// model loading and transcription on a background Isolate, with optional
/// `whisper-cli` / `whisper-server` (`/inference`) compatibility fallback.
class WhisperEngine {
  static String? customLibraryPath;

  static DynamicLibrary? _tryOpenLibrary([String? explicitPath]) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      if (explicitPath != null && explicitPath.isNotEmpty) explicitPath,
      if (customLibraryPath != null && customLibraryPath!.isNotEmpty)
        customLibraryPath!,
      if (Platform.isWindows) ...[
        '$exeDir\\xplayer_whisper.dll',
        'xplayer_whisper.dll',
      ] else if (Platform.isMacOS || Platform.isIOS) ...[
        '$exeDir/../Frameworks/xplayer_whisper.framework/xplayer_whisper',
        'xplayer_whisper.framework/xplayer_whisper',
        '$exeDir/../Frameworks/libxplayer_whisper.dylib',
        'libxplayer_whisper.dylib',
      ] else ...[
        '$exeDir/lib/libxplayer_whisper.so',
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

  static bool get isNativeLibraryAvailable => _tryOpenLibrary() != null;

  static String? get nativeVersion {
    final lib = _tryOpenLibrary();
    if (lib == null) return null;
    final fn = lib.lookupFunction<_VersionNative, _VersionDart>(
      'xplayer_whisper_version',
    );
    return _readCString(fn());
  }

  static String _readCString(Pointer<Uint8> ptr) {
    if (ptr == nullptr) return '';
    var len = 0;
    while (ptr[len] != 0) {
      len++;
      if (len > 1024 * 1024) break;
    }
    if (len == 0) return '';
    return utf8.decode(ptr.asTypedList(len), allowMalformed: true);
  }

  Isolate? _isolate;
  SendPort? _commandPort;
  String? _loadedModelPath;

  Future<bool> loadModel(String modelPath) async {
    if (_loadedModelPath == modelPath && _commandPort != null) {
      return true;
    }
    await dispose();
    if (!isNativeLibraryAvailable) {
      return false;
    }

    final readyPort = ReceivePort();
    _isolate = await Isolate.spawn<_IsolateInit>(
      _whisperWorkerMain,
      _IsolateInit(readyPort.sendPort, customLibraryPath),
    );
    final port = await readyPort.first as SendPort;
    readyPort.close();
    _commandPort = port;

    final reply = ReceivePort();
    port.send({'cmd': 'init', 'modelPath': modelPath, 'reply': reply.sendPort});
    final ok = await reply.first as bool;
    reply.close();
    if (ok) {
      _loadedModelPath = modelPath;
    } else {
      await dispose();
    }
    return ok;
  }

  Future<WhisperTranscriptionResult?> transcribe({
    required Float32List samples,
    required String language,
    required bool translateToEnglish,
    String? modelPath,
    String? serverUrl,
  }) async {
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
      final loaded = await loadModel(modelPath);
      final port = _commandPort;
      if (loaded && port != null) {
        final reply = ReceivePort();
        port.send({
          'cmd': 'transcribe',
          'samples': TransferableTypedData.fromList([samples]),
          'nSamples': samples.length,
          'language': language,
          'translate': translateToEnglish,
          'threads': _recommendedThreads(),
          'reply': reply.sendPort,
        });
        final raw = await reply.first as Map?;
        reply.close();
        if (raw != null && raw['ok'] == true) {
          return WhisperTranscriptionResult(
            text: (raw['text'] as String? ?? '').trim(),
            detectedLanguage: (raw['lang'] as String? ?? '').trim(),
          );
        }
      }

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
      request.fields['response_format'] = 'json';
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
        return WhisperTranscriptionResult(text: text, detectedLanguage: lang);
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
    if (Platform.isAndroid || Platform.isIOS) return null;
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

  Future<void> dispose() async {
    final port = _commandPort;
    _commandPort = null;
    _loadedModelPath = null;
    if (port != null) {
      final reply = ReceivePort();
      port.send({'cmd': 'dispose', 'reply': reply.sendPort});
      try {
        await reply.first.timeout(const Duration(seconds: 2));
      } catch (_) {}
      reply.close();
    }
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
  }
}

class _IsolateInit {
  final SendPort readyPort;
  final String? libraryPath;
  const _IsolateInit(this.readyPort, this.libraryPath);
}

void _whisperWorkerMain(_IsolateInit init) {
  final commands = ReceivePort();
  init.readyPort.send(commands.sendPort);

  final lib = WhisperEngine._tryOpenLibrary(init.libraryPath);
  if (lib == null) {
    commands.listen((msg) {
      if (msg is Map && msg['reply'] is SendPort) {
        final reply = msg['reply'] as SendPort;
        if (msg['cmd'] == 'init') {
          reply.send(false);
        } else {
          reply.send({'ok': false});
        }
      }
    });
    return;
  }

  final initFn = lib.lookupFunction<_InitNative, _InitDart>(
    'xplayer_whisper_init',
  );
  final freeFn = lib.lookupFunction<_FreeNative, _FreeDart>(
    'xplayer_whisper_free',
  );
  final transcribeFn = lib.lookupFunction<_TranscribeNative, _TranscribeDart>(
    'xplayer_whisper_transcribe_pcm',
  );
  final detectedLangFn = lib
      .lookupFunction<_DetectedLangNative, _DetectedLangDart>(
        'xplayer_whisper_detected_lang',
      );
  final freeTextFn = lib.lookupFunction<_FreeTextNative, _FreeTextDart>(
    'xplayer_whisper_free_text',
  );
  final allocFn = lib.lookupFunction<_AllocNative, _AllocDart>(
    'xplayer_whisper_alloc',
  );
  final freeMemFn = lib.lookupFunction<_FreeMemNative, _FreeMemDart>(
    'xplayer_whisper_free_mem',
  );

  Pointer<Uint8> allocCString(String s) {
    final encoded = utf8.encode(s);
    final ptr = allocFn(encoded.length + 1).cast<Uint8>();
    if (ptr == nullptr) return nullptr;
    ptr.asTypedList(encoded.length).setAll(0, encoded);
    ptr[encoded.length] = 0;
    return ptr;
  }

  Pointer<Void> ctx = nullptr;

  commands.listen((msg) {
    if (msg is! Map) return;
    final cmd = msg['cmd'] as String?;
    final reply = msg['reply'] as SendPort?;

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
      final count = msg['nSamples'] as int? ?? floatList.length;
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

      cSamples.asTypedList(count).setAll(0, floatList.take(count));
      final resPtr = transcribeFn(
        ctx,
        cSamples,
        count,
        cLang,
        translate,
        threads,
      );
      freeMemFn(cSamples.cast<Void>());
      freeMemFn(cLang.cast<Void>());

      if (resPtr == nullptr) {
        reply?.send({'ok': false});
        return;
      }
      final text = WhisperEngine._readCString(resPtr);
      freeTextFn(resPtr);
      final detected = WhisperEngine._readCString(detectedLangFn(ctx));
      reply?.send({'ok': true, 'text': text, 'lang': detected});
    } else if (cmd == 'dispose') {
      if (ctx != nullptr) {
        freeFn(ctx);
        ctx = nullptr;
      }
      reply?.send(true);
      commands.close();
    }
  });
}
