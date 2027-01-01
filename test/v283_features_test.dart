import 'dart:async';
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
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/screens/home.dart';
import 'package:xplayer/presentation/screens/recently_played_screen.dart';
import 'package:xplayer/presentation/screens/splash.dart';
import 'package:xplayer/presentation/widgets/operation_hint_dialog.dart';
import 'package:xplayer/presentation/widgets/player_actions_widget.dart';
import 'package:xplayer/presentation/widgets/whisper_settings_sheet.dart';
import 'package:xplayer/providers/global_provider.dart';
import 'package:xplayer/providers/locale_provider.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/providers/mini_player_controller.dart';
import 'package:xplayer/providers/remote_provider.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/services/sync/icloud_sync_controller.dart';
import 'package:xplayer/services/whisper/whisper_audio_sampler.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/services/whisper/whisper_ffi.dart';
import 'package:xplayer/shared/theme/app_theme.dart';
import 'package:xplayer_storekit/xplayer_storekit.dart';

class _TestGlobalProvider extends GlobalProvider {
  _TestGlobalProvider({this.tv = false, this.mobile = true});

  final bool tv;
  final bool mobile;

  @override
  Future<void> loadDeviceInfo() async {}

  @override
  bool get isTV => tv;

  @override
  bool get isMobile => mobile;
}

class _TestRemoteProvider extends RemoteProvider {
  @override
  Future<void> startServer({String serviceName = 'XPlayer TV'}) async {}

  @override
  Future<void> stopServer() async {}
}

class _TestMediaProvider extends MediaProvider {
  _TestMediaProvider({
    List<Playlist> playlists = const [],
    List<Channel> channels = const [],
    List<Channel> recent = const [],
    this.initCompleter,
  }) : _playlists = List<Playlist>.from(playlists),
       _channels = List<Channel>.from(channels),
       _recent = List<Channel>.from(recent);

  final List<Playlist> _playlists;
  final List<Channel> _channels;
  final List<Channel> _recent;
  final Completer<void>? initCompleter;
  bool _initializing = false;
  String _query = '';

  @override
  bool get isInitializing => _initializing;

  @override
  List<Playlist> get playlists => _playlists;

  @override
  List<Channel> get channels => _channels;

  @override
  List<Channel> get recentChannels => _recent;

  @override
  String get searchQuery => _query;

  @override
  void setSearchQuery(String q) {
    _query = q;
    notifyListeners();
  }

  @override
  List<Channel> get filteredChannels {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _channels;
    return _channels
        .where(
          (c) =>
              c.id.toLowerCase().contains(q) ||
              c.name.toLowerCase().contains(q),
        )
        .toList();
  }

  @override
  Future<void> clearRecent() async {
    _recent.clear();
    notifyListeners();
  }

  @override
  Future<void> initializeApp() async {
    _initializing = true;
    notifyListeners();
    if (initCompleter != null) {
      await initCompleter!.future;
    }
    _initializing = false;
    notifyListeners();
  }
}

class _FakeBackend extends XPlayerBackend {
  final ValueNotifier<XPlayerValue> _notifier = ValueNotifier<XPlayerValue>(
    const XPlayerValue(
      isInitialized: true,
      isPlaying: true,
      size: Size(1920, 1080),
    ),
  );

  @override
  ValueListenable<XPlayerValue> get notifier => _notifier;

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
  Future<void> dispose() async {
    _notifier.dispose();
  }

  @override
  Widget buildView() => const SizedBox.expand();

  @override
  Future<List<AudioTrack>> getAudioTracks() async => const [];

  @override
  Future<void> selectAudioTrack(String id) async {}

  @override
  Future<void> setSurfaceBounds(Rect? rect, double devicePixelRatio) async {}
}

Channel _makeChannel(String id, String name, {String group = 'News'}) {
  return Channel(
    id: id,
    name: name,
    logo: null,
    source: [
      Source(
        title: name,
        link: 'https://example.com/$id.m3u8',
        groupTitle: group,
        attributes: const {},
        duration: -1,
      ),
    ],
  );
}

