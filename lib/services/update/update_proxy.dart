import 'package:flutter/services.dart' show ServicesBinding;
import 'package:shared_preferences/shared_preferences.dart';

/// 在线更新与直播源拉取使用的 HTTP 代理（`host:port`）。
class UpdateProxy {
  UpdateProxy._();

  static const String prefKey = 'update_proxy';
  static final RegExp _schemePrefixRegex = RegExp(
    r'^[a-zA-Z][a-zA-Z0-9+.\-]*://',
  );

  /// 归一化用户输入为 `host:port`:去掉 http(s):// 等 scheme 前缀、首尾空白与末尾路径。
  static String? normalize(String? raw) {
    var v = (raw ?? '').trim();
    if (v.isEmpty) return null;
    v = v.replaceFirst(_schemePrefixRegex, '');
    final slash = v.indexOf('/');
    if (slash >= 0) v = v.substring(0, slash);
    v = v.trim();
    return v.isEmpty ? null : v;
  }

  static Future<SharedPreferences?> _tryPrefs() async {
    try {
      ServicesBinding.instance;
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  /// 读取已保存的代理（`host:port`）；未设置返回 null。
  static Future<String?> get() async {
    final prefs = await _tryPrefs();
    if (prefs == null) return null;
    return normalize(prefs.getString(prefKey));
  }

  /// 保存代理；传空字符串/ null 则清除（恢复直连）。带 http(s):// 也兼容。
  static Future<void> set(String? value) async {
    final prefs = await SharedPreferences.getInstance();
    final v = normalize(value);
    if (v == null) {
      await prefs.remove(prefKey);
    } else {
      await prefs.setString(prefKey, v);
    }
  }

  static const String _useUpdateKey = 'proxy_use_update';
  static const String _useSourceKey = 'proxy_use_source';

  /// 是否将代理用于「应用更新下载」(默认 开,保持原有行为)。
  static Future<bool> getUseForUpdate() async {
    final prefs = await _tryPrefs();
    return prefs?.getBool(_useUpdateKey) ?? true;
  }

  static Future<void> setUseForUpdate(bool v) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_useUpdateKey, v);
  }

  /// 是否将代理用于「拉取直播源 / EPG」(默认 关)。
  static Future<bool> getUseForSource() async {
    final prefs = await _tryPrefs();
    return prefs?.getBool(_useSourceKey) ?? false;
  }

  static Future<void> setUseForSource(bool v) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_useSourceKey, v);
  }

  /// 更新下载用代理:仅当「用于更新」开启且已配置时返回 `host:port`,否则 null。
  static Future<String?> forUpdate() async {
    final prefs = await _tryPrefs();
    if (prefs == null) return null;
    if (!(prefs.getBool(_useUpdateKey) ?? true)) return null;
    return normalize(prefs.getString(prefKey));
  }

  /// 拉取直播源 / EPG 用代理:仅当「用于直播源」开启且已配置时返回 `host:port`,否则 null。
  static Future<String?> forSource() async {
    final prefs = await _tryPrefs();
    if (prefs == null) return null;
    if (!(prefs.getBool(_useSourceKey) ?? false)) return null;
    return normalize(prefs.getString(prefKey));
  }
}
