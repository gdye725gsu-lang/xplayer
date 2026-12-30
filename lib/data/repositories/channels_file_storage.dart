import 'dart:io';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

/// 管理播放列表频道数据的文件存储
/// 将channels从数据库迁移到独立文件，避免SQLite CursorWindow 2MB限制
class ChannelsFileStorage {
  static final ChannelsFileStorage _instance = ChannelsFileStorage._internal();
  factory ChannelsFileStorage() => _instance;
  ChannelsFileStorage._internal();

  Directory? _cachedDir;

  /// 获取channels存储目录
  Future<Directory> _getChannelsDirectory() async {
    if (_cachedDir != null && await _cachedDir!.exists()) {
      return _cachedDir!;
    }
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final channelsDir = Directory(join(documentsDirectory.path, 'channels'));
    if (!await channelsDir.exists()) {
      await channelsDir.create(recursive: true);
    }
    _cachedDir = channelsDir;
    return channelsDir;
  }

  /// 获取指定playlist的channels文件路径
  Future<File> _getChannelsFile(int playlistId) async {
    final dir = await _getChannelsDirectory();
    return File(join(dir.path, 'playlist_$playlistId.json'));
  }

  /// 保存channels数据到文件
  Future<void> saveChannels(int playlistId, String channelsJson) async {
    final file = await _getChannelsFile(playlistId);
    await file.writeAsString(channelsJson, flush: true);
  }

  /// 读取channels数据
  Future<String?> loadChannels(int playlistId) async {
    final file = await _getChannelsFile(playlistId);
    if (await file.exists()) {
      return await file.readAsString();
    }
    return null;
  }

  /// 删除指定playlist的channels文件
  Future<void> deleteChannels(int playlistId) async {
    final file = await _getChannelsFile(playlistId);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
