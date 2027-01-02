import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/programme_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/bg_wrapper.dart';
import 'package:xplayer/presentation/widgets/cast_device_sheet.dart';
import 'package:xplayer/presentation/widgets/operation_hint_dialog.dart';
import 'package:xplayer/presentation/widgets/player_actions_widget.dart';
import 'package:xplayer/presentation/widgets/player_dialogs.dart';
import 'package:xplayer/presentation/widgets/player_error_overlay.dart';
import 'package:xplayer/providers/global_provider.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/providers/mini_player_controller.dart';
import 'package:xplayer/services/log_store.dart';
import 'package:xplayer/services/player/native_player_backend.dart';
import 'package:xplayer/services/player/playback_error_classifier.dart';
import 'package:xplayer/services/player/player_backend_factory.dart';
import 'package:xplayer/services/player/player_backend_selector.dart';
import 'package:xplayer/services/player/stall_detector.dart';
import 'package:xplayer/services/player/video_player_backend.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/services/sleep_timer.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/hls_probe.dart';
import 'package:xplayer/utils/logger_util.dart';
import 'package:xplayer/utils/player_settings.dart';
import 'package:xplayer/utils/toast.dart';
import 'package:xplayer_player/xplayer_player.dart'
    show MediaKitBackend, PlaybackSource, redactPlaybackLog;

enum PlayState { idle, loading, playing, paused, buffering, failed, retrying }

class PlayerScreen extends StatefulWidget {
  final Channel channel;
  final List<Channel> favoriteChannels;
  final WhisperController? whisperController;

  const PlayerScreen({
    super.key,
    required this.channel,
    required this.favoriteChannels,
    this.whisperController,
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  late XPlayerBackend _backend;
  bool _hasBackend = false; // _backend 是否已赋值(首次加载前为 false,避免对 late 字段读前初始化)
  late final WhisperController _whisperController =
      widget.whisperController ?? WhisperController();
  late final bool _ownsWhisperController = widget.whisperController == null;
  bool _controlsVisible = false;
  BuildContext? _controlsDialogContext;
  final FocusNode _focusNode = FocusNode();
  late Channel _channel;
  late int _currentIndex;
  late List<Channel> _channels;
  late String _sourceLink;
  Timer? autoCloseTimer;
  int _retryTimes = 0;
  int _bufferingRetryTimes = 0;
  Timer? _bufferingTimer;
  Timer? _stableTimer; // 持续稳定播放判定:连续稳定 N 秒才重置重试计数(防直播抖动流击穿重试上限)
  Timer? _bufShowTimer; // 缓冲遮罩“显示防抖”:缓冲持续 ≥1s 才显示,过滤边缘带宽的高频微卡闪烁
  Timer? _bufHideTimer; // 缓冲遮罩“隐藏防抖”:恢复后 ~0.8s 才撤,避免刚恢复又卡的 show/hide 抖动
  // 静默卡死看门狗:状态“在播”但位置 6s 纹丝不动(READY 卡死,不缓冲不报错)→ 重连。
  final StallDetector _stallDetector = StallDetector(
    threshold: const Duration(seconds: 6),
  );
  // 帧推进看门狗:位置在走(音频时钟活着)但画面帧 15s 不推进 = 视频管线死。仅对有视频轨的流生效。
  final StallDetector _frameStallDetector = StallDetector(
    threshold: const Duration(seconds: 15),
  );
  Timer? _stallCheckTimer; // 每 2s 采样一次位置/帧推进
  bool get _posIsProgress => positionIsProgressSignal(
    isAndroid: Platform.isAndroid,
    isCompatibilityBackend: _hasBackend && _backend is MediaKitBackend,
  );
  int _stallRetryTimes = 0;
  // 用户暂停意图:看门狗只信它,不信 ExoPlayer 的 isPlaying/isBuffering 标志
  bool _pauseIntended = false;
  Timer? _retryTimer;
  int _loadToken = 0;
  bool _isHandlingBuffering = false;
  bool _isHandlingError = false;
  PlaybackPlan? _playbackPlan;
  Future<void> _pendingRelease = Future.value();
  bool _handedOff = false; // 已把 backend 交接给小窗(dispose 时不销毁)
  bool _inPip = false; // 当前处于系统画中画(Android)
  bool _isTv = false; // TV 不启用系统画中画(系统无 PiP,且用遥控器)
  bool _wakelockOn = false; // 播放中保持屏幕常亮(防 TV 屏保/息屏)
  bool _resumeAfterBg = false; // 切后台前在播 → 回前台自动恢复
  // 切台信息浮层(OSD)+ 数字键选台
  bool _zapOsdVisible = false;
  Timer? _zapOsdTimer;
  String _numberInput = '';
  Timer? _numberTimer;
  static const _pipChannel = MethodChannel('native_pip');
  // 信息面板:TV 遥控器上下键滚动(SingleChildScrollView 默认不响应方向键)
  final ScrollController _infoScroll = ScrollController();
  final FocusNode _infoFocus = FocusNode(debugLabel: 'streamInfo');

  PlayState _playState = PlayState.idle;

  // 弱网自适应与失败诊断状态
  bool _weakNetworkMode = false;
  bool _userLockedQuality = false;
  String? _lastErrorDescription;
  int? _lastHttpStatus;
  String _lastErrorEngine = '';
  int _totalErrorAttempts = 0;

  // 信息浮层
  Map<String, dynamic> _streamInfo = {};
  int? _ttffMs;
  DateTime? _loadStartedAt;
  List<AudioTrack> _audioTracks = [];
  HlsProbeResult? _hlsProbe;
  String? _hlsProbedLink;
  bool _hlsProbing = false;
  String? _qualityOverrideUrl;

  /// 实际播放地址:选定画质时播该变体,否则播原始源(master/直链)
  String get _playUrl => _qualityOverrideUrl ?? _sourceLink;

  PlaybackSource get _playSource {
    final matches = _channel.source.where((s) => s.link == _sourceLink);
    final source = PlaybackSource.parse(
      _sourceLink,
      attributes: matches.isEmpty ? const {} : matches.first.attributes,
    );
    return _qualityOverrideUrl == null
        ? source
        : source.withUrl(_qualityOverrideUrl!);
  }

  PlaybackPlatform get _playbackPlatform => Platform.isAndroid
      ? PlaybackPlatform.android
      : Platform.isIOS
      ? PlaybackPlatform.ios
      : Platform.isMacOS
      ? PlaybackPlatform.macos
      : Platform.isWindows
      ? PlaybackPlatform.windows
      : PlaybackPlatform.linux;

  PlaybackPlan _newPlaybackPlan() => PlaybackPlan(
    platform: _playbackPlatform,
    source: _playSource,
    nativeEnabled: useNativeEngine.value,
  );

  /// 当前流是否有多档画质可选
  bool get _hasQualityOptions =>
      (_hlsProbe?.isMaster ?? false) && (_hlsProbe!.variants.length > 1);

  (int currentIndex, Programme? currentProgramme, Programme? nextProgramme)
  get programmeInfo {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    return mediaProvider.currentAndNextProgramme(_channel.id);
  }

  int _findChannelIndex(List<Channel> list, Channel target) {
    final lower = target.id.toLowerCase();
    return list.indexWhere((c) => c.id.toLowerCase() == lower);
  }

  void _closeControlsIfOpen() {
    cancelAutoCloseTimer();
    final dlgCtx = _controlsDialogContext;
    _controlsDialogContext = null;
    if (dlgCtx != null && dlgCtx.mounted) {
      Navigator.of(dlgCtx).pop();
    } else if (_controlsVisible && mounted) {
      Navigator.of(context).pop();
    }
    _controlsVisible = false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    _isTv = Provider.of<GlobalProvider>(context, listen: false).isTV;

    _channel = widget.channel;
    _sourceLink = _resolveSourceLink(widget.channel);
    _channels = mediaProvider.channels;
    _currentIndex = _findChannelIndex(_channels, _channel);

    final mini = Provider.of<MiniPlayerController>(context, listen: false);
    if (mini.backend != null && mini.channel?.id == _channel.id) {
      // 从小窗展开:取回正在播的 backend,不重连
      _backend = mini.take()!;
      _playbackPlan = _newPlaybackPlan();
      final kind = _backend is NativePlayerBackend
          ? PlayerBackendKind.native
          : _backend is MediaKitBackend
          ? ((_backend as MediaKitBackend).softwareDecoding
                ? PlayerBackendKind.mediaKitSoftware
                : PlayerBackendKind.mediaKit)
          : PlayerBackendKind.videoPlayer;
      while (_playbackPlan!.current != kind && _playbackPlan!.advance()) {}
      _hasBackend = true;
      _backend.notifier.addListener(_listenToVideoController);
      _playState = PlayState.playing;
      _pauseIntended = false;
      _backend.play();
      _updateWakelock(true);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _setSurfaceFullscreen(),
      );
    } else {
      // 已有小窗但要播放别的频道 → 先关掉旧小窗(否则与新后端争抢同一原生引擎 → 黑屏)
      if (mini.hasMini) _pendingRelease = mini.close();
      _initializePlayer();
    }
    _stallCheckTimer = Timer.periodic(const Duration(seconds: 2), _onStallTick);
    _focusNode.requestFocus();

    if (Platform.isAndroid) {
      _pipChannel.setMethodCallHandler((call) async {
        if (call.method == 'pipModeChanged') {
          final nextPip = call.arguments == true;
          if (_inPip != nextPip && mounted) {
            setState(() => _inPip = nextPip);
          } else {
            _inPip = nextPip;
          }
          if (_inPip && _controlsVisible && mounted) {
            _closeControlsIfOpen();
          }
        }
        return null;
      });
    }

    SystemChrome.setPreferredOrientations(const []);
    useSurfaceView.addListener(_onRenderModeChanged);
    useNativeEngine.addListener(_onRenderModeChanged);
    _whisperController.playbackOffsetProvider = () {
      if (!_hasBackend) return null;
      final v = _backend.notifier.value;
      if (!v.isInitialized ||
          v.duration <= Duration.zero ||
          v.position <= Duration.zero) {
        return null;
      }
      return v.position;
    };
    _whisperController.playbackSyncProvider = () {
      if (!_hasBackend) return null;
      final v = _backend.notifier.value;
      if (!v.isInitialized) return null;
      final diag = _backend.diagnostics?.value;
      final bufferedMs =
          ((diag?['bufferedMs'] ?? diag?['demuxerCacheMs']) as num?)?.toInt() ??
          0;
      return WhisperPlaybackSyncSnapshot(
        position: v.position,
        duration: v.duration,
        buffered: Duration(milliseconds: bufferedMs < 0 ? 0 : bufferedMs),
        isPlaying: v.isPlaying && !_pauseIntended,
        isBuffering:
            v.isBuffering ||
            _playState == PlayState.buffering ||
            _playState == PlayState.loading ||
            _playState == PlayState.retrying,
      );
    };
    unawaited(_whisperController.loadPreferences());
    if (_playUrl.isNotEmpty) {
      _whisperController.updateStream(
        streamUrl: _playUrl,
        headers: _playSource.headers,
      );
    }

    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybeShowOperationHint(),
    );
  }

