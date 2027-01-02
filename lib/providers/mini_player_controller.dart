import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Rect, Size, EdgeInsets;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver, AppLifecycleState;
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/services/player/x_player_backend.dart';

enum PlayerMode { none, fullscreen, mini }

/// 小窗几何(overlay 布局与原生 SurfaceView 矩形共用,避免两处漂移)。
const double kMiniMargin = 12; // 距屏幕右/下边距
const double kMiniHeader = 26; // 顶部操作条高(放 X/展开,露出在视频之上)

/// 小窗卡片整体矩形(右上角)。平板/TV(shortestSide>=600)用更大尺寸。
/// [videoOnly] 为 true 时(Android 手机版小窗视图)不保留顶部操作条,仅展示纯净直播画面。
Rect miniCardRect(Size screen, EdgeInsets padding, {bool videoOnly = false}) {
  final isLarge = screen.shortestSide >= 600; // 平板 / TV
  final w = isLarge
      ? (screen.width * 0.34).clamp(320.0, 520.0)
      : (screen.width * 0.46).clamp(200.0, 300.0);
  final headerH = videoOnly ? 0.0 : kMiniHeader;
  final h = w * 9 / 16 + headerH;
  final left = screen.width - w - kMiniMargin - padding.right;
  final top = kMiniMargin + padding.top; // 右上角
  return Rect.fromLTWH(left, top, w, h);
}

/// 卡片去掉顶部操作条后的视频子矩形(原生 SurfaceView 置顶渲染于此)。
Rect miniVideoRect(Size screen, EdgeInsets padding, {bool videoOnly = false}) {
  final c = miniCardRect(screen, padding, videoOnly: videoOnly);
  final headerH = videoOnly ? 0.0 : kMiniHeader;
  return Rect.fromLTWH(c.left, c.top + headerH, c.width, c.height - headerH);
}

/// 判断当前播放内容是否为可在小窗/画中画展示的直播视频画面(排除点播文件与无视频轨音频流)。
bool isLiveVideoContent({required String url, required XPlayerValue value}) {
  if (!value.isInitialized || value.hasError) return false;
  if (value.size.width <= 0 || value.size.height <= 0) return false;
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final path = (Uri.tryParse(trimmed)?.path ?? trimmed).toLowerCase();
  const vodFileExts = <String>[
    '.mp4',
    '.m4v',
    '.mkv',
    '.mov',
    '.avi',
    '.webm',
    '.wmv',
    '.mp3',
    '.m4a',
    '.aac',
    '.flac',
    '.wav',
    '.ogg',
    '.opus',
  ];
  if (vodFileExts.any(path.endsWith)) return false;
  return true;
}

/// 跨路由持有播放器 backend,实现返回首页后的小窗续播。
/// 「交接」模型:PlayerScreen 全屏时驱动 backend;返回时 enterMini 把 backend 交给本控制器
/// (不销毁);重开时 take() 取回。
class MiniPlayerController extends ChangeNotifier with WidgetsBindingObserver {
  MiniPlayerController() {
    WidgetsBinding.instance.addObserver(this);
  }

  XPlayerBackend? _backend;
  Channel? _channel;
  List<Channel> _favorites = const [];
  PlayerMode _mode = PlayerMode.none;
  bool _disposed = false;

  /// 切后台(如按 HOME 退到电视桌面)时,暂停小窗续播,避免后台还在出声。
  /// 全屏播放页的暂停由 PlayerScreen 自己处理,这里只管小窗态。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (hasMini) _backend?.pause();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    final owned = _mode == PlayerMode.mini ? _backend : null;
    _backend = null;
    _channel = null;
    _mode = PlayerMode.none;
    if (owned != null) {
      owned.dispose();
    }
    super.dispose();
  }

  XPlayerBackend? get backend => _backend;
  Channel? get channel => _channel;
  List<Channel> get favorites => _favorites;
  PlayerMode get mode => _mode;
  bool get hasMini => _mode == PlayerMode.mini && _backend != null;

  /// 若在 build/layout 阶段被调用(如新路由 initState 里 take()),延后到帧末通知,
  /// 否则 Consumer 的重建会被吞掉(小窗浮层不刷新/不消失)。
  void _safeNotify() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  void attachFullscreen(
    XPlayerBackend backend,
    Channel channel,
    List<Channel> favorites,
  ) {
    _backend = backend;
    _channel = channel;
    _favorites = favorites;
    _mode = PlayerMode.fullscreen;
    _safeNotify();
  }

  void enterMini(
    XPlayerBackend backend,
    Channel channel,
    List<Channel> favorites,
  ) {
    _backend = backend;
    _channel = channel;
    _favorites = favorites;
    _mode = PlayerMode.mini;
    _safeNotify();
  }

  XPlayerBackend? take() {
    if (_backend == null) return null;
    _mode = PlayerMode.fullscreen;
    _safeNotify();
    return _backend;
  }

  Future<void> close() async {
    final b = _backend;
    _backend = null;
    _channel = null;
    _mode = PlayerMode.none;
    _safeNotify();
    await b?.pause();
    await b?.dispose();
  }

  void clearReference() {
    _backend = null;
    _channel = null;
    _mode = PlayerMode.none;
    _safeNotify();
  }
}
