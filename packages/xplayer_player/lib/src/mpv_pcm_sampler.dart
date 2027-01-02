import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:media_kit/media_kit.dart' as mk;

import 'playback_source.dart';

/// Headless in-process 16 kHz mono 16-bit PCM WAV extractor powered by the
/// bundled `libmpv` runtime (`ao=pcm`, `vid=no`, `vo=null`).
///
/// Works across Android, Windows, macOS (including inside App Sandbox), Linux,
/// and iOS without requiring any external `ffmpeg` executable or touching the
/// active hardware audio output / system audio session.
class MpvPcmSampler {
  const MpvPcmSampler._();

  static const List<String> _protocols = [
    'file',
    'tcp',
    'tls',
    'http',
    'https',
    'crypto',
    'data',
    'udp',
    'rtp',
    'rtsp',
    'rtmp',
    'rtmps',
  ];

  static Future<Uint8List> sampleWav16kMono(
    String url, {
    Map<String, String> headers = const {},
    required String outputWavPath,
    Duration duration = const Duration(milliseconds: 3600),
    Duration? startOffset,
    int? hlsLiveStartSegments,
    String userAgent = 'XPlayer/2.8.5',
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return Uint8List(0);

    final outFile = File(outputWavPath);
    try {
      if (await outFile.exists()) {
        await outFile.delete();
      }
    } catch (_) {}

    mk.Player? player;
    final subscriptions = <StreamSubscription<dynamic>>[];
    Timer? pollTimer;

    try {
      mk.MediaKit.ensureInitialized();
      final source = PlaybackSource.parse(trimmed, headers: headers);
      final effectiveHeaders = <String, String>{...source.headers};
      final hasUa = effectiveHeaders.keys.any(
        (k) => k.toLowerCase() == 'user-agent',
      );
      if (!hasUa) {
        effectiveHeaders['User-Agent'] = userAgent;
      }

      player = mk.Player(
        configuration: const mk.PlayerConfiguration(
          title: 'XPlayer STT',
          muted: false,
          logLevel: mk.MPVLogLevel.error,
          protocolWhitelist: _protocols,
        ),
      );

      final native = player.platform;
      if (native is! mk.NativePlayer) {
        return Uint8List(0);
      }

      final windowSec = (duration.inMilliseconds / 1000.0).clamp(1.2, 12.0);
      final targetPcmBytes = 44 + (16000 * 2 * windowSec).round();

      await native.setProperty('vid', 'no');
      await native.setProperty('sid', 'no');
      await native.setProperty('vo', 'null');
      await native.setProperty('volume', '100');
      await native.setProperty('mute', 'no');
      await native.setProperty('cache-on-disk', 'no');
      await native.setProperty('network-timeout', '7');
      await native.setProperty('demuxer-lavf-probesize', '262144');
      await native.setProperty('demuxer-lavf-analyzeduration', '1');
      await native.setProperty('audio-pitch-correction', 'no');
      if (startOffset != null && startOffset > Duration.zero) {
        final offsetSec = startOffset.inMilliseconds / 1000.0;
        await native.setProperty('start', '+${offsetSec.toStringAsFixed(2)}');
      }
      await native.setProperty('length', windowSec.toStringAsFixed(2));
      await native.setProperty('audio-channels', 'mono');
      await native.setProperty('audio-samplerate', '16000');
      await native.setProperty('audio-format', 's16');
      await native.setProperty('ao-pcm-waveheader', 'yes');
      await native.setProperty('ao-pcm-append', 'no');
      await native.setProperty('ao-pcm-file', outputWavPath);
      await native.setProperty('ao', 'pcm');

      final scheme = Uri.tryParse(source.url)?.scheme.toLowerCase() ?? '';
      if (source.format == StreamFormat.hls &&
          startOffset == null &&
          (scheme == 'http' || scheme == 'https')) {
        final liveIndex = (hlsLiveStartSegments ?? 2).clamp(1, 6);
        try {
          await native.command([
            'change-list',
            'demuxer-lavf-o',
            'append',
            'live_start_index=-$liveIndex',
          ]);
        } catch (_) {}
      }

      final done = Completer<void>();
      var sawAudioActivity = false;

      subscriptions.add(
        player.stream.completed.listen((completed) {
          if (completed && !done.isCompleted) {
            done.complete();
          }
        }),
      );
      subscriptions.add(
        player.stream.audioParams.listen((params) {
          if (params.sampleRate != null && params.sampleRate! > 0) {
            sawAudioActivity = true;
          }
        }),
      );
      subscriptions.add(
        player.stream.error.listen((msg) {
          final lower = msg.toLowerCase();
          final fatalOpen =
              lower.contains('failed to open') ||
              lower.contains('protocol not found') ||
              lower.contains('server returned 4') ||
              lower.contains('server returned 5');
          if (fatalOpen && !sawAudioActivity && !done.isCompleted) {
            done.complete();
          }
        }),
      );

      pollTimer = Timer.periodic(const Duration(milliseconds: 80), (_) {
        if (done.isCompleted) return;
        try {
          if (outFile.existsSync() && outFile.lengthSync() >= targetPcmBytes) {
            done.complete();
          }
        } catch (_) {}
      });

      await player.open(
        mk.Media(source.url, httpHeaders: effectiveHeaders),
        play: true,
      );

      await done.future.timeout(
        duration + const Duration(milliseconds: 4500),
        onTimeout: () {},
      );
    } catch (_) {
      // Handled below after stopping/flushing player.
    } finally {
      pollTimer?.cancel();
      for (final sub in subscriptions) {
        try {
          await sub.cancel();
        } catch (_) {}
      }
      if (player != null) {
        try {
          await player.stop().timeout(const Duration(seconds: 2));
        } catch (_) {}
        try {
          await player.dispose().timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
    }

    try {
      if (await outFile.exists()) {
        final len = await outFile.length();
        if (len > 1644) {
          return await outFile.readAsBytes();
        }
      }
    } catch (_) {
    } finally {
      try {
        if (await outFile.exists()) {
          await outFile.delete();
        }
      } catch (_) {}
    }

    return Uint8List(0);
  }
}
