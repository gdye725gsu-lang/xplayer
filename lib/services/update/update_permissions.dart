import 'dart:io';
import 'package:permission_handler/permission_handler.dart';

/// 更新权限管理类
class UpdatePermissions {
  UpdatePermissions._();

  /// 检查和申请权限（下载目录为应用专属外部目录，仅需请求安装包权限）
  static Future<bool> checkAndRequestPermissions() async {
    if (!Platform.isAndroid) return true;

    try {
      final installStatus = await Permission.requestInstallPackages.status;
      if (!installStatus.isGranted) {
        final result = await Permission.requestInstallPackages.request();
        if (!result.isGranted) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 打开应用设置页面
  static Future<bool> openSettings() async {
    try {
      return await openAppSettings();
    } catch (_) {
      return false;
    }
  }
}
