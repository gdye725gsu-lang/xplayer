import 'dart:io';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

/// 数据库恢复工具：用于在迁移前创建数据库备份
class PlaylistDatabaseRecovery {
  PlaylistDatabaseRecovery._();

  /// 创建数据库备份（在迁移前调用）
  static Future<void> createBackup() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final dbPath = join(documentsDirectory.path, 'playlists-2.db');
    final backupPath = join(documentsDirectory.path, 'playlists-2.db.backup');

    final dbFile = File(dbPath);
    if (await dbFile.exists()) {
      await dbFile.copy(backupPath);
    }
  }
}
