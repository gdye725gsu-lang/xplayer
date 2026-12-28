import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'update_proxy.dart';
import 'update_result.dart';

/// 更新检查管理类
class UpdateChecker {
  UpdateChecker._();

  static const List<String> randomUserAgents = [
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36',
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/119.0.0.0 Safari/537.36',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:109.0) Gecko/20100101 Firefox/119.0',
  ];

  static String generateRandomUserAgent() {
    final idx = DateTime.now().millisecondsSinceEpoch % randomUserAgents.length;
    return randomUserAgents[idx];
  }

  /// 检查更新信息
  static Future<UpdateResult> checkUpdate() async {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(minutes: 2),
      ),
    );
    final proxy = await UpdateProxy.forUpdate();
    if (proxy != null) {
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = HttpClient();
          client.findProxy = (_) => 'PROXY $proxy';
          return client;
        },
      );
    }

    try {
      final currentInfo = await _getAppInfo();
      final currentVersion = _normalizeVersion(currentInfo.version);

      Response? resp;
      int attempts = 0;
      const maxAttempts = 3;

      while (attempts < maxAttempts) {
        attempts++;
        try {
          resp = await dio.get(
            'https://api.github.com/repos/TNT-Likely/xplayer/releases/latest',
            options: Options(
              headers: {
                'Accept': 'application/vnd.github+json',
                'User-Agent': generateRandomUserAgent(),
              },
            ),
          );
          if (resp.statusCode == 200) {
            break;
          }
          if (attempts < maxAttempts) {
            await Future.delayed(const Duration(seconds: 1));
          }
        } catch (e) {
          if (attempts == maxAttempts) rethrow;
          await Future.delayed(const Duration(seconds: 1));
        }
      }

      if (resp != null && resp.statusCode == 200) {
        final data = resp.data;
        final latestVersion = _normalizeVersion(data['tag_name']);

        print('[UpdateChecker] 最新版本: $latestVersion');

        if (_isNewerVersion(latestVersion, currentVersion)) {
          // 找到对应平台的下载链接
          final assets = data['assets'] as List;
          String? downloadUrl;

          if (Platform.isAndroid) {
            // Android:按设备 ABI 选对应的拆分包(否则 32 位设备/盒子装 arm64 包会"不兼容")
            downloadUrl = await _pickAndroidApkUrl(assets);
          } else {
            final String platformExt;
            if (Platform.isWindows) {
              // 安装包(原来是 -windows-x64.zip,改名后匹配不到 → "找不到相关文件")
              platformExt = '-windows-x64-setup.exe';
            } else if (Platform.isMacOS) {
              platformExt = '-macos.dmg';
            } else if (Platform.isLinux) {
              platformExt = '-linux-x64.tar.gz';
            } else {
              return UpdateResult(
                hasUpdate: false,
                message: '当前平台不支持自动更新',
              );
            }
            for (final asset in assets) {
              final assetName = asset['name'].toString();
              if (assetName.endsWith(platformExt)) {
                downloadUrl = asset['browser_download_url'];
                break;
              }
            }
          }

          if (downloadUrl != null) {
            return UpdateResult(
              hasUpdate: true,
              version: latestVersion,
              downloadUrl: downloadUrl,
              releaseNotes: data['body'] ?? '',
            );
          } else {
            return UpdateResult(
              hasUpdate: false,
              message: '未找到适合当前平台的安装包',
            );
          }
        } else {
          return UpdateResult.alreadyLatest(latestVersion);
        }
      } else {
        final statusCode = resp?.statusCode ?? 'unknown';
        return UpdateResult.checkFailed('HTTP $statusCode');
      }
    } catch (e) {
      return UpdateResult.checkFailed('$e');
    } finally {
      dio.close();
    }
  }

  /// Android：在多 ABI 拆分包里选出最匹配当前设备的 apk。
  /// 命名约定：arm64-v8a 主包为不带后缀的 `xplayer-<ver>.apk`；其余为 `-<abi>.apk`；兜底 `-universal.apk`。
  static Future<String?> _pickAndroidApkUrl(List assets) async {
    final apks = <String, String>{};
    for (final a in assets) {
      final name = a['name'].toString();
      if (name.endsWith('.apk')) {
        apks[name] = a['browser_download_url'].toString();
      }
    }
    if (apks.isEmpty) return null;

    List<String> abis = const [];
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      abis = info.supportedAbis; // 按设备优先级排序
    } catch (_) {}

    // 主包(arm64,不带 ABI 后缀,也不是 universal)
    bool isMainApk(String n) =>
        !n.contains('-armeabi-v7a') &&
        !n.contains('-x86') &&
        !n.contains('-universal');

    String? urlForAbi(String abi) {
      for (final n in apks.keys) {
        if (n.endsWith('-$abi.apk')) return apks[n];
      }
      if (abi == 'arm64-v8a') {
        for (final n in apks.keys) {
          if (isMainApk(n)) return apks[n];
        }
      }
      return null;
    }

    for (final abi in abis) {
      final url = urlForAbi(abi);
      if (url != null) {
        print('[UpdateChecker] 按 ABI=$abi 选择安装包');
        return url;
      }
    }
    // 兜底：通用包
    for (final n in apks.keys) {
      if (n.contains('-universal')) return apks[n];
    }
    // 最后：主包(arm64)或任意 apk
    for (final n in apks.keys) {
      if (isMainApk(n)) return apks[n];
    }
    return apks.values.first;
  }

  // 辅助方法
  static Future<AppInfo> _getAppInfo() async {
    final p = await PackageInfo.fromPlatform();
    return AppInfo(p.version, p.buildNumber);
  }

  static String _normalizeVersion(String version) {
    String normalized = version;
    if (normalized.startsWith('v')) {
      normalized = normalized.substring(1);
    }
    if (normalized.startsWith('dev-')) {
      normalized = normalized.substring(4);
    }
    final dashIndex = normalized.indexOf('-');
    if (dashIndex != -1) {
      normalized = normalized.substring(0, dashIndex);
    }
    return normalized;
  }

  static bool _isNewerVersion(String newVersion, String currentVersion) {
    final newParts = newVersion
        .split('.')
        .map(int.tryParse)
        .where((e) => e != null)
        .cast<int>()
        .toList();
    final currentParts = currentVersion
        .split('.')
        .map(int.tryParse)
        .where((e) => e != null)
        .cast<int>()
        .toList();

    final maxLength =
        [newParts.length, currentParts.length].reduce((a, b) => a > b ? a : b);
    while (newParts.length < maxLength) {
      newParts.add(0);
    }
    while (currentParts.length < maxLength) {
      currentParts.add(0);
    }

    for (int i = 0; i < maxLength; i++) {
      if (newParts[i] > currentParts[i]) return true;
      if (newParts[i] < currentParts[i]) return false;
    }

    return false;
  }
}
