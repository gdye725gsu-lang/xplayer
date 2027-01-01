import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:xplayer/services/update/update_proxy.dart';

/// Audio extraction and pure-Dart 16 kHz mono float32 PCM conversion utilities
/// for feeding live stream audio windows into ggml-org/whisper.cpp.
class WhisperAudioSampler {
  static const int targetSampleRate = 16000;
  static const MethodChannel _androidAudioChannel = MethodChannel(
    'xplayer/whisper_audio',
  );

  final Set<String> _seenSegments = <String>{};

  /// Converts 16-bit signed little-endian mono PCM bytes into float32 [-1, 1].
  static Float32List pcm16LeToFloat32(Uint8List bytes) {
    final sampleCount = bytes.length ~/ 2;
    if (sampleCount <= 0) return Float32List(0);
    final bd = ByteData.sublistView(bytes);
    final out = Float32List(sampleCount);
    for (var i = 0; i < sampleCount; i++) {
      final s16 = bd.getInt16(i * 2, Endian.little);
      out[i] = (s16 / 32768.0).clamp(-1.0, 1.0);
    }
    return out;
  }

  /// Encodes 16 kHz mono float32 samples into a standard RIFF/WAVE PCM16 buffer
  /// (used for optional whisper.cpp whisper-server `/inference` or `whisper-cli`).
  static Uint8List float32ToWav16kMono(Float32List samples) {
    final dataBytes = samples.length * 2;
    final totalBytes = 44 + dataBytes;
    final out = Uint8List(totalBytes);
    final bd = ByteData.sublistView(out);

    void writeAscii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        out[offset + i] = s.codeUnitAt(i);
      }
    }

    writeAscii(0, 'RIFF');
    bd.setUint32(4, 36 + dataBytes, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little); // PCM fmt chunk size
    bd.setUint16(20, 1, Endian.little); // PCM = 1
    bd.setUint16(22, 1, Endian.little); // Mono = 1 channel
    bd.setUint32(24, targetSampleRate, Endian.little);
    bd.setUint32(28, targetSampleRate * 2, Endian.little); // byte rate
    bd.setUint16(32, 2, Endian.little); // block align
    bd.setUint16(34, 16, Endian.little); // bits per sample
    writeAscii(36, 'data');
    bd.setUint32(40, dataBytes, Endian.little);

    for (var i = 0; i < samples.length; i++) {
      final clamped = samples[i].clamp(-1.0, 1.0);
      final s16 = (clamped * 32767.0).round().clamp(-32768, 32767);
      bd.setInt16(44 + i * 2, s16, Endian.little);
    }
    return out;
  }

  /// Parses a RIFF/WAVE file (16-bit PCM or 32-bit float, arbitrary channels
  /// and sample rate) into 16 kHz mono float32 PCM samples.
  static Float32List parseWavToFloat32Mono16k(Uint8List wavBytes) {
    if (wavBytes.length < 44) return Float32List(0);
    final bd = ByteData.sublistView(wavBytes);
    if (ascii.decode(wavBytes.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
        ascii.decode(wavBytes.sublist(8, 12), allowInvalid: true) != 'WAVE') {
      return Float32List(0);
    }

    var audioFormat = 1;
    var channels = 1;
    var sampleRate = targetSampleRate;
    var bitsPerSample = 16;
    Uint8List? rawData;

    var offset = 12;
    while (offset + 8 <= wavBytes.length) {
      final chunkId = ascii.decode(
        wavBytes.sublist(offset, offset + 4),
        allowInvalid: true,
      );
      final chunkSize = bd.getUint32(offset + 4, Endian.little);
      final chunkStart = offset + 8;
      if (chunkStart > wavBytes.length) break;
      final safeEnd = (chunkStart + chunkSize).clamp(
        chunkStart,
        wavBytes.length,
      );

      if (chunkId == 'fmt ' && safeEnd - chunkStart >= 16) {
        audioFormat = bd.getUint16(chunkStart, Endian.little);
        channels = bd.getUint16(chunkStart + 2, Endian.little);
        sampleRate = bd.getUint32(chunkStart + 4, Endian.little);
        bitsPerSample = bd.getUint16(chunkStart + 14, Endian.little);
      } else if (chunkId == 'data') {
        rawData = Uint8List.sublistView(wavBytes, chunkStart, safeEnd);
        break;
      }
      offset = chunkStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
    }

    if (rawData == null ||
        rawData.isEmpty ||
        channels <= 0 ||
        sampleRate <= 0) {
      return Float32List(0);
    }

    final rawBd = ByteData.sublistView(rawData);
    late Float32List mono;
    if (audioFormat == 3 && bitsPerSample == 32) {
      final bytesPerFrame = 4 * channels;
      final frames = rawData.length ~/ bytesPerFrame;
      mono = Float32List(frames);
      for (var f = 0; f < frames; f++) {
        var sum = 0.0;
        for (var c = 0; c < channels; c++) {
          sum += rawBd.getFloat32(f * bytesPerFrame + c * 4, Endian.little);
        }
        mono[f] = (sum / channels).clamp(-1.0, 1.0);
      }
    } else if (bitsPerSample == 16) {
      final bytesPerFrame = 2 * channels;
      final frames = rawData.length ~/ bytesPerFrame;
      mono = Float32List(frames);
      for (var f = 0; f < frames; f++) {
        var sum = 0.0;
        for (var c = 0; c < channels; c++) {
          sum +=
              rawBd.getInt16(f * bytesPerFrame + c * 2, Endian.little) /
              32768.0;
        }
        mono[f] = (sum / channels).clamp(-1.0, 1.0);
      }
    } else {
      return Float32List(0);
    }

    if (sampleRate == targetSampleRate || mono.isEmpty) {
      return mono;
    }

    final outLen = ((mono.length * targetSampleRate) / sampleRate)
        .round()
        .clamp(1, 16000 * 30);
    final resampled = Float32List(outLen);
    final ratio = sampleRate / targetSampleRate;
    final maxIdx = mono.length - 1;
    for (var i = 0; i < outLen; i++) {
      final pos = i * ratio;
      final i0 = pos.floor().clamp(0, maxIdx);
      final i1 = (i0 + 1).clamp(0, maxIdx);
      final frac = pos - i0;
      resampled[i] = mono[i0] + (mono[i1] - mono[i0]) * frac;
    }
    return resampled;
  }

  void resetSession() {
    _seenSegments.clear();
  }

  /// Extracts a ~4.8 second 16 kHz mono float32 PCM window from [streamUrl].
  Future<Float32List> sampleStreamWindow(
    String streamUrl, {
    Map<String, String> headers = const {},
    Duration duration = const Duration(milliseconds: 4800),
  }) async {
    final trimmed = streamUrl.trim();
    if (trimmed.isEmpty) return Float32List(0);

    // Local WAV file support (e.g. local test/media file).
    if (!trimmed.contains('://') && trimmed.toLowerCase().endsWith('.wav')) {
      final file = File(trimmed);
      if (await file.exists()) {
        return parseWavToFloat32Mono16k(await file.readAsBytes());
      }
    }

    final resolvedTarget = await _resolveLiveAudioTarget(
      trimmed,
      headers: headers,
    );

    if (Platform.isAndroid) {
      try {
        final pcmBytes = await _androidAudioChannel
            .invokeMethod<Uint8List>('extractPcm16kMono', {
              'url': resolvedTarget,
              'headers': headers,
              'durationMs': duration.inMilliseconds,
            })
            .timeout(const Duration(seconds: 9));
        if (pcmBytes != null && pcmBytes.length >= 1600) {
          return pcm16LeToFloat32(pcmBytes);
        }
      } catch (_) {}
      if (resolvedTarget != trimmed) {
        try {
          final fallbackBytes = await _androidAudioChannel
              .invokeMethod<Uint8List>('extractPcm16kMono', {
                'url': trimmed,
                'headers': headers,
                'durationMs': duration.inMilliseconds,
              })
              .timeout(const Duration(seconds: 9));
          if (fallbackBytes != null && fallbackBytes.length >= 1600) {
            return pcm16LeToFloat32(fallbackBytes);
          }
        } catch (_) {}
      }
    }

    // Desktop / FFmpeg 16 kHz s16le pipe extraction.
    final ffmpegBin = await _findFfmpegExecutable();
    if (ffmpegBin != null) {
      final pcm = await _sampleWithFfmpeg(
        ffmpegBin: ffmpegBin,
        targetUrl: resolvedTarget,
        headers: headers,
        duration: duration,
      );
      if (pcm.isNotEmpty) return pcm;
      if (resolvedTarget != trimmed) {
        final directPcm = await _sampleWithFfmpeg(
          ffmpegBin: ffmpegBin,
          targetUrl: trimmed,
          headers: headers,
          duration: duration,
        );
        if (directPcm.isNotEmpty) return directPcm;
      }
    }

    // Direct HTTP WAV stream fallback.
    if (resolvedTarget.toLowerCase().endsWith('.wav')) {
      final bytes = await _httpFetchBytes(resolvedTarget, headers: headers);
      if (bytes != null) {
        return parseWavToFloat32Mono16k(bytes);
      }
    }

    return Float32List(0);
  }

  Future<String> _resolveLiveAudioTarget(
    String url, {
    required Map<String, String> headers,
    int depth = 0,
  }) async {
    if (depth > 2) return url;
    final lower = url.toLowerCase();
    if (!lower.contains('.m3u8') && !lower.contains('m3u')) {
      return url;
    }

    final bodyBytes = await _httpFetchBytes(
      url,
      headers: headers,
      maxBytes: 262144,
    );
    if (bodyBytes == null || bodyBytes.isEmpty) return url;
    final text = utf8.decode(bodyBytes, allowMalformed: true);
    if (!text.contains('#EXTM3U')) return url;

    final baseUri = Uri.tryParse(url);
    if (baseUri == null) return url;

    final lines = const LineSplitter()
        .convert(text)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    // Master playlist -> follow the first playable media variant playlist.
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('#EXT-X-STREAM-INF')) {
        for (var j = i + 1; j < lines.length; j++) {
          if (!lines[j].startsWith('#')) {
            final childUrl = baseUri.resolve(lines[j]).toString();
            return _resolveLiveAudioTarget(
              childUrl,
              headers: headers,
              depth: depth + 1,
            );
          }
        }
      }
    }

    // Media playlist -> pick the latest unseen segment near the live edge.
    final mediaSegments = <String>[];
    for (final line in lines) {
      if (!line.startsWith('#')) {
        mediaSegments.add(baseUri.resolve(line).toString());
      }
    }
    if (mediaSegments.isEmpty) return url;

    final tailStart = mediaSegments.length > 3 ? mediaSegments.length - 3 : 0;
    for (var i = mediaSegments.length - 1; i >= tailStart; i--) {
      final seg = mediaSegments[i];
      if (!_seenSegments.contains(seg)) {
        _seenSegments.add(seg);
        if (_seenSegments.length > 48) {
          _seenSegments.remove(_seenSegments.first);
        }
        return seg;
      }
    }
    return mediaSegments.last;
  }

  Future<Uint8List?> _httpFetchBytes(
    String url, {
    required Map<String, String> headers,
    int maxBytes = 2 * 1024 * 1024,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return null;
    }
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 5);
    client.badCertificateCallback = (_, __, ___) => true;
    final proxy = await UpdateProxy.forSource();
    if (proxy != null && proxy.isNotEmpty) {
      client.findProxy = (_) => 'PROXY $proxy';
    }
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.userAgentHeader, 'XPlayer/2.8.3');
      headers.forEach((k, v) => req.headers.set(k, v));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode < 200 || resp.statusCode >= 400) return null;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 6))) {
        if (builder.length + chunk.length > maxBytes) {
          builder.add(chunk.sublist(0, maxBytes - builder.length));
          break;
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static String? _cachedFfmpegPath;
  static bool _probedFfmpeg = false;

  Future<String?> _findFfmpegExecutable() async {
    if (_probedFfmpeg) return _cachedFfmpegPath;
    _probedFfmpeg = true;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      if (Platform.isWindows) ...[
        '$exeDir\\ffmpeg.exe',
        'ffmpeg.exe',
      ] else ...[
        '$exeDir/ffmpeg',
        'ffmpeg',
        if (Platform.isMacOS) ...[
          '/opt/homebrew/bin/ffmpeg',
          '/usr/local/bin/ffmpeg',
        ],
        '/usr/bin/ffmpeg',
      ],
    ];

    for (final bin in candidates) {
      try {
        final res = await Process.run(bin, const [
          '-version',
        ]).timeout(const Duration(seconds: 2));
        if (res.exitCode == 0) {
          _cachedFfmpegPath = bin;
          return bin;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<Float32List> _sampleWithFfmpeg({
    required String ffmpegBin,
    required String targetUrl,
    required Map<String, String> headers,
    required Duration duration,
  }) async {
    final sec = (duration.inMilliseconds / 1000.0).clamp(1.5, 10.0);
    final args = <String>['-nostdin', '-hide_banner', '-loglevel', 'error'];
    if (headers.isNotEmpty &&
        (targetUrl.startsWith('http://') || targetUrl.startsWith('https://'))) {
      final headerBlock = headers.entries
          .map((e) => '${e.key}: ${e.value}\r\n')
          .join();
      args.addAll(['-headers', headerBlock]);
    }
    args.addAll([
      '-i',
      targetUrl,
      '-t',
      sec.toStringAsFixed(1),
      '-vn',
      '-ac',
      '1',
      '-ar',
      '$targetSampleRate',
      '-f',
      's16le',
      'pipe:1',
    ]);

    Process? proc;
    try {
      proc = await Process.start(ffmpegBin, args);
      proc.stderr.drain<void>();
      final out = BytesBuilder(copy: false);
      final maxBytes = targetSampleRate * 2 * 12;
      await for (final chunk in proc.stdout.timeout(
        const Duration(seconds: 9),
      )) {
        if (out.length + chunk.length > maxBytes) {
          out.add(chunk.sublist(0, maxBytes - out.length));
          break;
        }
        out.add(chunk);
      }
      await proc.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          proc?.kill();
          return -1;
        },
      );
      final bytes = out.takeBytes();
      if (bytes.length < 1600) return Float32List(0);
      return pcm16LeToFloat32(bytes);
    } catch (_) {
      try {
        proc?.kill();
      } catch (_) {}
      return Float32List(0);
    }
  }
}
