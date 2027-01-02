import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xplayer/services/update/update_proxy.dart';
import 'package:xplayer/shared/build_flags.dart';
import 'package:xplayer_player/xplayer_player.dart' show MpvPcmSampler;

/// Audio extraction and pure-Dart 16 kHz mono float32 PCM conversion utilities
/// for feeding live/VOD stream audio windows into `ggml-org/whisper.cpp`.
class WhisperAudioSampler {
  static const int targetSampleRate = 16000;
  static const MethodChannel _androidAudioChannel = MethodChannel(
    'xplayer/whisper_audio',
  );

  final Set<String> _seenSegments = <String>{};
  String? _lastSampledSegment;
  int? _lastSampledSequence;
  int _tempCounter = 0;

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

  /// Removes DC bias and applies transient-resistant percentile gain
  /// normalization so quiet broadcast speech (-24 LUFS to -35 dBFS) and short
  /// utterances remain clearly audible to whisper.cpp even when a brief pop/click
  /// transient occurs in the same window.
  static Float32List normalizeSpeechPcm(Float32List samples) {
    if (samples.isEmpty) return samples;
    var mean = 0.0;
    for (var i = 0; i < samples.length; i++) {
      final v = samples[i];
      if (v.isFinite) mean += v;
    }
    mean /= samples.length;

    const frameSize = 1600; // 100 ms @ 16 kHz
    final activeFramePeaks = <double>[];
    var globalPeak = 0.0;
    var globalSumSq = 0.0;

    for (var start = 0; start < samples.length; start += frameSize) {
      final end = math.min(start + frameSize, samples.length);
      final len = end - start;
      var framePeak = 0.0;
      var frameSumSq = 0.0;
      for (var i = start; i < end; i++) {
        final raw = samples[i];
        final centered = raw.isFinite ? (raw - mean) : 0.0;
        final absVal = centered.abs();
        if (absVal > framePeak) framePeak = absVal;
        if (absVal > globalPeak) globalPeak = absVal;
        final sq = centered * centered;
        frameSumSq += sq;
        globalSumSq += sq;
      }
      final frameRms = math.sqrt(frameSumSq / len);
      if (frameRms >= 0.00032 && framePeak >= 0.0012) {
        // Cap ultra-high-crest single-sample clicks by 3.2 * frameRms so
        // isolated click transients cannot suppress speech gain estimation.
        activeFramePeaks.add(math.min(framePeak, frameRms * 3.2));
      }
    }

    final globalRms = math.sqrt(globalSumSq / samples.length);
    double gain = 1.0;
    if (activeFramePeaks.isNotEmpty) {
      activeFramePeaks.sort();
      final pIdx = ((activeFramePeaks.length - 1) * 0.75).floor();
      final refPeak = activeFramePeaks[pIdx];
      if (refPeak > 1e-6) {
        gain = (0.78 / refPeak).clamp(1.0, 16.0);
      }
    } else if (globalRms >= 0.00032 && globalPeak > 1e-6) {
      gain = (0.78 / globalPeak).clamp(1.0, 14.0);
    }

    final out = Float32List(samples.length);
    for (var i = 0; i < samples.length; i++) {
      final raw = samples[i];
      final centered = raw.isFinite ? (raw - mean) : 0.0;
      final scaled = centered * gain;
      final absVal = scaled.abs();
      if (absVal <= 0.85) {
        out[i] = scaled;
      } else {
        // Soft-knee saturation keeps isolated clicks <= 0.96 without clipping speech.
        final compressed =
            0.85 + 0.11 * (1.0 - math.exp(-(absVal - 0.85) * 6.0));
        out[i] = (scaled.isNegative ? -compressed : compressed).clamp(
          -0.96,
          0.96,
        );
      }
    }
    return out;
  }

  /// Returns true when [samples] contain speech energy in any 100 ms sub-frame,
  /// preventing short spoken phrases surrounded by silence from being skipped.
  static bool hasAudibleSpeechEnergy(Float32List samples) {
    if (samples.length < 800) return false;
    const frameSize = 1600; // 100 ms @ 16 kHz
    for (var start = 0; start < samples.length; start += frameSize) {
      final end = math.min(start + frameSize, samples.length);
      final len = end - start;
      if (len < 400) break;
      var framePeak = 0.0;
      var frameSumSq = 0.0;
      for (var i = start; i < end; i++) {
        final v = samples[i];
        if (!v.isFinite) continue;
        final absVal = v.abs();
        if (absVal > framePeak) framePeak = absVal;
        frameSumSq += v * v;
      }
      final frameRms = math.sqrt(frameSumSq / len);
      if (frameRms >= 0.00032 && framePeak >= 0.0014) {
        return true;
      }
    }
    return false;
  }

