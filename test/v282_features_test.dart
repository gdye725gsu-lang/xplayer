import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/data/models/programme_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/operation_hint_dialog.dart';
import 'package:xplayer/presentation/widgets/player_actions_widget.dart';
import 'package:xplayer/presentation/widgets/playlist_widget.dart';
import 'package:xplayer/presentation/widgets/update_proxy_dialog.dart';
import 'package:xplayer/providers/global_provider.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/services/player/x_player_backend.dart';

class _TestGlobalProvider extends GlobalProvider {
  _TestGlobalProvider({required this.tv, required this.mobile});

  final bool tv;
  final bool mobile;

  @override
  Future<void> loadDeviceInfo() async {}

  @override
  bool get isTV => tv;

  @override
  bool get isMobile => mobile;
}

class _TestMediaProvider extends MediaProvider {
  _TestMediaProvider({List<Programme> fakeProgrammes = const []})
    : _fakeProgrammes = fakeProgrammes;

  final List<Programme> _fakeProgrammes;

  @override
  List<Programme> get programmes => _fakeProgrammes;
}

class _FakePlayerBackend extends XPlayerBackend {
  _FakePlayerBackend({
    XPlayerValue initial = const XPlayerValue(
      isInitialized: true,
      isPlaying: true,
      size: Size(1920, 1080),
    ),
  }) : _notifier = ValueNotifier<XPlayerValue>(initial);

  final ValueNotifier<XPlayerValue> _notifier;
  int playCalls = 0;
  int pauseCalls = 0;

  @override
  ValueListenable<XPlayerValue> get notifier => _notifier;

  @override
  Future<void> initialize(
    String url, {
    Map<String, String> headers = const {},
  }) async {}

