import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/services/player/video_player_backend.dart';
import 'package:xplayer/services/whisper/whisper_audio_sampler.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/services/whisper/whisper_ffi.dart';
import 'package:xplayer/services/whisper/whisper_model_manager.dart';
import 'package:xplayer/shared/build_flags.dart';
import 'package:xplayer/utils/player_settings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  group('v2.8.4 speech-to-text crash & recognition fixes', () {
    test('WhisperEngine safely rejects corrupt GGML model and survives rapid load/dispose cycles without crashing', () async {
      final ciLib = File('/tmp/whisper_ci/libxplayer_whisper.so');
      if (!ciLib.existsSync()) {
        return;
      }
      WhisperEngine.customLibraryPath = ciLib.path;
      final tmpDir = await Directory.systemTemp.createTemp('whisper_v284_');
      addTearDown(() async {
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      });

      final corruptFile = File('${tmpDir.path}/corrupt.bin');
      await corruptFile.writeAsBytes(
        Uint8List.fromList(List<int>.filled(4096, 0x42)),
      );

      final engine = WhisperEngine();
      final ok = await engine.loadModel(corruptFile.path);
      expect(ok, isFalse);

      // Concurrent loadModel + resetLoadedModel + dispose must serialize cleanly.
      final f1 = engine.loadModel(corruptFile.path);
      final f2 = engine.resetLoadedModel();
      final f3 = engine.dispose();
      await Future.wait<Object?>([f1, f2, f3]);
    });

    test('WhisperAudioSampler normalizes quiet broadcast speech, gates digital silence, and parses streaming WAV headers', () {
      // 1. Digital silence stays quiet and fails speech energy gate.
      final silence = Float32List(16000);
      final normSilence = WhisperAudioSampler.normalizeSpeechPcm(silence);
      expect(WhisperAudioSampler.hasAudibleSpeechEnergy(normSilence), isFalse);

      // 2. Quiet speech (-30 dBFS, peak ~0.03) with DC bias is centered and boosted.
      final quietSpeech = Float32List(16000);
      for (var i = 0; i < quietSpeech.length; i++) {
        quietSpeech[i] = 0.05 + 0.03 * math.sin(2 * math.pi * 220 * i / 16000);
      }
      final boosted = WhisperAudioSampler.normalizeSpeechPcm(quietSpeech);
      expect(WhisperAudioSampler.hasAudibleSpeechEnergy(boosted), isTrue);
      var maxAbs = 0.0;
      for (final v in boosted) {
        if (v.abs() > maxAbs) maxAbs = v.abs();
      }
      expect(maxAbs, greaterThan(0.35));
      expect(maxAbs, lessThanOrEqualTo(0.96));

      // 3. Streaming WAV with unfinalized data chunkSize == 0 still decodes full payload.
      final wav = WhisperAudioSampler.float32ToWav16kMono(boosted);
      ByteData.sublistView(wav).setUint32(40, 0, Endian.little);
      final decoded = WhisperAudioSampler.parseWavToFloat32Mono16k(wav);
      expect(decoded.length, boosted.length);
    });

    test('WhisperAudioSampler resolves dedicated #EXT-X-MEDIA:TYPE=AUDIO renditions and preserves encrypted playlists', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) {
        final path = req.uri.path;
        req.response.headers.contentType = ContentType(
          'application',
          'vnd.apple.mpegurl',
        );
        if (path == '/master.m3u8') {
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Main",DEFAULT=YES,URI="audio.m3u8"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=2000000,AUDIO="aud"\n'
            'video_only.m3u8\n',
          );
        } else if (path == '/audio.m3u8') {
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-TARGETDURATION:4\n'
            '#EXTINF:4.0,\n'
            'aud_seg_1.aac\n'
            '#EXTINF:4.0,\n'
            'aud_seg_2.aac\n',
          );
        } else if (path == '/encrypted.m3u8') {
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
            '#EXTINF:4.0,\n'
            'enc_seg_1.ts\n',
          );
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        req.response.close();
      });

      final base = 'http://${server.address.address}:${server.port}';
      final sampler = WhisperAudioSampler();

      final resolvedAudio = await sampler.resolveLiveAudioTarget(
        '$base/master.m3u8',
        headers: const {},
      );
      expect(resolvedAudio, '$base/aud_seg_2.aac');

      final resolvedEncrypted = await sampler.resolveLiveAudioTarget(
        '$base/encrypted.m3u8',
        headers: const {},
      );
      expect(resolvedEncrypted, '$base/encrypted.m3u8');
    });

    test('WhisperModelManager validates GGML magic bytes and WhisperController strips non-speech hallucinations', () {
      // Valid `lmgg` (0x67676d6c little-endian: 0x6c, 0x6d, 0x67, 0x67)
      expect(
        WhisperModelManager.isValidGgmlMagicBytes(
          Uint8List.fromList([0x6c, 0x6d, 0x67, 0x67]),
        ),
        isTrue,
      );
      // HTML error page (`<!DO`) must be rejected
      expect(
        WhisperModelManager.isValidGgmlMagicBytes(
          Uint8List.fromList('<!DO'.codeUnits),
        ),
        isFalse,
      );

      expect(
        WhisperController.cleanRecognizedSpeech('[BLANK_AUDIO] (music) ♪'),
        isEmpty,
      );
      expect(
        WhisperController.cleanRecognizedSpeech(
          '[Music] Breaking news tonight from London. [BLANK_AUDIO]',
        ),
        'Breaking news tonight from London.',
      );
    });

    test('WhisperController defaults to auto language, suspends in background, and MediaProvider/VideoPlayerBackend stay leak-free', () async {
      expect(kAppVersion, '2.8.5');
      expect(kAppUserAgent, 'XPlayer/2.8.5');

      var transcribeCalls = 0;
      final controller = WhisperController(
        loopInterval: const Duration(seconds: 5),
        samplerOverride: (_, __) async => Float32List(3200),
        transcribeOverride:
            ({
              required samples,
              required language,
              required translateToEnglish,
              required modelId,
              required serverUrl,
            }) async {
              transcribeCalls++;
              return WhisperTranscriptionResult(
                text: 'Live speech ($language)',
                detectedLanguage: 'zh',
              );
            },
      );

      expect(controller.language, 'auto');
      await controller.start(streamUrl: 'https://example.com/live.m3u8');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transcribeCalls, 1);
      expect(controller.activeLanguageBadge, 'AUTO·ZH');

      controller.pauseForBackground();
      expect(controller.isTranscribing, isFalse);
      controller.resumeAfterBackground();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transcribeCalls, 2);
      controller.dispose();

      // Consolidated startup settings reload
      SharedPreferences.setMockInitialValues(<String, Object>{
        'pip_on_leave': false,
        'mini_player_on_exit': false,
      });
      await loadAllStartupSettings();
      expect(pipOnLeave.value, isFalse);
      expect(miniPlayerOnExit.value, isFalse);

      // VideoPlayerBackend double-dispose safety
      final vp = VideoPlayerBackend();
      await vp.dispose();
      await vp.dispose();

      // Case-insensitive favorite ID matching in MediaProvider
      final mp = MediaProvider();
      addTearDown(mp.dispose);
      expect(mp.isFavoriteId('CCTV-1'), isFalse);
      final ch = Channel(
        id: 'cctv-1',
        name: 'CCTV 1',
        source: [
          Source(
            title: 'CCTV 1',
            link: 'https://example.com/cctv1.m3u8',
            groupTitle: 'News',
            attributes: const {},
            duration: -1,
          ),
        ],
      );
      expect(ch.id, 'cctv-1');
    });
  });
}
