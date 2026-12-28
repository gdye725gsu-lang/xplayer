import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

/// 缓存文件信息
class CachedFileInfo {
  final String filePath;
  final String version;
  final int fileSize;
  final DateTime modifiedTime;

  CachedFileInfo({
    required this.filePath,
    required this.version,
    required this.fileSize,
    required this.modifiedTime,
  });

  /// 格式化文件大小
  String get formattedSize {
    if (fileSize < 1024) {
      return '$fileSize B';
    } else if (fileSize < 1024 * 1024) {
      return '${(fileSize / 1024).toStringAsFixed(1)} KB';
    } else {
      return '${(fileSize / 1024 / 1024).toStringAsFixed(1)} MB';
    }
  }

  /// 格式化修改时间（相对时间）
  String get formattedTime {
    final now = DateTime.now();
    final diff = now.difference(modifiedTime);

    if (diff.inDays > 0) {
      return '${diff.inDays}天前';
    } else if (diff.inHours > 0) {
      return '${diff.inHours}小时前';
    } else if (diff.inMinutes > 0) {
      return '${diff.inMinutes}分钟前';
    } else {
      return '刚刚';
    }
  }
}

/// 更新缓存管理类
class UpdateCache {
  UpdateCache._();

  static const String _cachedFilePathKey = 'cached_update_file_path';
  static const String _cachedVersionKey = 'cached_update_version';
  static const String _cachedUrlKey = 'cached_update_url';
  static const String _cachedTimestampKey = 'cached_update_timestamp';
  static final RegExp _versionRegex = RegExp(r'([0-9]+\.[0-9]+\.[0-9]+)');

  /// 检查是否有已完成下载、未过期且与当前 URL（含 ABI）完全匹配的缓存安装包。
  static Future<CachedFileInfo?> checkCachedFileInfoForUrl(
    String downloadUrl,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cachedPath = prefs.getString(_cachedFilePathKey);
      final cachedUrl = prefs.getString(_cachedUrlKey);
      if (cachedPath == null || cachedPath.isEmpty) return null;

      // URL 不一致（例如不同版本或不同 ABI 拆分包）则不能混用旧缓存
      if (cachedUrl != null && cachedUrl != downloadUrl) {
        return null;
      }

      final uri = Uri.tryParse(downloadUrl);
      final fileName =
          (uri != null && uri.pathSegments.isNotEmpty) ? uri.pathSegments.last : '';
      final urlVersion = _versionRegex.firstMatch(fileName)?.group(1);
      final savedVersion = prefs.getString(_cachedVersionKey);
      final version = urlVersion ?? savedVersion;
      if (version == null ||
          (savedVersion != null && urlVersion != null && savedVersion != urlVersion)) {
        return null;
      }

      final timestamp = prefs.getInt(_cachedTimestampKey) ?? 0;
      if (timestamp > 0) {
        final age = DateTime.now().difference(
          DateTime.fromMillisecondsSinceEpoch(timestamp),
        );
        if (age.inDays > 7) {
          await _clearPrefsAndFile(prefs, cachedPath);
          return null;
        }
      }

      final file = File(cachedPath);
      if (!await file.exists()) {
        await _clearPrefsAndFile(prefs, null);
        return null;
      }
      final fileStat = await file.stat();
      if (fileStat.size <= 0) {
        await _clearPrefsAndFile(prefs, cachedPath);
        return null;
      }

      return CachedFileInfo(
        filePath: cachedPath,
        version: version,
        fileSize: fileStat.size,
        modifiedTime: fileStat.modified,
      );
    } catch (_) {
      return null;
    }
  }

  /// 保存已完成下载的安装包路径到缓存
  static Future<void> saveFilePath(
    String filePath,
    String version, {
    String? downloadUrl,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cachedFilePathKey, filePath);
      await prefs.setString(_cachedVersionKey, version);
      if (downloadUrl != null) {
        await prefs.setString(_cachedUrlKey, downloadUrl);
      }
      await prefs.setInt(
        _cachedTimestampKey,
        DateTime.now().millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  static Future<void> _clearPrefsAndFile(
    SharedPreferences prefs,
    String? filePath,
  ) async {
    if (filePath != null) {
      try {
        final f = File(filePath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await prefs.remove(_cachedFilePathKey);
    await prefs.remove(_cachedVersionKey);
    await prefs.remove(_cachedUrlKey);
    await prefs.remove(_cachedTimestampKey);
  }
}