  @override
  Future<void> play() async {
    playCalls++;
    _notifier.value = _notifier.value.copyWith(isPlaying: true);
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    _notifier.value = _notifier.value.copyWith(isPlaying: false);
  }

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

Widget _wrapWithL10n({
  required Widget child,
  GlobalProvider? globalProvider,
  MediaProvider? mediaProvider,
}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<GlobalProvider>.value(
        value: globalProvider ?? _TestGlobalProvider(tv: false, mobile: true),
      ),
      ChangeNotifierProvider<MediaProvider>.value(
        value: mediaProvider ?? _TestMediaProvider(),
      ),
    ],
    child: MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('v2.8.2 features & UI regressions', () {
    testWidgets('PlaylistListWidget renders playlist names without numbering', (
      tester,
    ) async {
      final playlists = <Playlist>[
        Playlist(id: 1, name: 'Sports HD', url: 'https://example.com/a.m3u'),
        Playlist(id: 2, name: 'Movies 4K', url: 'https://example.com/b.m3u'),
      ];

      await tester.pumpWidget(
        _wrapWithL10n(
          child: PlaylistListWidget(
            playlists: playlists,
            onDelete: (_) {},
            onRefresh: (_, __) {},
            onLoadAll: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sports HD'), findsOneWidget);
      expect(find.text('Movies 4K'), findsOneWidget);
      expect(find.text('1: Sports HD'), findsNothing);
      expect(find.text('2: Movies 4K'), findsNothing);
    });

    testWidgets(
      'OperationHintDialog hides vertical channel swipe hint on Android mobile only',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          await tester.pumpWidget(
            _wrapWithL10n(
              globalProvider: _TestGlobalProvider(tv: false, mobile: true),
              child: const OperationHintDialog(),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.swap_vert), findsNothing);

          // Android TV still supports remote Up/Down channel switching hint
          await tester.pumpWidget(
            _wrapWithL10n(
              globalProvider: _TestGlobalProvider(tv: true, mobile: false),
              child: const OperationHintDialog(),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.swap_vert), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }

        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          await tester.pumpWidget(
            _wrapWithL10n(
              globalProvider: _TestGlobalProvider(tv: false, mobile: true),
              child: const OperationHintDialog(),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.swap_vert), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'UpdateProxyDialog removes app-update toggle and keeps source proxy toggle',
      (tester) async {
        await tester.pumpWidget(
          _wrapWithL10n(child: const UpdateProxyDialog()),
        );
        await tester.pumpAndSettle();

        expect(find.byType(SwitchListTile), findsOneWidget);
      },
    );

    testWidgets(
      'PlayerActionsWidget renders channel name, live EPG progress, source badge, and back button across viewports',
      (tester) async {
        final now = DateTime.now();
        final progs = <Programme>[
          Programme(
            channel: 'cctv1',
            start: now.subtract(const Duration(minutes: 15)),
            stop: now.add(const Duration(minutes: 30)),
            title: 'Evening News Live',
          ),
          Programme(
            channel: 'cctv1',
            start: now.add(const Duration(minutes: 30)),
            stop: now.add(const Duration(minutes: 90)),
            title: 'Prime Time Documentary',
          ),
        ];
        final channel = Channel(
          id: 'cctv1',
          name: 'CCTV-1 HD',
          logo: null,
          source: [
            Source(
              title: 'Main 1080P',
              link: 'https://example.com/1.m3u8',
              groupTitle: 'General',
              attributes: const {},
              duration: -1,
            ),
            Source(
              title: 'Backup',
              link: 'https://example.com/2.m3u8',
              groupTitle: 'General',
              attributes: const {},
              duration: -1,
            ),
          ],
        );
        final backend = _FakePlayerBackend();
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          return backend.dispose();
        });

        var backTapped = false;
        tester.view.devicePixelRatio = 1.0;

        for (final viewport in const [Size(390, 844), Size(1280, 720)]) {
          tester.view.physicalSize = viewport;
          await tester.pumpWidget(
            _wrapWithL10n(
              mediaProvider: _TestMediaProvider(fakeProgrammes: progs),
              child: PlayerActionsWidget(
                backend: backend,
                onPlayPause: (_) {},
                onFavorite: () async {},
                favoriteChannels: const [],
                channel: channel,
                sourceLink: 'https://example.com/1.m3u8',
                hasQualityOptions: true,
                hasAudioTracks: true,
                onBack: () => backTapped = true,
              ),
            ),
          );
          await tester.pump();

          expect(find.text('CCTV-1 HD'), findsWidgets);
          expect(find.text('Evening News Live'), findsOneWidget);
          expect(find.text('1/2'), findsOneWidget);
          expect(find.text('1080P'), findsOneWidget);
          expect(find.text('LIVE'), findsOneWidget);
          expect(find.byType(LinearProgressIndicator), findsOneWidget);
        }

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pump();
        expect(backTapped, isTrue);
      },
    );

    test(
      'Programme JSON cache round-trip and parseChannelsFileAsync succeed',
      () async {
        final p = Programme(
          channel: 'ch1',
          start: DateTime.fromMillisecondsSinceEpoch(1700000000000),
          stop: DateTime.fromMillisecondsSinceEpoch(1700003600000),
          title: 'Live Match',
        );
        final restored = Programme.tryFromJson(p.toJson());
        expect(restored, isNotNull);
        expect(restored!.channel, 'ch1');
        expect(restored.title, 'Live Match');
        expect(restored.stop.millisecondsSinceEpoch, 1700003600000);

        final tmpDir = await Directory.systemTemp.createTemp('xplayer_v282_');
        try {
          final file = File('${tmpDir.path}/playlist_1.json');
          final sample = [
            Channel(
              id: 'c1',
              name: 'Channel One',
              logo: 'https://example.com/c1.png',
              source: [
                Source(
                  title: 'S1',
                  link: 'https://example.com/c1.m3u8',
                  groupTitle: 'News',
                  attributes: const {},
                  duration: -1,
                ),
              ],
            ),
          ];
          await file.writeAsString(jsonEncode(sample), flush: true);
          final loaded = await parseChannelsFileAsync(file.path);
          expect(loaded, isNotNull);
          expect(loaded!.length, 1);
          expect(loaded.first.name, 'Channel One');
          expect(loaded.first.source.first.link, 'https://example.com/c1.m3u8');
        } finally {
          await tmpDir.delete(recursive: true);
        }
      },
    );
  });
}