  Future<void> _maybeShowOperationHint() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('player_hint_seen') ?? false) return;
    if (!mounted || _inPip) return;
    await OperationHintDialog.show(context);
    await prefs.setBool('player_hint_seen', true);
    if (mounted) _focusNode.requestFocus();
  }

  @override
  void didUpdateWidget(PlayerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.channel.id != oldWidget.channel.id) {
      final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
      _channel = widget.channel;
      _sourceLink = _resolveSourceLink(widget.channel);
      _channels = mediaProvider.channels;
      _currentIndex = _findChannelIndex(_channels, _channel);
      _qualityOverrideUrl = null;
      _userLockedQuality = false;
      _weakNetworkMode = false;
      _hlsProbe = null;
      _hlsProbedLink = null;
      _audioTracks = [];
      _initializePlayer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!_hasBackend || _handedOff) return;
    if (state == AppLifecycleState.resumed) {
      _whisperController.resumeAfterBackground();
      if (_resumeAfterBg) {
        _resumeAfterBg = false;
        _pauseIntended = false;
        _backend.play();
      }
    } else if (pausePlaybackWhenHidden(_playbackPlatform) &&
        !_inPip &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden)) {
      _whisperController.pauseForBackground();
      if (_backend.notifier.value.isPlaying) {
        _resumeAfterBg = true;
        _pauseIntended = true;
        _backend.pause();
      }
    }
  }

  @override
  void dispose() {
    ++_loadToken;
    _retryTimer?.cancel();
    _bufferingTimer?.cancel();
    _stableTimer?.cancel();
    _bufShowTimer?.cancel();
    _bufHideTimer?.cancel();
    _stallCheckTimer?.cancel();
    autoCloseTimer?.cancel();
    _zapOsdTimer?.cancel();
    _numberTimer?.cancel();
    if (_hasBackend) {
      _backend.notifier.removeListener(_listenToVideoController);
    }
    useSurfaceView.removeListener(_onRenderModeChanged);
    useNativeEngine.removeListener(_onRenderModeChanged);
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.dispose();
    _infoScroll.dispose();
    _infoFocus.dispose();
    _whisperController.playbackOffsetProvider = null;
    _whisperController.playbackSyncProvider = null;
    if (_ownsWhisperController) {
      _whisperController.dispose();
    }
    FocusManager.instance.removeListener(_resetAutoCloseOnFocus);
    if (_wakelockOn) WakelockPlus.disable();
    _wakelockOn = false;
    if (Platform.isAndroid) {
      _setPipEligible(false);
      _pipChannel.setMethodCallHandler(null);
    }
    if (!_handedOff && _hasBackend) {
      unawaited(_releaseBackend(_backend));
    }
    SystemChrome.setPreferredOrientations(const []);
    super.dispose();
  }

  void _onRenderModeChanged() {
    if (mounted) _initializePlayer();
  }

  XPlayerBackend _createBackend() {
    _playbackPlan ??= _newPlaybackPlan();
    return createPlayerBackend(
      _playbackPlan!.current,
      weakNetwork: _weakNetworkMode,
    );
  }

  Future<void> _releaseBackend(XPlayerBackend backend) async {
    try {
      await backend.pause();
    } catch (_) {}
    try {
      await backend.dispose();
    } catch (_) {}
  }

  void _recordErrorSnapshot(String? errorDescription) {
    final diagStatus = _hasBackend
        ? (_backend.diagnostics?.value['httpStatus'] as num?)?.toInt()
        : null;
    final parsedStatus = PlaybackErrorClassifier.extractHttpStatus(
      errorDescription,
      diagStatus,
    );
    if (parsedStatus != null) {
      _lastHttpStatus = parsedStatus;
    }
    final engineName = _playbackPlan?.current.name ?? '';
    if (engineName.isNotEmpty) {
      _lastErrorEngine = engineName;
    }
    final cleaned = redactPlaybackLog((errorDescription ?? '').trim());
    if (cleaned.isNotEmpty) {
      // Preserve a specific HTTP/network error message if a subsequent fallback
      // decoder only reports a generic failure.
      final existingDiag = PlaybackErrorClassifier.classify(
        errorDescription: _lastErrorDescription,
        httpStatus: _lastHttpStatus,
        url: _playUrl,
      );
      final incomingDiag = PlaybackErrorClassifier.classify(
        errorDescription: cleaned,
        httpStatus: parsedStatus,
        url: _playUrl,
      );
      if (_lastErrorDescription == null ||
          _lastErrorDescription!.isEmpty ||
          incomingDiag.kind != PlaybackFailureKind.general ||
          existingDiag.kind == PlaybackFailureKind.general) {
        _lastErrorDescription = cleaned;
      }
    }
  }

  /// Automatically steps down to a lower-bitrate HLS variant when repeated
  /// buffering indicates weak network bandwidth and the user has not locked a quality.
  bool _tryStepDownHlsBitrateForWeakNetwork() {
    if (_userLockedQuality) return false;
    final variants = _hlsProbe?.variants;
    if (variants == null || variants.length < 2) return false;
    // variants are sorted descending by bandwidth (highest -> lowest).
    if (_qualityOverrideUrl == null) {
      final midIdx = (variants.length ~/ 2).clamp(1, variants.length - 1);
      _qualityOverrideUrl = variants[midIdx].url;
      return true;
    }
    final curIdx = variants.indexWhere((v) => v.url == _qualityOverrideUrl);
    if (curIdx >= 0 && curIdx + 1 < variants.length) {
      _qualityOverrideUrl = variants[curIdx + 1].url;
      return true;
    }
    return false;
  }

  void _enterFailedState(int token) {
    _setPipEligible(false);
    setState(() {
      _playState = PlayState.failed;
    });
    final currentDiag = PlaybackErrorClassifier.classify(
      errorDescription: _lastErrorDescription,
      httpStatus: _lastHttpStatus,
      url: _playUrl,
    );
    // If the native player swallowed the HTTP status / network cause, run a
    // fast zero-body diagnostic probe to enrich the prompt and details sheet.
    if (currentDiag.kind == PlaybackFailureKind.general &&
        _lastHttpStatus == null &&
        _playUrl.isNotEmpty) {
      final urlSnapshot = _playUrl;
      final headersSnapshot = _playSource.headers;
      unawaited(
        PlaybackErrorClassifier.probeHttpFailure(
          url: urlSnapshot,
          headers: headersSnapshot,
        ).then((probe) {
          if (!mounted ||
              token != _loadToken ||
              _playState != PlayState.failed) {
            return;
          }
          if (probe.httpStatus != null && probe.httpStatus! >= 400) {
            setState(() {
              _lastHttpStatus = probe.httpStatus;
              if (probe.errorDetail != null && probe.errorDetail!.isNotEmpty) {
                _lastErrorDescription =
                    (_lastErrorDescription == null ||
                        _lastErrorDescription!.isEmpty)
                    ? probe.errorDetail
                    : '${probe.errorDetail} · $_lastErrorDescription';
              }
            });
          } else if (probe.errorDetail != null &&
              probe.errorDetail!.isNotEmpty) {
            final enriched = PlaybackErrorClassifier.classify(
              errorDescription: probe.errorDetail,
              url: urlSnapshot,
            );
            if (enriched.kind != PlaybackFailureKind.general) {
              setState(() {
                _lastErrorDescription =
                    (_lastErrorDescription == null ||
                        _lastErrorDescription!.isEmpty)
                    ? probe.errorDetail
                    : '${probe.errorDetail} · $_lastErrorDescription';
              });
            }
          }
        }),
      );
    }
  }

  Future<void> _initializePlayer({bool fresh = true}) async {
    final token = ++_loadToken;
    _retryTimer?.cancel();
    _bufferingTimer?.cancel();
    _stableTimer?.cancel();
    _stableTimer = null;
    _bufShowTimer?.cancel();
    _bufShowTimer = null;
    _bufHideTimer?.cancel();
    _bufHideTimer = null;
    _stallDetector.reset();
    _frameStallDetector.reset();
    _pauseIntended = false;
    _isHandlingBuffering = false;
    _loadStartedAt = DateTime.now();

    if (fresh) {
      _retryTimes = 0;
      _bufferingRetryTimes = 0;
      _stallRetryTimes = 0;
      _totalErrorAttempts = 0;
      _lastErrorDescription = null;
      _lastHttpStatus = null;
      _lastErrorEngine = '';
      _playbackPlan = null;
    }
    _isHandlingError = false;

    if (_hasBackend) {
      final previous = _backend;
      _hasBackend = false;
      previous.notifier.removeListener(_listenToVideoController);
      _pendingRelease = _releaseBackend(previous);
    }
    setState(() => _playState = PlayState.loading);
    await _pendingRelease;

    if (token != _loadToken || !mounted) return;

    if (_playUrl.isEmpty) {
      _lastErrorDescription = 'Empty stream URL';
      setState(() => _playState = PlayState.failed);
      return;
    }

    setState(() {
      _playState = PlayState.loading;
      _streamInfo = {};
    });

    LogStore.instance.i(
      'player',
      '▶ 播放: ${_channel.name.isNotEmpty ? _channel.name : _channel.id} (${redactPlaybackLog(_playUrl)})',
    );

    try {
      final backend = _backend = _createBackend();
      _hasBackend = true;
      Provider.of<MiniPlayerController>(
        context,
        listen: false,
      ).attachFullscreen(_backend, _channel, widget.favoriteChannels);

      _backend.notifier.addListener(_listenToVideoController);

      final source = _playSource;
      _whisperController.updateStream(
        streamUrl: _playUrl,
        headers: source.headers,
      );
      LogStore.instance.i(
        'player',
        '播放内核: ${_playbackPlan!.current.name}${_weakNetworkMode ? " (weak-net)" : ""}, 格式: ${source.format.name}',
      );
      final initTimeout = _weakNetworkMode
          ? const Duration(seconds: 25)
          : const Duration(seconds: 18);
      await backend
          .initialize(_playUrl, headers: source.headers)
          .timeout(initTimeout);
      if (token != _loadToken || !mounted) return;
      await backend.play();
      if (token != _loadToken || !mounted) return;
      // Defer background HLS variant probing until after first-frame playout
      // begins so startup never competes with a duplicate manifest HTTP socket.
      _maybeProbeHls();
      if (backend.diagnostics == null) {
        const MethodChannel('diag/logcat')
            .invokeMethod<Map>('probeStream', {'url': _playUrl})
            .then((m) {
              if (m != null && mounted && token == _loadToken) {
                final info = Map<String, dynamic>.from(m);
                setState(() => _streamInfo = {...info, ..._streamInfo});
                LogStore.instance.i('probe', '🎵 流信息: $info');
              }
            })
            .catchError((_) => null);
      }
      final ttff = _loadStartedAt != null
          ? DateTime.now().difference(_loadStartedAt!).inMilliseconds
          : null;
      if (ttff != null && ttff >= 4500) {
        _weakNetworkMode = true;
      }
      setState(() {
        _playState = PlayState.playing;
        _ttffMs = ttff;
      });
      _listenToVideoController();
      _setPipEligible(true);
      if (mounted) {
        Provider.of<MediaProvider>(context, listen: false).addRecent(_channel);
      }
      _backend
          .getAudioTracks()
          .then((t) {
            if (token == _loadToken && mounted) {
              setState(() => _audioTracks = t);
            }
          })
          .catchError((_) {});
    } catch (e) {
      if (token != _loadToken || !mounted) return;
      Logger.warning('播放器初始化失败(将重试): ${redactPlaybackLog('$e')}');
      if (!_isHandlingError) {
        _isHandlingError = true;
        _handleLoadError(errorDescription: '$e');
      }
    }
  }

  void _handleLoadError({String? errorDescription}) {
    if (!mounted) return;
    _totalErrorAttempts++;
    _recordErrorSnapshot(errorDescription);
    final diagnosis = PlaybackErrorClassifier.classify(
      errorDescription: _lastErrorDescription,
      httpStatus: _lastHttpStatus,
      url: _playUrl,
    );

    if (diagnosis.kind == PlaybackFailureKind.timeoutOrReset) {
      _weakNetworkMode = true;
    }

    // Definitive HTTP client policy errors (401/403/405/410/429) will reject
    // every decoder identically; surface the prompt immediately without
    // amplifying 429 rate limits across 4 engines x 3 retries.
    if (diagnosis.isDefinitiveHttpRejection) {
      Logger.error(
        '播放请求被源站拒绝(${diagnosis.statusBadge}): ${_channel.name} | ${redactPlaybackLog(_sourceLink)}',
      );
      _enterFailedState(_loadToken);
      return;
    }

    if (_playbackPlan?.advance(errorDescription: errorDescription) ?? false) {
      LogStore.instance.w('player', '切换播放内核: ${_playbackPlan!.current.name}');
      setState(() => _playState = PlayState.retrying);
      _retryTimer?.cancel();
      _retryTimer = Timer(Duration.zero, () {
        if (mounted) _initializePlayer(fresh: false);
      });
      return;
    }
    if (_retryTimes < 3) {
      _retryTimes += 1;
      setState(() {
        _playState = PlayState.retrying;
      });
      final backoffMs = switch (_retryTimes) {
        1 => 500,
        2 => 1100,
        _ => 2000,
      };
      _retryTimer?.cancel();
      _retryTimer = Timer(Duration(milliseconds: backoffMs), () {
        if (!mounted) return;
        _initializePlayer(fresh: false);
      });
    } else {
      Logger.error(
        '播放视频失败(重试 $_retryTimes 次仍失败): ${_channel.name} | ${redactPlaybackLog(_sourceLink)}',
      );
      _enterFailedState(_loadToken);
    }
  }

  void _onStallTick(Timer _) {
    if (!mounted || !_hasBackend || _handedOff) return;
    if (_playState == PlayState.loading ||
        _playState == PlayState.retrying ||
        _playState == PlayState.failed) {
      return;
    }
    final v = _backend.notifier.value;
    if (kDebugMode) {
      debugPrint(
        '[stalltick] pos=${v.position.inMilliseconds}ms '
        'frames=${(_backend.diagnostics?.value['renderedFrames'] as num?)?.toInt()} '
        'init=${v.isInitialized} playing=${v.isPlaying} buffering=${v.isBuffering} '
        'err=${v.hasError} state=$_playState intent=${_pauseIntended ? "paused" : "play"} '
        'posSignal=$_posIsProgress',
      );
    }
    final eligible =
        v.isInitialized &&
        !v.hasError &&
        !_pauseIntended &&
        (_backend is! MediaKitBackend || (v.isPlaying && !v.isBuffering));
    final now = DateTime.now();
    final posStalled =
        _posIsProgress &&
        _stallDetector.sample(
          eligible: eligible,
          position: v.position,
          now: now,
        );
    final frames = (_backend.diagnostics?.value['renderedFrames'] as num?)
        ?.toInt();
    final frameStalled = (frames != null && frames >= 0 && v.size.width > 0)
        ? _frameStallDetector.sample(
            eligible: eligible,
            position: Duration(milliseconds: frames),
            now: now,
          )
        : false;
    if (!posStalled && !frameStalled) {
      if (_posIsProgress &&
          eligible &&
          _stallDetector.stalledFor(now) >= const Duration(seconds: 3) &&
          _playState != PlayState.buffering) {
        setState(() => _playState = PlayState.buffering);
      }
      return;
    }
    _weakNetworkMode = true;
    final kind = posStalled ? '位置停滞' : '画面帧停滞';
    final snap =
        'pos=${v.position.inSeconds}s frames=$frames '
        'playing=${v.isPlaying} buffering=${v.isBuffering} err=${v.hasError} '
        'state=$_playState pauseIntended=$_pauseIntended';
    if (_stallRetryTimes < 3) {
      _stallRetryTimes += 1;
      _tryStepDownHlsBitrateForWeakNetwork();
      Logger.error('检测到播放卡死[$kind],重连($_stallRetryTimes/3): ${_channel.name}');
      LogStore.instance.w(
        'player',
        '⚠ 卡死看门狗[$kind] $snap → 重连($_stallRetryTimes/3)',
      );
      if (_stallRetryTimes >= 2) _playbackPlan?.advance();
      _initializePlayer(fresh: false);
    } else if (_playbackPlan?.advance() ?? false) {
      _initializePlayer(fresh: false);
    } else {
      _recordErrorSnapshot('Connection timed out or stream stalled ($kind)');
      Logger.error(
        '播放视频失败(卡死重连超限): ${_channel.name} | ${redactPlaybackLog(_sourceLink)}',
      );
      LogStore.instance.e('player', '✖ 卡死重连 3 次仍未恢复[$kind] $snap');
      _enterFailedState(_loadToken);
    }
  }

  void _updateWakelock(bool on) {
    if (on == _wakelockOn) return;
    _wakelockOn = on;
    WakelockPlus.toggle(enable: on);
  }

  void _listenToVideoController() {
    if (!_hasBackend || !mounted) return;
    final value = _backend.notifier.value;
    _updateWakelock(value.isPlaying && !value.hasError);
    if (value.isInitialized && value.size.width > 0 && value.size.height > 0) {
      _setPipEligible(value.isPlaying && !value.hasError);
    }

    if (_playState == PlayState.loading || _playState == PlayState.retrying) {
      return;
    }

    if (value.isBuffering) {
      _stableTimer?.cancel();
      _stableTimer = null;
      Logger.debug('视频正在缓冲...');
      if (!_isHandlingBuffering) {
        _isHandlingBuffering = true;
        _bufferingTimer?.cancel();
        final bufferDeadline = _weakNetworkMode
            ? const Duration(seconds: 20)
            : const Duration(seconds: 15);
        _bufferingTimer = Timer(bufferDeadline, () {
          if (!mounted || !_hasBackend) {
            _isHandlingBuffering = false;
            return;
          }
          if (_backend.notifier.value.isBuffering) {
            _weakNetworkMode = true;
            if (_bufferingRetryTimes < 3) {
              _bufferingRetryTimes += 1;
              _tryStepDownHlsBitrateForWeakNetwork();
              if (_bufferingRetryTimes >= 2) _playbackPlan?.advance();
              Logger.debug('长时间缓冲，从直播边缘重连...($_bufferingRetryTimes/3)');
              _initializePlayer(fresh: false);
            } else if (_playbackPlan?.advance() ?? false) {
              _initializePlayer(fresh: false);
            } else {
              _recordErrorSnapshot(
                'Stream buffering timed out under weak network conditions',
              );
              Logger.error(
                '播放视频失败(长时间缓冲超限): ${_channel.name} | ${redactPlaybackLog(_sourceLink)}',
              );
              _enterFailedState(_loadToken);
            }
          }
          _isHandlingBuffering = false;
        });
      }
      if (value.isInitialized) {
        _bufHideTimer?.cancel();
        _bufHideTimer = null;
        if (_playState != PlayState.buffering && _bufShowTimer == null) {
          _bufShowTimer = Timer(const Duration(milliseconds: 1150), () {
            _bufShowTimer = null;
            if (mounted && _hasBackend && _backend.notifier.value.isBuffering) {
              setState(() => _playState = PlayState.buffering);
            }
          });
        }
      }
    } else {
      _bufferingTimer?.cancel();
      _isHandlingBuffering = false;
      if (value.isPlaying && !value.hasError) {
        _isHandlingError = false;
        _stableTimer ??= Timer(const Duration(seconds: 12), () {
          _stableTimer = null;
          if (!mounted || !_hasBackend) return;
          final v = _backend.notifier.value;
          if (v.isPlaying && !v.isBuffering && !v.hasError) {
            _retryTimes = 0;
            _bufferingRetryTimes = 0;
            _stallRetryTimes = 0;
          }
        });
      }
      _bufShowTimer?.cancel();
      _bufShowTimer = null;
      if (value.isPlaying &&
          !_pauseIntended &&
          _playState == PlayState.paused) {
        setState(() => _playState = PlayState.playing);
      }
      if (_playState == PlayState.buffering && _bufHideTimer == null) {
        _bufHideTimer = Timer(const Duration(milliseconds: 650), () {
          _bufHideTimer = null;
          if (mounted &&
              _hasBackend &&
              !_backend.notifier.value.isBuffering &&
              (!_posIsProgress ||
                  _stallDetector.stalledFor(DateTime.now()) <
                      const Duration(seconds: 3))) {
            setState(() => _playState = PlayState.playing);
          }
        });
      }
    }

    if (value.hasError) {
      Logger.warning(
        '视频播放错误: ${redactPlaybackLog(value.errorDescription ?? '')}',
      );
      if (!_isHandlingError) {
        _isHandlingError = true;
        _handleLoadError(errorDescription: value.errorDescription);
      }
    } else if (!value.isPlaying &&
        !value.isBuffering &&
        _playState == PlayState.playing) {
      Logger.debug('视频暂停');
      setState(() {
        _playState = PlayState.paused;
      });
    }
  }

  void _toggleControlsVisibility() {
    if (_inPip || !_hasBackend) return;
    if (_controlsVisible) {
      _closeControlsIfOpen();
    } else {
      _showBottomControls();
    }
  }

  void cancelAutoCloseTimer() {
    if (autoCloseTimer != null && autoCloseTimer!.isActive) {
      autoCloseTimer!.cancel();
      Logger.debug('取消定时器');
    }
  }

  void _startAutoCloseTimer() {
    cancelAutoCloseTimer();
    autoCloseTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && _controlsVisible) {
        _closeControlsIfOpen();
      }
    });
  }

  void _showChannelSelectWidget(BuildContext context) {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    _channels = mediaProvider.channels;
    _currentIndex = _findChannelIndex(_channels, _channel);
    final selectedChannel = _channel;

    if (_controlsVisible) {
      _closeControlsIfOpen();
    }

    PlayerDialogs.showChannelSelectWidget(context, selectedChannel, (channel) {
      _channels = mediaProvider.channels;
      final index = _findChannelIndex(_channels, channel);
      if (index >= 0) {
        _switchToChannelAt(index);
      } else {
        _switchToChannelDirect(channel);
      }
    });
  }

  void _showSourceSwitcher(BuildContext context) {
    if (_controlsVisible) {
      _closeControlsIfOpen();
    }

    PlayerDialogs.showSourceSwitcher(context, _channel, _sourceLink, (
      link,
    ) async {
      setState(() {
        _sourceLink = link;
        _qualityOverrideUrl = null;
        _userLockedQuality = false;
        _weakNetworkMode = false;
        _hlsProbe = null;
        _hlsProbedLink = null;
        _audioTracks = [];
      });
      Provider.of<MediaProvider>(
        context,
        listen: false,
      ).setPreferredSource(_channel.id, link);
      unawaited(_initializePlayer());
    });
  }

  void _showBottomControls() {
    if (!_hasBackend) return;
    _startAutoCloseTimer();
    Logger.debug('开启定时器');
    _controlsVisible = true;
    FocusManager.instance.addListener(_resetAutoCloseOnFocus);

    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Control Panel',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder:
          (
            BuildContext buildContext,
            Animation<double> animation,
            Animation<double> secondaryAnimation,
          ) {
            _controlsDialogContext = buildContext;
            final mediaProvider = Provider.of<MediaProvider>(
              context,
              listen: false,
            );

            return FadeTransition(
              opacity: CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              ),
              child: PlayerActionsWidget(
                onBack: () {
                  _closeControlsIfOpen();
                  _handleBack();
                },
                onDismiss: _closeControlsIfOpen,
                onFavorite: () async {
                  if (await mediaProvider.isFavorite(_channel)) {
                    await mediaProvider.removeFavorite(_channel);
                    if (mounted) {
                      showToast(
                        AppLocalizations.of(context)!.removedFromFavorites,
                      );
                    }
                  } else {
                    await mediaProvider.addFavorite(_channel);
                    if (mounted) {
                      showToast(AppLocalizations.of(context)!.addedToFavorites);
                    }
                  }
                },
                onFocusChange: () {
                  _startAutoCloseTimer();
                },
                onPlayPause: (wasPlaying) {
                  _pauseIntended = wasPlaying;
                  setState(() {
                    _playState = wasPlaying
                        ? PlayState.paused
                        : PlayState.playing;
                  });
                },
                backend: _backend,
                favoriteChannels: mediaProvider.favoriteChannels,
                channel: _channel,
                sourceLink: _sourceLink,
                onRetryInit: () {
                  _initializePlayer();
                },
                showChannelSelect: () {
                  _showChannelSelectWidget(context);
                },
                showSourceSwitch: () {
                  _showSourceSwitcher(context);
                },
                hasQualityOptions: _hasQualityOptions,
                showQualitySelect: () {
                  _showQualitySwitcher(context);
                },
                showSleepTimer: () {
                  _showSleepTimer(context);
                },
                hasAudioTracks: _audioTracks.length > 1,
                showAudioTrackSelect: () {
                  _showAudioTrackSwitcher(context);
                },
                onToggleDiag: () {
                  _closeControlsIfOpen();
                  _showStreamInfoSheet(context);
                },
                onCast: _isTv ? null : () => _showCastSheet(context),
                whisperController: _whisperController,
                onToggleWhisper: _toggleWhisperSubtitles,
                showWhisperSettings: () => _showWhisperSheet(context),
              ),
            );
          },
    ).then((_) {
      cancelAutoCloseTimer();
      FocusManager.instance.removeListener(_resetAutoCloseOnFocus);
      _controlsDialogContext = null;
      _controlsVisible = false;
    });
  }

  void _resetAutoCloseOnFocus() {
    if (_controlsVisible) _startAutoCloseTimer();
  }

  /// 解析某频道应播放的源:优先用户记住的源(仍在列表中时),否则第一个。
  String _resolveSourceLink(Channel channel) {
    if (channel.source.isEmpty) return '';
    final media = Provider.of<MediaProvider>(context, listen: false);
    final preferred = media.preferredSourceLink(channel.id);
    if (preferred != null && channel.source.any((s) => s.link == preferred)) {
      return preferred;
    }
    return channel.source.first.link;
  }

  void _switchToChannelDirect(Channel newChannel) {
    setState(() {
      _channel = newChannel;
      _sourceLink = _resolveSourceLink(newChannel);
      _currentIndex = _findChannelIndex(_channels, newChannel);
      _qualityOverrideUrl = null;
      _userLockedQuality = false;
      _weakNetworkMode = false;
      _hlsProbe = null;
      _hlsProbedLink = null;
      _audioTracks = [];
    });
    _flashZapOsd();
    _initializePlayer();
  }

  void _switchToChannelAt(int newIndex) {
    if (_channels.isEmpty || newIndex < 0 || newIndex >= _channels.length) {
      return;
    }
    final newChannel = _channels[newIndex];
    setState(() {
      _channel = newChannel;
      _sourceLink = _resolveSourceLink(newChannel);
      _currentIndex = newIndex;
      _qualityOverrideUrl = null;
      _userLockedQuality = false;
      _weakNetworkMode = false;
      _hlsProbe = null;
      _hlsProbedLink = null;
      _audioTracks = [];
    });
    _flashZapOsd();
    _initializePlayer();
  }

  void _switchChannel(int delta) {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    if (mediaProvider.channels.isNotEmpty) {
      _channels = mediaProvider.channels;
    }
    if (_channels.isEmpty) return;

    final baseIndex = _currentIndex >= 0
        ? _currentIndex
        : _findChannelIndex(_channels, _channel);
    int newIndex;
    if (baseIndex < 0) {
      newIndex = delta >= 0 ? 0 : _channels.length - 1;
    } else {
      newIndex = (baseIndex + delta) % _channels.length;
      if (newIndex < 0) newIndex += _channels.length;
    }

    Logger.debug('current:$baseIndex,new:$newIndex');
    _switchToChannelAt(newIndex);
  }

  void _flashZapOsd() {
    if (!mounted) return;
    setState(() => _zapOsdVisible = true);
    _zapOsdTimer?.cancel();
    _zapOsdTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _zapOsdVisible = false);
    });
  }

  void _onChannelDigit(int d) {
    _numberInput = '$_numberInput$d';
    if (_numberInput.length > 4) {
      _numberInput = _numberInput.substring(_numberInput.length - 4);
    }
    setState(() {});
    _numberTimer?.cancel();
    _numberTimer = Timer(
      const Duration(milliseconds: 1800),
      _commitChannelNumber,
    );
  }

  void _commitChannelNumber() {
    final n = int.tryParse(_numberInput);
    _numberInput = '';
    if (mounted) setState(() {});
    if (n == null || _channels.isEmpty) return;
    final idx = (n - 1).clamp(0, _channels.length - 1);
    if (idx != _currentIndex) _switchToChannelAt(idx);
  }

  void _handleKeyPress(RawKeyEvent event) {
    // 数字键选台:遥控器数字键累积输入频道号
    if (event is RawKeyDownEvent && !event.repeat) {
      final lbl = event.logicalKey.keyLabel;
      if (lbl.length == 1) {
        final c = lbl.codeUnitAt(0);
        if (c >= 0x30 && c <= 0x39) {
          _onChannelDigit(c - 0x30);
          return;
        }
      }
    }

    if (event is! RawKeyUpEvent) return;

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.contextMenu) {
      _toggleControlsVisibility();
      return;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _switchChannel(-1);
      return;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _switchChannel(1);
      return;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _showSourceSwitcher(context);
      return;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _showChannelSelectWidget(context);
      return;
    }

    if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
      if (key == LogicalKeyboardKey.escape) {
        if (_controlsVisible) {
          _closeControlsIfOpen();
        } else {
          _handleBack();
        }
      } else if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.space) {
        _toggleControlsVisibility();
      } else if (key == LogicalKeyboardKey.f5 ||
          key == LogicalKeyboardKey.keyR) {
        _initializePlayer();
      } else if (key == LogicalKeyboardKey.keyC) {
        _toggleWhisperSubtitles();
      }
    }
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (details.primaryVelocity == null) return;

    if (details.primaryVelocity! < 0) {
      _switchChannel(-1);
    } else if (details.primaryVelocity! > 0) {
      _switchChannel(1);
    }
  }

  void _maybeProbeHls({void Function(void Function())? setLocal}) {
    if (_hlsProbing || _sourceLink.isEmpty) return;
    if (_hlsProbedLink == _sourceLink && _hlsProbe != null) {
      if (setLocal != null) setLocal(() {});
      return;
    }
    _hlsProbing = true;
    final link = _sourceLink;
    probeHlsVariants(link, headers: _playSource.headers)
        .then((r) {
          _hlsProbing = false;
          if (!mounted) return;
          if (link != _sourceLink) {
            _maybeProbeHls();
            return;
          }
          _hlsProbe = r;
          _hlsProbedLink = link;
          if (setLocal != null) setLocal(() {});
          setState(() {});
        })
        .catchError((_) {
          _hlsProbing = false;
        });
  }

  void _showQualitySwitcher(BuildContext context) {
    if (_controlsVisible) {
      _closeControlsIfOpen();
    }
    final variants = _hlsProbe?.variants ?? const [];
    PlayerDialogs.showQualitySwitcher(context, variants, _qualityOverrideUrl, (
      variantUrl,
    ) async {
      setState(() {
        _qualityOverrideUrl = variantUrl;
        _userLockedQuality = variantUrl != null;
      });
      unawaited(_initializePlayer());
    });
  }

  void _showCastSheet(BuildContext context) {
    if (_controlsVisible) _closeControlsIfOpen();
    CastDeviceSheet.show(
      context,
      url: _playUrl,
      title: _channel.name,
      onCasted: () {
        if (!_hasBackend) return;
        _pauseIntended = true;
        _backend.pause();
      },
    );
  }

  void _showSleepTimer(BuildContext context) {
    if (_controlsVisible) _closeControlsIfOpen();
    final miniController = Provider.of<MiniPlayerController>(
      context,
      listen: false,
    );
    final sleepMsg = AppLocalizations.of(context)!.sleepStopped;
    PlayerDialogs.showSleepTimerSwitcher(context, (d) async {
      if (d == null) {
        sleepTimer.cancel();
      } else {
        sleepTimer.start(
          d,
          onFire: () {
            if (mounted && _hasBackend && !_handedOff) {
              _pauseIntended = true;
              _backend.pause();
              showToast(sleepMsg);
            } else if (miniController.backend != null) {
              miniController.backend!.pause();
              showToast(sleepMsg);
            }
          },
        );
      }
    });
  }

  void _showAudioTrackSwitcher(BuildContext context) {
    if (_controlsVisible) _closeControlsIfOpen();
    PlayerDialogs.showAudioTrackSwitcher(context, _audioTracks, (id) async {
      if (!_hasBackend) return;
      await _backend.selectAudioTrack(id);
      final t = await _backend.getAudioTracks();
      if (mounted) {
        setState(() => _audioTracks = t);
      }
    });
  }

  void _toggleWhisperSubtitles() {
    final source = _playSource;
    unawaited(
      _whisperController.toggle(streamUrl: _playUrl, headers: source.headers),
    );
  }

  void _showWhisperSheet(BuildContext context) {
    if (_controlsVisible) _closeControlsIfOpen();
    PlayerDialogs.showWhisperSheet(
      context,
      controller: _whisperController,
      onToggleStartStop: _toggleWhisperSubtitles,
    );
  }

  KeyEventResult _onInfoPanelKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_infoScroll.hasClients) return KeyEventResult.ignored;
    const step = 120.0;
    double? target;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      target = _infoScroll.offset + step;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      target = _infoScroll.offset - step;
    }
    if (target == null) return KeyEventResult.ignored;
    _infoScroll.animateTo(
      target.clamp(0.0, _infoScroll.position.maxScrollExtent),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
    );
    return KeyEventResult.handled;
  }

  void _showStreamInfoSheet(BuildContext context) {
    if (!_hasBackend) return;
    final screenW = MediaQuery.of(context).size.width;
    final w = (screenW * 0.34).clamp(280.0, screenW * 0.88);
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'StreamInfo',
      barrierDismissible: true,
      barrierColor: Colors.black26,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (sheetContext, __, ___) => Align(
        alignment: Alignment.centerRight,
        child: Focus(
          focusNode: _infoFocus,
          autofocus: true,
          onKeyEvent: _onInfoPanelKey,
          child: Container(
            width: w,
            height: MediaQuery.of(sheetContext).size.height,
            decoration: BoxDecoration(
              color: const Color(0xF012151C),
              border: Border(
                left: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
              ),
            ),
            child: SafeArea(
              child: StatefulBuilder(
                builder: (ctx, setLocal) {
                  _maybeProbeHls(setLocal: setLocal);
                  if (!_hasBackend) {
                    return const SizedBox.shrink();
                  }
                  return ListenableBuilder(
                    listenable: Listenable.merge([
                      if (_backend.diagnostics != null) _backend.diagnostics!,
                      _backend.notifier,
                    ]),
                    builder: (_, __) => _buildStreamInfoContent(sheetContext),
                  );
                },
              ),
            ),
          ),
        ),
      ),
      transitionBuilder: (_, anim, __, child) => SlideTransition(
        position: Tween(
          begin: const Offset(1, 0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    );
  }

  List<Widget> _buildVariantRows(Widget Function(String, String) row) {
    final p = _hlsProbe;
    if (_hlsProbing && p == null) return [row('', '探测中…')];
    if (p == null) return [row('', '—')];
    if (p.notHls) return [row('', '非 HLS(直链)')];
    if (p.error != null) return [row('', '探测失败: ${p.error}')];
    if (!p.isMaster || p.variants.isEmpty) {
      return [row('', '单档清单(无多码率可选)')];
    }
    final best = p.best;
    final rows = <Widget>[];
    for (final v in p.variants) {
      final isBest = v == best;
      final label = [
        v.resolution ?? '?',
        v.bitrateLabel,
        if (v.frameRate != null) '${v.frameRate}fps',
      ].join(' · ');
      rows.add(row(isBest ? '最高 ★' : '', label));
    }
    return rows;
  }

  Widget _buildStreamInfoContent(BuildContext sheetContext) {
    final l = AppLocalizations.of(context)!;
    final size = (_hasBackend && _backend.notifier.value.isInitialized)
        ? _backend.notifier.value.size
        : Size.zero;
    final res = size.width > 0
        ? '${size.width.toInt()}x${size.height.toInt()}'
        : '—';

    final i = {
      ..._streamInfo,
      if (_hasBackend) ...?_backend.diagnostics?.value,
    };
    String fmt(dynamic v) =>
        (v == null || v == -1 || v == '') ? '—' : v.toString();
    final theme = Theme.of(context).primaryColor;

    final vw = i['videoWidth'];
    final vRes = (vw is int && vw > 0) ? '${vw}x${i['videoHeight']}' : res;
    final vb = i['videoBitrate'];
    final vBitrate = (vb is int && vb > 0) ? '${vb ~/ 1000} kbps' : '—';
    String audioCodec() {
      final m = i['audioMime'];
      if (m == null) return '—';
      final sr = i['audioSampleRate'];
      final ch = i['audioChannels'];
      return [
        m,
        if (sr is int && sr > 0) '${sr}Hz',
        if (ch is int && ch > 0) '${ch}ch',
      ].join('  ');
    }

    Widget row(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              k,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
          Expanded(
            child: SelectableText(
              v,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        ],
      ),
    );
    Widget header(String t) => Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 2),
      child: Text(
        t,
        style: TextStyle(
          color: theme,
          fontSize: 13,
          fontWeight: FontWeight.bold,
        ),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: SingleChildScrollView(
          controller: _infoScroll,
          child: ValueListenableBuilder<bool>(
            valueListenable: useSurfaceView,
            builder: (_, surface, __) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      l.streamInfo,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const Spacer(),
                    InkWell(
                      onTap: () {
                        if (sheetContext.mounted) {
                          Navigator.of(sheetContext).pop();
                        }
                      },
                      child: const Icon(
                        Icons.close,
                        color: Colors.white70,
                        size: 20,
                      ),
                    ),
                  ],
                ),
                const Divider(color: Colors.white24, height: 12),
                row(l.infoSource, _sourceLink),
                row(
                  l.infoRenderSurface,
                  (_hasBackend && _backend is NativePlayerBackend)
                      ? 'SurfaceView (native)'
                      : (_hasBackend && _backend is MediaKitBackend)
                      ? 'Texture (libmpv/FFmpeg)'
                      : (surface ? 'SurfaceView (HW VPP)' : 'Texture'),
                ),
                row(l.infoActiveDecoder, () {
                  final d = i['videoDecoder'];
                  if (d == null || d == '' || d == -1) return '—';
                  final hw = i['videoHardware'];
                  return hw == true
                      ? '$d (硬解)'
                      : (hw == false ? '$d (软解)' : '$d');
                }()),
                row(l.infoPlayState, _playState.name),
                header(l.secVideo),
                row(l.infoResolution, vRes),
                row(l.infoVideoCodec, fmt(i['videoMime'])),
                row(l.infoBitrate, vBitrate),
                row(l.infoTtff, _ttffMs != null ? '$_ttffMs ms' : '—'),
                header(l.secAudio),
                row(l.infoAudioCodec, audioCodec()),
                row(l.infoAudioDecoder, fmt(i['audioDecoder'])),
                row(
                  'FFmpeg',
                  (_hasBackend && _backend is MediaKitBackend)
                      ? 'libmpv/FFmpeg'
                      : i['ffmpeg'] == true
                      ? '已启用(当前音轨软解)'
                      : ((_hasBackend && _backend is NativePlayerBackend)
                            ? '已启用'
                            : '—'),
                ),
                header(l.secNetwork),
                row(
                  l.infoBuffered,
                  i['bufferedMs'] is num
                      ? '${(i['bufferedMs'] / 1000).toStringAsFixed(1)} s'
                      : '—',
                ),
                row(
                  l.infoBandwidth,
                  i['bandwidthBps'] is num && i['bandwidthBps'] > 0
                      ? '${(i['bandwidthBps'] / 1000000).toStringAsFixed(1)} Mbps'
                      : '—',
                ),
                row(
                  l.infoDropped,
                  i['droppedFrames'] is num ? '${i['droppedFrames']}' : '—',
                ),
                row(
                  l.infoRebuffer,
                  i['rebufferCount'] is num ? '${i['rebufferCount']}' : '—',
                ),
                row(
                  l.infoFrameRate,
                  i['frameRate'] is num && i['frameRate'] > 0
                      ? '${(i['frameRate'] as num).toStringAsFixed(0)} fps'
                      : '—',
                ),
                row(
                  l.infoHdr,
                  i['isHdr'] == true ? '是' : (i['isHdr'] == false ? '否' : '—'),
                ),
                header(l.secRecovery),
                row(
                  l.infoLastError,
                  _hasBackend
                      ? (_backend.notifier.value.errorDescription ?? '—')
                      : '—',
                ),
                row(l.infoRetries, '$_retryTimes'),
                header(l.secVariants),
                ..._buildVariantRows(row),
                const SizedBox(height: 6),
                Text(
                  l.infoTier2Hint,
                  style: const TextStyle(color: Colors.white38, fontSize: 10),
                ),
                const SizedBox(height: 8),
                if (!Platform.isAndroid &&
                    _hasBackend &&
                    _backend is VideoPlayerBackend)
                  ElevatedButton.icon(
                    onPressed: () => setUseSurfaceView(!surface),
                    icon: const Icon(Icons.hd, size: 18),
                    label: Text(
                      surface
                          ? '${l.infoSwitchRender} → Texture'
                          : '${l.infoSwitchRender} → SurfaceView',
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  int get _distinctSourceCount {
    final seen = <String>{};
    for (final s in _channel.source) {
      seen.add(s.link);
    }
    return seen.length;
  }

  Widget _buildLoadingView() {
    final l = AppLocalizations.of(context)!;
    final retryAttempt = _retryTimes > 0 ? _retryTimes : _bufferingRetryTimes;
    final status = retryAttempt > 0
        ? l.reloadingAttempt(retryAttempt)
        : l.loading;
    final logo = _channel.logo;
    final title = _channel.name.isNotEmpty ? _channel.name : _channel.id;
    final curProg = programmeInfo.$2;
    final logoCacheWidth = (68 * MediaQuery.of(context).devicePixelRatio)
        .round()
        .clamp(68, 256);
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 340),
        margin: const EdgeInsets.symmetric(horizontal: 24),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
        decoration: BoxDecoration(
          color: const Color(0xCC12151C),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
              ),
              clipBehavior: Clip.antiAlias,
              alignment: Alignment.center,
              child: (logo != null && logo.isNotEmpty)
                  ? Padding(
                      padding: const EdgeInsets.all(12),
                      child: CachedNetworkImage(
                        imageUrl: logo,
                        memCacheWidth: logoCacheWidth,
                        fit: BoxFit.contain,
                        errorWidget: (_, __, ___) => Icon(
                          Icons.live_tv_rounded,
                          color: AppTokens.brand,
                          size: 36,
                        ),
                      ),
                    )
                  : Icon(
                      Icons.live_tv_rounded,
                      color: AppTokens.brand,
                      size: 36,
                    ),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (curProg != null && curProg.title.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                curProg.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white60, fontSize: 13),
              ),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: AppTokens.brand,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              status,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFailedView(BuildContext context) {
    final title = _channel.name.isNotEmpty ? _channel.name : _channel.id;
    final multiSource = _distinctSourceCount > 1;
    final rawDesc =
        _lastErrorDescription ??
        (_hasBackend ? _backend.notifier.value.errorDescription : null);
    final diagnosis = PlaybackErrorClassifier.classify(
      errorDescription: rawDesc,
      httpStatus: _lastHttpStatus,
      url: _playUrl,
    );
    final engineName = _lastErrorEngine.isNotEmpty
        ? _lastErrorEngine
        : (_playbackPlan?.current.name ?? '—');
    final formatName = _playUrl.isEmpty
        ? '—'
        : _playSource.format.name.toUpperCase();
    final retryCount = _retryTimes > 0 ? _retryTimes : _totalErrorAttempts;

    return PlayerErrorOverlay(
      channelTitle: title,
      sourceUrl: _playUrl,
      diagnosis: diagnosis,
      engineName: engineName,
      streamFormat: formatName,
      retryCount: retryCount,
      hasMultipleSources: multiSource,
      onRefresh: () {
        _weakNetworkMode = false;
        _initializePlayer(fresh: true);
      },
      onSwitchSource: multiSource ? () => _showSourceSwitcher(context) : null,
      onBack: _handleBack,
    );
  }

  void _setSurfaceFullscreen() {
    if (!mounted || !_hasBackend) return;
    _backend.setSurfaceBounds(null, MediaQuery.of(context).devicePixelRatio);
  }

  void _setPipEligible(bool eligible) {
    if (!Platform.isAndroid || _isTv) return;
    final v = _hasBackend ? _backend.notifier.value : const XPlayerValue();
    final liveAllowed =
        eligible &&
        pipOnLeave.value &&
        _hasBackend &&
        isLiveVideoContent(url: _playUrl, value: v);
    _pipChannel.invokeMethod('setEligible', {
      'eligible': liveAllowed,
      'width': v.size.width > 0 ? v.size.width.round() : 16,
      'height': v.size.height > 0 ? v.size.height.round() : 9,
    });
  }

  void _setSurfaceMini() {
    if (!_hasBackend) return;
    final isAndroidMobile =
        defaultTargetPlatform == TargetPlatform.android && !_isTv;
    final media = MediaQuery.of(context);
    final rect = miniVideoRect(
      media.size,
      media.padding,
      videoOnly: isAndroidMobile,
    );
    _backend.setSurfaceBounds(rect, media.devicePixelRatio);
  }

  /// 返回:小窗开 && 在播 && (Android 手机版仅限直播视频画面) → 交接小窗续播(不销毁);否则正常关闭。
  void _handleBack() {
    final mini = Provider.of<MiniPlayerController>(context, listen: false);
    if (!_hasBackend) {
      mini.clearReference();
      Navigator.of(context).pop();
      return;
    }
    final v = _backend.notifier.value;
    final isAndroidMobile =
        defaultTargetPlatform == TargetPlatform.android && !_isTv;
    final liveEligible =
        !isAndroidMobile || isLiveVideoContent(url: _playUrl, value: v);
    if (miniPlayerOnExit.value &&
        _hasBackend &&
        v.isPlaying &&
        !v.hasError &&
        liveEligible) {
      _handedOff = true;
      _setSurfaceMini();
      final favs = Provider.of<MediaProvider>(
        context,
        listen: false,
      ).favoriteChannels;
      mini.enterMini(_backend, _channel, favs);
    } else {
      mini.clearReference();
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final backendReady =
        _hasBackend &&
        _backend.notifier.value.isInitialized &&
        _backend.notifier.value.aspectRatio > 0;

    final isTv = context.select<GlobalProvider, bool>((g) => g.isTV);
    final isAndroidMobile =
        defaultTargetPlatform == TargetPlatform.android && !isTv;

    // Android mobile Picture-in-Picture pop-up view: display ONLY live video content
    // without background chrome, buttons, subtitles, OSDs, or status badges.
    if (isAndroidMobile && _inPip) {
      final liveReady =
          backendReady &&
          isLiveVideoContent(url: _playUrl, value: _backend.notifier.value);
      return Scaffold(
        backgroundColor: (_hasBackend && _backend is NativePlayerBackend)
            ? Colors.transparent
            : Colors.black,
        body: Center(
          child: liveReady ? _backend.buildView() : const SizedBox.shrink(),
        ),
      );
    }

    final showQuickBack =
        !isTv &&
        !_controlsVisible &&
        (_playState == PlayState.loading ||
            _playState == PlayState.retrying ||
            !backendReady);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_controlsVisible) {
          _closeControlsIfOpen();
          if (mounted) setState(() {});
          return;
        }
        _handleBack();
      },
      child: RawKeyboardListener(
        focusNode: _focusNode,
        onKey: _handleKeyPress,
        child: GestureDetector(
          onVerticalDragEnd: isAndroidMobile ? null : _onVerticalDragEnd,
          onHorizontalDragEnd: null,
          onTap: _toggleControlsVisibility,
          child: Scaffold(
            backgroundColor: (_hasBackend && _backend is NativePlayerBackend)
                ? Colors.transparent
                : Colors.black,
            body: Stack(
              fit: StackFit.expand,
              children: [
                if (_playState == PlayState.failed ||
                    _playState == PlayState.loading ||
                    _playState == PlayState.retrying ||
                    !backendReady)
                  const Positioned.fill(
                    child: BgWrapper(child: SizedBox.shrink()),
                  ),
                Center(
                  child: Stack(
                    fit: StackFit.loose,
                    children: [
                      if (_playState == PlayState.failed)
                        _buildFailedView(context)
                      else if (_playState == PlayState.loading ||
                          _playState == PlayState.retrying)
                        _buildLoadingView()
                      else if (backendReady)
                        _backend.buildView()
                      else
                        _buildLoadingView(),
                      if (_playState == PlayState.buffering)
                        Positioned.fill(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 12,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xE012151C),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.12),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.3,
                                      color: AppTokens.brand,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Text(
                                    AppLocalizations.of(context)!.buffering,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (showQuickBack)
                  Positioned(
                    left: 14,
                    top: 10,
                    child: SafeArea(
                      child: XIconButton(
                        icon: Icons.arrow_back_rounded,
                        tooltipMessage: AppLocalizations.of(context)!.back,
                        onPressed: _handleBack,
                      ),
                    ),
                  ),
                if (_zapOsdVisible)
                  Positioned(
                    left: 20,
                    top: 16,
                    child: SafeArea(
                      child: IgnorePointer(child: _buildZapOsd()),
                    ),
                  ),
                if (_numberInput.isNotEmpty)
                  Positioned(
                    right: 20,
                    top: 16,
                    child: SafeArea(
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xE612151C),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: AppTokens.brand.withValues(alpha: 0.45),
                            ),
                          ),
                          child: Text(
                            _numberInput,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 36,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 1.5,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                _buildWhisperSubtitleOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWhisperSubtitleOverlay() {
    return Positioned(
      left: 24,
      right: 24,
      bottom: 26,
      child: ListenableBuilder(
        listenable: _whisperController,
        builder: (context, _) {
          if (!_whisperController.isEnabled) {
            return const SizedBox.shrink();
          }
          final l = AppLocalizations.of(context)!;
          final caption = _whisperController.currentCaption;
          final downloading = _whisperController.isDownloadingModel;
          final pct = (_whisperController.downloadProgress * 100).round();
          final statusText = downloading
              ? '${l.whisperDownloading} $pct%'
              : _whisperController.hasError
              ? l.whisperError
              : '${l.whisperListening} · ${_whisperController.activeLanguageBadge}';

          return SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 880),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => _showWhisperSheet(context),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: caption.isNotEmpty ? 18 : 14,
                        vertical: caption.isNotEmpty ? 10 : 7,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xE610131A),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x73000000),
                            blurRadius: 16,
                            offset: Offset(0, 4),
                          ),
                        ],
                      ),
                      child: caption.isNotEmpty
                          ? Text(
                              caption,
                              textAlign: TextAlign.center,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 17.5,
                                height: 1.35,
                                fontWeight: FontWeight.w600,
                                decoration: TextDecoration.none,
                              ),
                            )
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (downloading ||
                                    _whisperController.isTranscribing) ...[
                                  SizedBox(
                                    width: 13,
                                    height: 13,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: AppTokens.brand,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                ] else ...[
                                  Icon(
                                    _whisperController.hasError
                                        ? Icons.error_outline_rounded
                                        : Icons.closed_caption_rounded,
                                    size: 15,
                                    color: _whisperController.hasError
                                        ? Colors.redAccent
                                        : AppTokens.brand,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Flexible(
                                  child: Text(
                                    statusText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w500,
                                      decoration: TextDecoration.none,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildZapOsd() {
    final nowTs = DateTime.now();
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final info = mediaProvider.currentAndNextProgramme(_channel.id, nowTs);
    final cur = info.$2;
    final next = info.$3;
    double? curProgress;
    if (cur != null) {
      final totalSec = cur.stop.difference(cur.start).inSeconds;
      final elapsedSec = nowTs.difference(cur.start).inSeconds;
      if (totalSec > 0) curProgress = (elapsedSec / totalSec).clamp(0.0, 1.0);
    }
    final osdCacheHeight = (44 * MediaQuery.of(context).devicePixelRatio)
        .round()
        .clamp(44, 256);
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xE612151C),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 16,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_channel.logo != null && _channel.logo!.isNotEmpty) ...[
              Container(
                width: 44,
                height: 44,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: CachedNetworkImage(
                  imageUrl: _channel.logo!,
                  height: 34,
                  memCacheHeight: osdCacheHeight,
                  fit: BoxFit.contain,
                  errorWidget: (_, __, ___) => Icon(
                    Icons.live_tv_rounded,
                    color: AppTokens.brand,
                    size: 22,
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_currentIndex >= 0) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.brand.withValues(alpha: 0.20),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '${_currentIndex + 1}',
                            style: TextStyle(
                              color: AppTokens.brand,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          _channel.name.isNotEmpty
                              ? _channel.name
                              : _channel.id,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            decoration: TextDecoration.none,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  if (cur != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      cur.title,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        decoration: TextDecoration.none,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (curProgress != null) ...[
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: curProgress,
                          minHeight: 2.5,
                          backgroundColor: Colors.white.withValues(alpha: 0.16),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            AppTokens.brand,
                          ),
                        ),
                      ),
                    ],
                  ],
                  if (next != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      '${AppLocalizations.of(context)!.epgNext} ${next.title}',
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                        decoration: TextDecoration.none,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
