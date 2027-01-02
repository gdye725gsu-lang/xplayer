import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 播放渲染模式:
/// - true  = SurfaceView(video_player 的 platformView,Hybrid Composition 真 SurfaceView,
///           解码输出直接进显示合成器,吃电视硬件 VPP/锐化 → 电视上更清晰);
/// - false = 纹理(textureView,走 Flutter GPU 纹理,兼容性最好,但绕开硬件 VPP)。
final ValueNotifier<bool> useSurfaceView = ValueNotifier<bool>(false);
const String _kRenderKey = 'player_use_surface_view';

Future<void> setUseSurfaceView(bool v) async {
  useSurfaceView.value = v;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kRenderKey, v);
  } catch (_) {}
}

/// 播放引擎:true = 原生 Android 引擎(SurfaceView,吃硬件 VPP);false = video_player。
final ValueNotifier<bool> useNativeEngine = ValueNotifier<bool>(true);
const String _kNativeEngineKey = 'player_use_native_engine';

Future<void> setUseNativeEngine(bool v) async {
  useNativeEngine.value = v;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kNativeEngineKey, v);
  } catch (_) {}
}

/// 首页「收藏」行显示开关(默认开)。
final ValueNotifier<bool> showFavoritesRow = ValueNotifier<bool>(true);
const String _kShowFavRowKey = 'home_show_favorites_row';

Future<void> setShowFavoritesRow(bool v) async {
  showFavoritesRow.value = v;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kShowFavRowKey, v);
  } catch (_) {}
}

/// 返回首页后小窗续播(默认开)。
final ValueNotifier<bool> miniPlayerOnExit = ValueNotifier<bool>(true);
const String _kMiniOnExitKey = 'mini_player_on_exit';

Future<void> setMiniPlayerOnExit(bool v) async {
  miniPlayerOnExit.value = v;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kMiniOnExitKey, v);
  } catch (_) {}
}

/// 回桌面系统画中画(仅 Android;默认开)。
final ValueNotifier<bool> pipOnLeave = ValueNotifier<bool>(true);
const String _kPipOnLeaveKey = 'pip_on_leave';

Future<void> setPipOnLeave(bool v) async {
  pipOnLeave.value = v;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kPipOnLeaveKey, v);
  } catch (_) {}
}

/// 单次批量读取所有播放器与首页启动偏好，减少冷启动与同步导入阶段重复的平台通道往返。
Future<void> loadAllStartupSettings([SharedPreferences? existingPrefs]) async {
  try {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    useSurfaceView.value = prefs.getBool(_kRenderKey) ?? false;
    useNativeEngine.value = prefs.getBool(_kNativeEngineKey) ?? true;
    showFavoritesRow.value = prefs.getBool(_kShowFavRowKey) ?? true;
    miniPlayerOnExit.value = prefs.getBool(_kMiniOnExitKey) ?? true;
    pipOnLeave.value = prefs.getBool(_kPipOnLeaveKey) ?? true;
  } catch (_) {}
}
