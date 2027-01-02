import 'dart:async';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/mini_player_overlay.dart';
import 'package:xplayer/presentation/widgets/player_error_overlay.dart';
import 'package:xplayer/providers/global_provider.dart';
import 'package:xplayer/providers/mini_player_controller.dart';
import 'package:xplayer/services/player/buffer_profile.dart';
import 'package:xplayer/services/player/playback_error_classifier.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/services/whisper/whisper_audio_sampler.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/services/whisper/whisper_ffi.dart';
import 'package:xplayer/shared/build_flags.dart';
import 'package:xplayer/shared/theme/app_theme.dart';
import 'package:xplayer_player/playback.dart'
    show PlaybackConfiguration, PlaybackSource, prepareHlsStartup;

class _FakeGlobalProvider extends GlobalProvider {
  _FakeGlobalProvider({required this.tv, required this.mobile});

  final bool tv;
  final bool mobile;

  @override
  Future<void> loadDeviceInfo() async {}

  @override
  bool get isTV => tv;

  @override
  bool get isMobile => mobile;
}

class _FakeLiveBackend implements XPlayerBackend {
  final ValueNotifier<XPlayerValue> _notifier = ValueNotifier<XPlayerValue>(
    const XPlayerValue(
      isInitialized: true,
      isPlaying: true,
      size: Size(1920, 1080),
    ),
  );

  Rect? lastBounds;

  @override
  ValueListenable<XPlayerValue> get notifier => _notifier;

  @override
  ValueListenable<Map<String, dynamic>>? get diagnostics => null;

  @override
  Future<void> initialize(
    String url, {
    Map<String, String> headers = const {},
  }) async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<List<AudioTrack>> getAudioTracks() async => const [];

  @override
  Future<void> selectAudioTrack(String id) async {}

  @override
  Future<void> setSurfaceBounds(Rect? rect, double devicePixelRatio) async {
    lastBounds = rect;
  }

  @override
  Widget buildView() => Container(key: const ValueKey('live_video_surface'));

  @override
  Future<void> dispose() async {
    _notifier.dispose();
  }
}