  /// Encodes 16 kHz mono float32 samples into a standard RIFF/WAVE PCM16 buffer
  /// (used for optional whisper.cpp `whisper-server` `/inference` or `whisper-cli`).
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

  /// Parses a RIFF/WAVE file (8/16/24/32-bit PCM or 32-bit float, including
  /// streaming/unfinalized `data` chunks and arbitrary channels/sample rates)
  /// into 16 kHz mono float32 PCM samples.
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

      if (chunkId == 'fmt ') {
        final safeEnd = (chunkStart + chunkSize).clamp(
          chunkStart,
          wavBytes.length,
        );
        if (safeEnd - chunkStart >= 16) {
          audioFormat = bd.getUint16(chunkStart, Endian.little);
          channels = bd.getUint16(chunkStart + 2, Endian.little);
          sampleRate = bd.getUint32(chunkStart + 4, Endian.little);
          bitsPerSample = bd.getUint16(chunkStart + 14, Endian.little);
          // WAVE_FORMAT_EXTENSIBLE (0xFFFE) stores subformat code at +24.
          if (audioFormat == 0xFFFE && safeEnd - chunkStart >= 26) {
            audioFormat = bd.getUint16(chunkStart + 24, Endian.little);
          }
        }
      } else if (chunkId == 'data') {
        final dataEnd = (chunkSize == 0 || chunkSize >= 0x7FFFFFFF)
            ? wavBytes.length
            : (chunkStart + chunkSize).clamp(chunkStart, wavBytes.length);
        rawData = Uint8List.sublistView(wavBytes, chunkStart, dataEnd);
        break;
      }
      if (chunkSize == 0 && chunkId != 'fmt ') break;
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
          final v = rawBd.getFloat32(f * bytesPerFrame + c * 4, Endian.little);
          if (v.isFinite) sum += v;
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
    } else if (bitsPerSample == 24) {
      final bytesPerFrame = 3 * channels;
      final frames = rawData.length ~/ bytesPerFrame;
      mono = Float32List(frames);
      for (var f = 0; f < frames; f++) {
        var sum = 0.0;
        for (var c = 0; c < channels; c++) {
          final idx = f * bytesPerFrame + c * 3;
          var s24 =
              rawData[idx] | (rawData[idx + 1] << 8) | (rawData[idx + 2] << 16);
          if ((s24 & 0x800000) != 0) s24 |= ~0xFFFFFF;
          sum += s24 / 8388608.0;
        }
        mono[f] = (sum / channels).clamp(-1.0, 1.0);
      }
    } else if (audioFormat == 1 && bitsPerSample == 32) {
      final bytesPerFrame = 4 * channels;
      final frames = rawData.length ~/ bytesPerFrame;
      mono = Float32List(frames);
      for (var f = 0; f < frames; f++) {
        var sum = 0.0;
        for (var c = 0; c < channels; c++) {
          sum +=
              rawBd.getInt32(f * bytesPerFrame + c * 4, Endian.little) /
              2147483648.0;
        }
        mono[f] = (sum / channels).clamp(-1.0, 1.0);
      }
    } else if (bitsPerSample == 8) {
      final bytesPerFrame = channels;
      final frames = rawData.length ~/ bytesPerFrame;
      mono = Float32List(frames);
      for (var f = 0; f < frames; f++) {
        var sum = 0.0;
        for (var c = 0; c < channels; c++) {
          sum += (rawData[f * bytesPerFrame + c] - 128) / 128.0;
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
    _lastSampledSegment = null;
    _lastSampledSequence = null;
  }

  Future<String> _nextTempWavPath() async {
    Directory dir;
    try {
      dir = await getTemporaryDirectory();
    } catch (_) {
      dir = Directory.systemTemp;
    }
    final id = ++_tempCounter;
    return p.join(
      dir.path,
      'xplayer_stt_${DateTime.now().microsecondsSinceEpoch}_$id.wav',
    );
  }

  /// Computes how many HLS segments behind the live edge the audio sampler
  /// should read so recognized subtitles match the buffered video currently on screen.
  static int computeLiveStartSegments(Duration? liveBufferDelay) {
    if (liveBufferDelay == null || liveBufferDelay <= Duration.zero) {
      return 2;
    }
    final bufferedSec = liveBufferDelay.inMilliseconds / 1000.0;
    // Typical IPTV HLS target segment duration is ~3-4s.
    return (bufferedSec / 3.2).round().clamp(1, 6);
  }

  /// Extracts a ~3.6 second 16 kHz mono float32 PCM window from [streamUrl]
  /// and normalizes speech amplitude for `ggml-org/whisper.cpp`.
  Future<Float32List> sampleStreamWindow(
    String streamUrl, {
    Map<String, String> headers = const {},
    Duration duration = const Duration(milliseconds: 3600),
    Duration? startOffset,
    Duration? liveBufferDelay,
  }) async {
    final trimmed = streamUrl.trim();
    if (trimmed.isEmpty) return Float32List(0);

    // 1. Local WAV file support (e.g. local test/media file).
    if (!trimmed.contains('://') && trimmed.toLowerCase().endsWith('.wav')) {
      final file = File(trimmed);
      if (await file.exists()) {
        final full = parseWavToFloat32Mono16k(await file.readAsBytes());
        if (startOffset != null && startOffset > Duration.zero) {
          final startSample =
              ((startOffset.inMilliseconds * targetSampleRate) ~/ 1000).clamp(
                0,
                full.length,
              );
          final endSample =
              (startSample +
                      ((duration.inMilliseconds * targetSampleRate) ~/ 1000))
                  .clamp(startSample, full.length);
          return normalizeSpeechPcm(
            Float32List.sublistView(full, startSample, endSample),
          );
        }
        return normalizeSpeechPcm(full);
      }
    }

    final liveStartSegments = computeLiveStartSegments(liveBufferDelay);

    // 2. Primary cross-platform in-app libmpv (`ao=pcm`) extractor.
    final mpvSamples = await _sampleWithBundledMpv(
      trimmed,
      headers: headers,
      duration: duration,
      startOffset: startOffset,
      hlsLiveStartSegments: liveStartSegments,
    );
    if (mpvSamples.isNotEmpty) {
      return normalizeSpeechPcm(mpvSamples);
    }

    // Resolve HLS media/audio segment target for segment-level fallbacks.
    final lagSegments =
        liveBufferDelay != null && liveBufferDelay > Duration.zero
        ? (liveStartSegments - 1).clamp(0, 4)
        : 0;
    final resolvedTarget = startOffset != null
        ? trimmed
        : await resolveLiveAudioTarget(
            trimmed,
            headers: headers,
            liveLagSegments: lagSegments,
          );

    if (resolvedTarget != trimmed) {
      final segMpvSamples = await _sampleWithBundledMpv(
        resolvedTarget,
        headers: headers,
        duration: duration,
      );
      if (segMpvSamples.isNotEmpty) {
        return normalizeSpeechPcm(segMpvSamples);
      }
    }

    // 3. Android MediaExtractor + MediaCodec fallback.
    if (Platform.isAndroid) {
      for (final candidate in <String>[
        resolvedTarget,
        if (resolvedTarget != trimmed) trimmed,
      ]) {
        try {
          final pcmBytes = await _androidAudioChannel
              .invokeMethod<Uint8List>('extractPcm16kMono', {
                'url': candidate,
                'headers': headers,
                'durationMs': duration.inMilliseconds,
                if (startOffset != null)
                  'startOffsetMs': startOffset.inMilliseconds,
              })
              .timeout(const Duration(seconds: 9));
          if (pcmBytes != null && pcmBytes.length >= 1600) {
            return normalizeSpeechPcm(pcm16LeToFloat32(pcmBytes));
          }
        } catch (_) {}
      }
    }

    // 4. Desktop FFmpeg 16 kHz s16le pipe fallback (not spawned on sandboxed macOS).
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      final ffmpegBin = await _findFfmpegExecutable();
      if (ffmpegBin != null) {
        for (final candidate in <String>[
          resolvedTarget,
          if (resolvedTarget != trimmed) trimmed,
        ]) {
          final pcm = await _sampleWithFfmpeg(
            ffmpegBin: ffmpegBin,
            targetUrl: candidate,
            headers: headers,
            duration: duration,
            startOffset: candidate == trimmed ? startOffset : null,
          );
          if (pcm.isNotEmpty) {
            return normalizeSpeechPcm(pcm);
          }
        }
      }
    }

    // 5. Direct HTTP WAV stream fallback.
    if (resolvedTarget.toLowerCase().endsWith('.wav')) {
      final bytes = await _httpFetchBytes(resolvedTarget, headers: headers);
      if (bytes != null) {
        return normalizeSpeechPcm(parseWavToFloat32Mono16k(bytes));
      }
    }

    return Float32List(0);
  }

  Future<Float32List> _sampleWithBundledMpv(
    String targetUrl, {
    required Map<String, String> headers,
    required Duration duration,
    Duration? startOffset,
    int? hlsLiveStartSegments,
  }) async {
    try {
      final wavPath = await _nextTempWavPath();
      final wavBytes = await MpvPcmSampler.sampleWav16kMono(
        targetUrl,
        headers: headers,
        outputWavPath: wavPath,
        duration: duration,
        startOffset: startOffset,
        hlsLiveStartSegments: hlsLiveStartSegments,
        userAgent: kAppUserAgent,
      );
      if (wavBytes.isEmpty) return Float32List(0);
      return parseWavToFloat32Mono16k(wavBytes);
    } catch (_) {
      return Float32List(0);
    }
  }

  static String? _extractQuotedAttribute(String tagLine, String attrName) {
    final pattern = RegExp('$attrName="([^"]+)"', caseSensitive: false);
    return pattern.firstMatch(tagLine)?.group(1);
  }

  /// Resolves an HLS Master or Media playlist URL to a live-edge decodable
  /// audio target:
  /// - Prefers dedicated `#EXT-X-MEDIA:TYPE=AUDIO` renditions when present so
  ///   demuxed HLS streams never select a video-only segment.
  /// - Preserves the media playlist URL when `#EXT-X-KEY` encryption or
  ///   `#EXT-X-MAP` fMP4 initialization segments are present so demuxers have
  ///   full decryption/init context.
  /// - Advances strictly forward in chronological segment order (using
  ///   `#EXT-X-MEDIA-SEQUENCE` and last sampled segment position) so consecutive
  ///   live calls never walk backward or skip intermediate segments.
  Future<String> resolveLiveAudioTarget(
    String url, {
    required Map<String, String> headers,
    int liveLagSegments = 0,
    int depth = 0,
  }) async {
    if (depth > 3) return url;
    final baseUri = Uri.tryParse(url);
    if (baseUri == null ||
        (!baseUri.isScheme('http') && !baseUri.isScheme('https'))) {
      return url;
    }

    final lowerPath = baseUri.path.toLowerCase();
    const nonPlaylistExts = <String>[
      '.ts',
      '.aac',
      '.mp3',
      '.mp4',
      '.m4a',
      '.m4s',
      '.mkv',
      '.flv',
      '.wav',
      '.ogg',
      '.opus',
    ];
    if (nonPlaylistExts.any(lowerPath.endsWith)) {
      return url;
    }

    final bodyBytes = await _httpFetchBytes(
      url,
      headers: headers,
      maxBytes: lowerPath.contains('m3u') ? 262144 : 32768,
    );
    if (bodyBytes == null || bodyBytes.isEmpty) return url;
    final text = utf8.decode(bodyBytes, allowMalformed: true);
    if (!text.contains('#EXTM3U')) return url;

    final lines = const LineSplitter()
        .convert(text)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    // 1. Check dedicated #EXT-X-MEDIA:TYPE=AUDIO renditions first.
    String? bestAudioUri;
    var bestAudioRank = -1;
    for (final line in lines) {
      if (line.startsWith('#EXT-X-MEDIA:') &&
          line.toUpperCase().contains('TYPE=AUDIO')) {
        final uriAttr = _extractQuotedAttribute(line, 'URI');
        if (uriAttr == null || uriAttr.isEmpty) continue;
        final upper = line.toUpperCase();
        final rank = upper.contains('DEFAULT=YES')
            ? 2
            : (upper.contains('AUTOSELECT=YES') ? 1 : 0);
        if (rank > bestAudioRank) {
          bestAudioRank = rank;
          bestAudioUri = baseUri.resolve(uriAttr).toString();
        }
      }
    }
    if (bestAudioUri != null) {
      return resolveLiveAudioTarget(
        bestAudioUri,
        headers: headers,
        liveLagSegments: liveLagSegments,
        depth: depth + 1,
      );
    }

    // 2. Master playlist -> follow the first playable variant playlist.
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('#EXT-X-STREAM-INF')) {
        for (var j = i + 1; j < lines.length; j++) {
          if (!lines[j].startsWith('#')) {
            final childUrl = baseUri.resolve(lines[j]).toString();
            return resolveLiveAudioTarget(
              childUrl,
              headers: headers,
              liveLagSegments: liveLagSegments,
              depth: depth + 1,
            );
          }
        }
      }
    }

    // 3. If segments require #EXT-X-KEY decryption or #EXT-X-MAP init box,
    // return the media playlist URL intact so the demuxer retains headers/keys.
    final needsPlaylistContext = lines.any(
      (l) =>
          (l.startsWith('#EXT-X-KEY:') && !l.contains('METHOD=NONE')) ||
          l.startsWith('#EXT-X-MAP:'),
    );
    if (needsPlaylistContext) {
      return url;
    }

    // 4. Plain TS/AAC media playlist -> advance strictly chronologically.
    int? mediaSeqBase;
    final mediaSegments = <String>[];
    for (final line in lines) {
      if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        mediaSeqBase = int.tryParse(
          line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim(),
        );
      } else if (!line.startsWith('#')) {
        mediaSegments.add(baseUri.resolve(line).toString());
      }
    }
    if (mediaSegments.isEmpty) return url;

    int chosenIdx;
    if (mediaSeqBase != null && _lastSampledSequence != null) {
      final targetSeq = _lastSampledSequence! + 1;
      final relIdx = targetSeq - mediaSeqBase;
      if (relIdx >= 0 && relIdx < mediaSegments.length) {
        chosenIdx = relIdx;
      } else if (relIdx < 0) {
        // Playlist rolled ahead past our last sequence: resume from earliest
        // segment in the active live tail so we don't jump straight to the future.
        chosenIdx = (mediaSegments.length - 3).clamp(
          0,
          mediaSegments.length - 1,
        );
      } else {
        // Playlist has not rolled a new segment yet: hold at current live tail.
        chosenIdx = mediaSegments.length - 1;
      }
    } else if (_lastSampledSegment != null) {
      final lastIdx = mediaSegments.indexOf(_lastSampledSegment!);
      if (lastIdx >= 0 && lastIdx + 1 < mediaSegments.length) {
        chosenIdx = lastIdx + 1;
      } else if (lastIdx == mediaSegments.length - 1) {
        chosenIdx = lastIdx;
      } else {
        // Previous segment scrolled out of playlist window; pick first unseen in tail.
        final tailStart = (mediaSegments.length - 3).clamp(
          0,
          mediaSegments.length - 1,
        );
        chosenIdx = mediaSegments.length - 1;
        for (var i = tailStart; i < mediaSegments.length; i++) {
          if (!_seenSegments.contains(mediaSegments[i])) {
            chosenIdx = i;
            break;
          }
        }
      }
    } else {
      // Initial segment anchor: align with requested live lag (default 0 = live edge).
      final lag = liveLagSegments.clamp(0, mediaSegments.length - 1);
      chosenIdx = mediaSegments.length - 1 - lag;
    }

    final chosen = mediaSegments[chosenIdx];
    _lastSampledSegment = chosen;
    if (mediaSeqBase != null) {
      _lastSampledSequence = mediaSeqBase + chosenIdx;
    }
    _seenSegments.add(chosen);
    if (_seenSegments.length > 64) {
      _seenSegments.remove(_seenSegments.first);
    }
    return chosen;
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
      req.headers.set(HttpHeaders.userAgentHeader, kAppUserAgent);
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
    String? exeDir;
    try {
      final resolved = Platform.resolvedExecutable;
      if (resolved.isNotEmpty) {
        exeDir = File(resolved).parent.path;
      }
    } catch (_) {}
    final candidates = <String>[
      if (Platform.isWindows) ...[
        if (exeDir != null) '$exeDir\\ffmpeg.exe',
        'ffmpeg.exe',
      ] else ...[
        if (exeDir != null) '$exeDir/ffmpeg',
        'ffmpeg',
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
    Duration? startOffset,
  }) async {
    final sec = (duration.inMilliseconds / 1000.0).clamp(1.5, 10.0);
    final args = <String>['-nostdin', '-hide_banner', '-loglevel', 'error'];
    if (targetUrl.startsWith('http://') || targetUrl.startsWith('https://')) {
      final effectiveHeaders = <String, String>{...headers};
      final hasUa = effectiveHeaders.keys.any(
        (k) => k.toLowerCase() == 'user-agent',
      );
      if (!hasUa) {
        effectiveHeaders['User-Agent'] = kAppUserAgent;
      }
      final headerBlock = effectiveHeaders.entries
          .map((e) => '${e.key}: ${e.value}\r\n')
          .join();
      args.addAll(['-headers', headerBlock]);
    }
    if (startOffset != null && startOffset > Duration.zero) {
      args.addAll([
        '-ss',
        (startOffset.inMilliseconds / 1000.0).toStringAsFixed(2),
      ]);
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