Widget _buildTestApp({
  required Widget home,
  MediaProvider? mediaProvider,
  GlobalProvider? globalProvider,
  Locale locale = const Locale('en'),
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<ProMembership>(
        create: (_) => ProMembership(storeBuild: false),
      ),
      ChangeNotifierProvider<MediaProvider>.value(
        value: mediaProvider ?? _TestMediaProvider(),
      ),
      ChangeNotifierProvider<LocaleProvider>(create: (_) => LocaleProvider()),
      ChangeNotifierProvider<IcloudSyncController>(
        create: (_) => IcloudSyncController(),
      ),
      ChangeNotifierProvider<GlobalProvider>.value(
        value: globalProvider ?? _TestGlobalProvider(tv: false, mobile: true),
      ),
      ChangeNotifierProvider<RemoteProvider>(
        create: (_) => _TestRemoteProvider(),
      ),
      ChangeNotifierProvider<MiniPlayerController>(
        create: (_) => MiniPlayerController(),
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
      home: home,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('v2.8.3 features & whisper.cpp integration', () {
    testWidgets(
      'Player controls always include Refresh button and omit left/right swipe hints',
      (tester) async {
        final backend = _FakeBackend();
        addTearDown(backend.dispose);

        var refreshCount = 0;
        await tester.pumpWidget(
          _buildTestApp(
            home: Scaffold(
              body: PlayerActionsWidget(
                backend: backend,
                onPlayPause: (_) {},
                onFavorite: () async {},
                favoriteChannels: const [],
                channel: _makeChannel('bbc', 'BBC World News'),
                onRetryInit: () => refreshCount++,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
        expect(find.text('Refresh'), findsOneWidget);
        await tester.tap(find.byIcon(Icons.refresh_rounded));
        await tester.pump();
        expect(refreshCount, 1);

        await tester.pumpWidget(
          _buildTestApp(home: const Scaffold(body: OperationHintDialog())),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('swipe left'), findsNothing);
        expect(find.textContaining('swipe right'), findsNothing);
      },
    );

    test(
      'whisper.cpp audio WAV round-trip and native FFI bridge version check succeed',
      () {
        final sine = Float32List(1600);
        for (var i = 0; i < sine.length; i++) {
          sine[i] = 0.5 * math.sin(2 * math.pi * 440 * i / 16000);
        }
        final wavBytes = WhisperAudioSampler.float32ToWav16kMono(sine);
        final decoded = WhisperAudioSampler.parseWavToFloat32Mono16k(wavBytes);
        expect(decoded.length, sine.length);
        for (var i = 0; i < 64; i++) {
          expect((decoded[i] - sine[i]).abs(), lessThan(0.001));
        }

        final ciLib = File('/tmp/whisper_ci/libxplayer_whisper.so');
        if (ciLib.existsSync()) {
          WhisperEngine.customLibraryPath = ciLib.path;
          expect(WhisperEngine.isNativeLibraryAvailable, isTrue);
          expect(WhisperEngine.nativeVersion, '1.9.6');
        }
      },
    );

    testWidgets(
      'whisper.cpp player Start/Stop button and language switching update live state',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 900);
        final requestedLangs = <String>[];
        final controller = WhisperController(
          loopInterval: const Duration(seconds: 10),
          samplerOverride: (_, __) async => Float32List(3200),
          transcribeOverride:
              ({
                required samples,
                required language,
                required translateToEnglish,
                required modelId,
                required serverUrl,
              }) async {
                requestedLangs.add(language);
                return WhisperTranscriptionResult(
                  text: 'Hello from whisper.cpp ($language)',
                  detectedLanguage: language == 'auto' ? 'en' : language,
                );
              },
        );
        final backend = _FakeBackend();
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          controller.dispose();
          return backend.dispose();
        });

        await tester.pumpWidget(
          _buildTestApp(
            home: Scaffold(
              body: Column(
                children: [
                  Expanded(
                    child: PlayerActionsWidget(
                      backend: backend,
                      onPlayPause: (_) {},
                      onFavorite: () async {},
                      favoriteChannels: const [],
                      channel: _makeChannel('cnn', 'CNN International'),
                      whisperController: controller,
                      onToggleWhisper: () => controller.toggle(
                        streamUrl: 'https://example.com/live.m3u8',
                      ),
                      showWhisperSettings: () {},
                    ),
                  ),
                  Expanded(
                    child: WhisperSettingsSheet(
                      controller: controller,
                      onToggleStartStop: () => controller.toggle(
                        streamUrl: 'https://example.com/live.m3u8',
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        expect(controller.isEnabled, isFalse);
        final startBtn = find.byIcon(Icons.closed_caption_off_rounded);
        expect(startBtn, findsOneWidget);
        await tester.ensureVisible(startBtn);
        await tester.pump();

        // Tap Start Voice-to-Text in PlayerActionsWidget
        await tester.tap(startBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(controller.isEnabled, isTrue);
        expect(find.byIcon(Icons.closed_caption_rounded), findsWidgets);
        expect(controller.currentCaption, 'Hello from whisper.cpp (en)');
        expect(requestedLangs, contains('en'));

        // Switch language to Chinese (ZH) inside WhisperSettingsSheet
        final zhChip = find.text('中文');
        await tester.ensureVisible(zhChip);
        await tester.pump();
        await tester.tap(zhChip);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(controller.language, 'zh');
        expect(controller.activeLanguageBadge, 'ZH');
        expect(controller.currentCaption, 'Hello from whisper.cpp (zh)');
        expect(requestedLangs.last, 'zh');

        // Stop Voice-to-Text
        final stopBtn = find.text('Stop Voice-to-Text').last;
        await tester.ensureVisible(stopBtn);
        await tester.pump();
        await tester.tap(stopBtn);
        await tester.pump();
        expect(controller.isEnabled, isFalse);
      },
    );

    testWidgets(
      'HomeScreen slide-out search bar expands inline, filters channels live, and collapses',
      (tester) async {
        final mp = _TestMediaProvider(
          playlists: [
            Playlist(id: 1, name: 'Demo', url: 'https://example.com/demo.m3u'),
          ],
          channels: [
            _makeChannel('News-HD', 'Global News'),
            _makeChannel('Sports-4K', 'Live Sports'),
          ],
        );

        await tester.pumpWidget(
          _buildTestApp(
            mediaProvider: mp,
            home: const HomeScreen(storeBuild: true),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('News-HD'), findsOneWidget);
        expect(find.text('Sports-4K'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home_slide_search_input')),
          findsNothing,
        );

        // Tap search icon -> expands inline slide-out search bar (no modal AlertDialog)
        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsNothing);
        expect(
          find.byKey(const ValueKey('home_slide_search_input')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('home_slide_search_input')),
          'Sports',
        );
        await tester.pumpAndSettle();

        expect(mp.searchQuery, 'Sports');
        expect(find.text('Sports-4K'), findsOneWidget);
        expect(find.text('News-HD'), findsNothing);

        // Tap close button -> clears query and collapses slide-out search bar
        await tester.tap(find.byKey(const ValueKey('home_slide_search_close')));
        await tester.pumpAndSettle();

        expect(mp.searchQuery, isEmpty);
        expect(
          find.byKey(const ValueKey('home_slide_search_input')),
          findsNothing,
        );
        expect(find.text('News-HD'), findsOneWidget);
      },
    );

    testWidgets(
      'Navigation drawer relocates Recently Played into Sources & Guide and moves Sync further down',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 1400);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final recentChannel = _makeChannel('Recent-1', 'Recent One');
        final mp = _TestMediaProvider(
          playlists: [
            Playlist(id: 1, name: 'Main', url: 'https://example.com/main.m3u'),
          ],
          channels: [recentChannel],
          recent: [recentChannel],
        );

        await tester.pumpWidget(
          _buildTestApp(
            mediaProvider: mp,
            home: const HomeScreen(storeBuild: true),
          ),
        );
        await tester.pumpAndSettle();

        // Recently Played row is no longer shown on the Home body
        expect(find.text('Recently Played'), findsNothing);

        // Open drawer
        await tester.tap(find.byIcon(Icons.menu));
        await tester.pumpAndSettle();

        final sourcesY = tester.getTopLeft(find.text('SOURCES & GUIDE')).dy;
        final recentY = tester.getTopLeft(find.text('Recently Played')).dy;
        final playbackY = tester.getTopLeft(find.text('PLAYBACK')).dy;
        final appearanceY = tester.getTopLeft(find.text('APPEARANCE')).dy;
        final syncY = tester.getTopLeft(find.text('SYNC & DEVICES')).dy;

        // Recently Played sits inside Sources & Guide (below SOURCES & GUIDE, above PLAYBACK)
        expect(recentY, greaterThan(sourcesY));
        expect(recentY, lessThan(playbackY));

        // Cross-device Sync section is moved below Sources & Guide, Playback, and Appearance
        expect(syncY, greaterThan(sourcesY));
        expect(syncY, greaterThan(playbackY));
        expect(syncY, greaterThan(appearanceY));

        // Show Recently Played on Home toggle is removed
        expect(find.text('Show Recently Played on Home'), findsNothing);

        // Tapping Recently Played opens RecentlyPlayedScreen
        await tester.tap(find.text('Recently Played'));
        await tester.pumpAndSettle();
        expect(find.byType(RecentlyPlayedScreen), findsOneWidget);
        expect(find.text('Recent-1'), findsOneWidget);
      },
    );

    testWidgets(
      'SplashScreen only shows loading spinner if startup takes longer than 5 seconds',
      (tester) async {
        final completer = Completer<void>();
        final mp = _TestMediaProvider(initCompleter: completer);

        await tester.pumpWidget(
          _buildTestApp(mediaProvider: mp, home: const SplashScreen()),
        );
        await tester.pump();

        // At 0s: no spinner
        expect(find.byType(CircularProgressIndicator), findsNothing);

        // At 4.9s (< 5 seconds): still no spinner
        await tester.pump(const Duration(milliseconds: 4900));
        expect(find.byType(CircularProgressIndicator), findsNothing);

        // At 5.1s (> 5 seconds): spinner now appears
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);

        // Finish initialization -> navigates cleanly to HomeScreen
        completer.complete();
        await tester.pumpAndSettle();
        expect(find.byType(HomeScreen), findsOneWidget);
      },
    );
  });
}