Widget _wrapWithL10n({
  required Widget child,
  Locale locale = const Locale('en'),
  GlobalProvider? globalProvider,
  MiniPlayerController? miniController,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<GlobalProvider>.value(
        value: globalProvider ?? _FakeGlobalProvider(tv: false, mobile: true),
      ),
      ChangeNotifierProvider<MiniPlayerController>.value(
        value: miniController ?? MiniPlayerController(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      locale: locale,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Stack(children: [child])),
    ),
  );
}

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

  group('v2.8.5 speech-to-text sync, overlap & missing-segment fixes', () {
    test(
      'short-frame VAD detects brief utterances in mostly silent windows and normalization resists click transients',
      () {
        expect(kAppVersion, '2.8.5');
        expect(kAppUserAgent, 'XPlayer/2.8.5');

        // 3.6s window where only 0.35s contains quiet speech (-32 dBFS) and 3.25s is silence.
        final window = Float32List(16000 * 3 + 9600);
        for (var i = 8000; i < 8000 + 5600; i++) {
          window[i] = 0.025 * math.sin(2 * math.pi * 240 * i / 16000);
        }
        // Inject a single 2-sample loud click transient (0.92) elsewhere.
        window[2000] = 0.92;
        window[2001] = -0.92;

        expect(WhisperAudioSampler.hasAudibleSpeechEnergy(window), isTrue);
        final normalized = WhisperAudioSampler.normalizeSpeechPcm(window);

        // Verify quiet speech region was boosted strongly despite the isolated click.
        var speechPeak = 0.0;
        for (var i = 8000; i < 8000 + 5600; i++) {
          if (normalized[i].abs() > speechPeak) {
            speechPeak = normalized[i].abs();
          }
        }
        expect(speechPeak, greaterThan(0.35));
        for (final s in normalized) {
          expect(s.abs(), lessThanOrEqualTo(0.96));
        }
      },
    );

    test(
      'HLS live audio target advances strictly forward chronologically without backward jumps or skipped segments',
      () async {
        var playlistPhase = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) {
          req.response.headers.contentType = ContentType(
            'application',
            'vnd.apple.mpegurl',
          );
          if (playlistPhase == 0) {
            req.response.write(
              '#EXTM3U\n'
              '#EXT-X-MEDIA-SEQUENCE:100\n'
              '#EXTINF:3.0,\nseg_100.ts\n'
              '#EXTINF:3.0,\nseg_101.ts\n'
              '#EXTINF:3.0,\nseg_102.ts\n',
            );
          } else {
            req.response.write(
              '#EXTM3U\n'
              '#EXT-X-MEDIA-SEQUENCE:101\n'
              '#EXTINF:3.0,\nseg_101.ts\n'
              '#EXTINF:3.0,\nseg_102.ts\n'
              '#EXTINF:3.0,\nseg_103.ts\n'
              '#EXTINF:3.0,\nseg_104.ts\n',
            );
          }
          req.response.close();
        });

        final base = 'http://127.0.0.1:${server.port}';
        final sampler = WhisperAudioSampler();

        // Start 1 segment behind live edge to match buffered video playout -> seg_101.
        final s1 = await sampler.resolveLiveAudioTarget(
          '$base/live.m3u8',
          headers: const {},
          liveLagSegments: 1,
        );
        expect(s1, '$base/seg_101.ts');

        // Next call advances chronologically to seg_102 (never backwards to seg_100).
        final s2 = await sampler.resolveLiveAudioTarget(
          '$base/live.m3u8',
          headers: const {},
          liveLagSegments: 1,
        );
        expect(s2, '$base/seg_102.ts');

        // Playlist rolls two new segments (103, 104); next calls advance 103 -> 104 without skipping 103!
        playlistPhase = 1;
        final s3 = await sampler.resolveLiveAudioTarget(
          '$base/live.m3u8',
          headers: const {},
          liveLagSegments: 1,
        );
        expect(s3, '$base/seg_103.ts');

        final s4 = await sampler.resolveLiveAudioTarget(
          '$base/live.m3u8',
          headers: const {},
          liveLagSegments: 1,
        );
        expect(s4, '$base/seg_104.ts');
      },
    );

    test(
      'deduplicateOverlap strips repeated boundary words in Latin and CJK scripts and parseWhisperTimedSegments decodes bridge output',
      () {
        expect(
          WhisperController.deduplicateOverlap(
            'Welcome to the evening',
            'the evening news from Tokyo.',
          ),
          'news from Tokyo.',
        );
        expect(
          WhisperController.deduplicateOverlap('今晚关注国际新闻', '国际新闻最新直播报道'),
          '最新直播报道',
        );
        expect(
          WhisperController.deduplicateOverlap(
            'Exact duplicate line',
            'Exact duplicate line',
          ),
          isEmpty,
        );

        final segs = parseWhisperTimedSegments(
          '0\t1450\tFirst sentence here.\n1520\t3100\tSecond sentence follows.\n',
        );
        expect(segs.length, 2);
        expect(segs[0].startMs, 0);
        expect(segs[0].endMs, 1450);
        expect(segs[0].text, 'First sentence here.');
        expect(segs[1].startMs, 1520);
        expect(segs[1].text, 'Second sentence follows.');

        final ciLib = File('/tmp/whisper_ci/libxplayer_whisper.so');
        if (ciLib.existsSync()) {
          final dylib = DynamicLibrary.open(ciLib.path);
          expect(
            () => dylib.lookup('xplayer_whisper_transcribe_timed'),
            returnsNormally,
          );
        }
      },
    );

    test(
      'WhisperController schedules future VOD cues in sync with media clock and flushes on seek',
      () async {
        var mediaPos = const Duration(milliseconds: 1000);
        final controller = WhisperController(
          loopInterval: const Duration(seconds: 10),
          playbackSyncProvider: () => WhisperPlaybackSyncSnapshot(
            position: mediaPos,
            duration: const Duration(minutes: 10),
            isPlaying: true,
            isBuffering: false,
          ),
          samplerOverride: (_, __) async => Float32List(16000 * 3),
          transcribeOverride:
              ({
                required samples,
                required language,
                required translateToEnglish,
                required modelId,
                required serverUrl,
              }) async {
                return const WhisperTranscriptionResult(
                  text: 'Now speaking Future phrase',
                  detectedLanguage: 'en',
                  segments: [
                    WhisperTimedSegment(
                      startMs: 0,
                      endMs: 900,
                      text: 'Now speaking',
                    ),
                    WhisperTimedSegment(
                      startMs: 1200,
                      endMs: 2400,
                      text: 'Future phrase',
                    ),
                  ],
                );
              },
        );
        addTearDown(controller.dispose);

        await controller.start(streamUrl: 'https://example.com/vod.mp4');
        await Future<void>.delayed(const Duration(milliseconds: 60));

        // At mediaPos = 1000ms, cue 1 (1000..1900ms) is active immediately;
        // cue 2 (2200..3400ms) must NOT be displayed prematurely.
        expect(controller.currentCaption, 'Now speaking');

        // Advance media clock past 2200ms -> cue 2 appears in sync.
        mediaPos = const Duration(milliseconds: 2300);
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(controller.currentCaption, 'Future phrase');

        // Seek discontinuity clears stale caption immediately.
        controller.notifyPlaybackDiscontinuity();
        expect(controller.currentCaption, isEmpty);
      },
    );
  });

  group('v2.8.5 Android mobile pop-up view video-only restriction', () {
    testWidgets(
      'Android mobile MiniPlayerOverlay displays only live video surface without header bar or buttons',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        final mini = MiniPlayerController();
        final backend = _FakeLiveBackend();
        try {
          mini.enterMini(
            backend,
            Channel(
              id: 'live1',
              name: 'Live One',
              source: [
                Source(
                  title: 'Live',
                  link: 'https://example.com/live.m3u8',
                  groupTitle: 'News',
                  attributes: const {},
                  duration: -1,
                ),
              ],
            ),
            const [],
          );

          await tester.pumpWidget(
            _wrapWithL10n(
              globalProvider: _FakeGlobalProvider(tv: false, mobile: true),
              miniController: mini,
              child: const MiniPlayerOverlay(),
            ),
          );
          await tester.pump();

          expect(
            find.byKey(const ValueKey('live_video_surface')),
            findsOneWidget,
          );
          expect(find.byIcon(Icons.open_in_full), findsNothing);
          expect(find.byIcon(Icons.close), findsNothing);

          const screen = Size(400, 800);
          final card = miniCardRect(screen, EdgeInsets.zero, videoOnly: true);
          final video = miniVideoRect(screen, EdgeInsets.zero, videoOnly: true);
          expect(card, equals(video));
          expect(card.height, closeTo(card.width * 9 / 16, 0.001));

          // Eligibility helper allows live streams with video and rejects VOD files.
          expect(
            isLiveVideoContent(
              url: 'https://example.com/live.m3u8',
              value: backend.notifier.value,
            ),
            isTrue,
          );
          expect(
            isLiveVideoContent(
              url: 'https://example.com/movie.mp4',
              value: backend.notifier.value,
            ),
            isFalse,
          );

          await mini.close();
          await tester.pumpWidget(const SizedBox.shrink());
        } finally {
          mini.dispose();
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  group('v2.8.5 player error prompts, Refresh & Detailed Info buttons', () {
    test(
      'PlaybackErrorClassifier classifies all 6 requested failure situations',
      () {
        expect(
          PlaybackErrorClassifier.classify(
            errorDescription: 'HTTP 403: Server returned 403 Forbidden',
            url: 'https://example.com/live.m3u8',
          ).kind,
          PlaybackFailureKind.permissionDenied,
        );
        expect(
          PlaybackErrorClassifier.classify(
            errorDescription: 'HTTP 410: Gone',
            url: 'https://example.com/live.m3u8',
          ).kind,
          PlaybackFailureKind.sourceExpired,
        );
        expect(
          PlaybackErrorClassifier.classify(
            httpStatus: 403,
            url: 'https://example.com/live.m3u8?token=abc&expires=1700000000',
          ).kind,
          PlaybackFailureKind.sourceExpired,
        );
        expect(
          PlaybackErrorClassifier.classify(
            errorDescription: 'HTTP 405: Method Not Allowed',
          ).kind,
          PlaybackFailureKind.unsupportedMethod,
        );
        expect(
          PlaybackErrorClassifier.classify(
            errorDescription: 'HTTP 429: Too Many Requests',
          ).kind,
          PlaybackFailureKind.rateLimited,
        );
        expect(
          PlaybackErrorClassifier.classify(
            errorDescription: 'HTTP 502: Bad Gateway',
          ).kind,
          PlaybackFailureKind.originServerError,
        );
        expect(
          PlaybackErrorClassifier.classify(
            errorDescription: 'SocketException: Connection reset by peer',
          ).kind,
          PlaybackFailureKind.timeoutOrReset,
        );
      },
    );

    testWidgets(
      'PlayerErrorOverlay renders situation prompt, triggers Refresh, and opens Detailed Info dialog',
      (tester) async {
        var refreshed = 0;
        final diagnosis = PlaybackErrorClassifier.classify(
          httpStatus: 429,
          errorDescription: 'HTTP 429: Too Many Requests',
          url: 'https://cdn.example.com/ch1.m3u8',
        );

        await tester.pumpWidget(
          _wrapWithL10n(
            child: PlayerErrorOverlay(
              channelTitle: 'Sports HD',
              sourceUrl: 'https://cdn.example.com/ch1.m3u8',
              diagnosis: diagnosis,
              engineName: 'mediaKit',
              streamFormat: 'HLS',
              retryCount: 1,
              hasMultipleSources: false,
              onRefresh: () => refreshed++,
              onBack: () {},
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Excessive Request Frequency'), findsOneWidget);
        expect(find.text('HTTP 429'), findsOneWidget);
        expect(find.text('Refresh'), findsOneWidget);
        expect(find.text('Detailed Info'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('player_error_refresh_btn')),
        );
        await tester.pump();
        expect(refreshed, 1);

        await tester.tap(
          find.byKey(const ValueKey('player_error_details_btn')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Playback Error Details'), findsOneWidget);
        expect(find.text('mediaKit'), findsOneWidget);
        expect(find.text('https://cdn.example.com/ch1.m3u8'), findsOneWidget);
      },
    );
  });

  group('v2.8.5 weak-network loading speed, smoothness & stability', () {
    test(
      'weak-network BufferProfile, PlaybackConfiguration, and slow-manifest HLS selection adapt cleanly',
      () async {
        expect(
          BufferProfile.forUrl('https://example.com/live.m3u8'),
          BufferProfile.live,
        );
        final weak = BufferProfile.forUrl(
          'https://example.com/live.m3u8',
          weakNetwork: true,
        );
        expect(weak, BufferProfile.weakLive);
        expect(weak.playbackMs, lessThan(BufferProfile.live.playbackMs));
        expect(weak.maxMs, greaterThan(BufferProfile.live.maxMs));

        const cfg = PlaybackConfiguration(weakNetworkMode: true);
        expect(cfg.nativeNetworkProperties['cache'], 'yes');
        expect(cfg.nativeNetworkProperties['cache-pause-initial'], 'no');
        expect(cfg.nativeNetworkProperties['cache-secs'], '30');

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((req) async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          req.response.write(
            '#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=3840x2160\n4k.m3u8\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080\n1080p.m3u8\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=900000,RESOLUTION=1280x720\n720p.m3u8\n',
          );
          await req.response.close();
        });

        final src = PlaybackSource.parse(
          'http://127.0.0.1:${server.port}/master.m3u8',
        );
        final adapted = await prepareHlsStartup(
          src,
          slowNetworkThreshold: const Duration(milliseconds: 40),
        );
        expect(adapted.url, endsWith('/720p.m3u8'));
      },
    );
  });
}
