import 'dart:io';

import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xplayer/data/models/channel_model.dart';

/// 管理播放列表频道数据的文件存储
/// 将channels从数据库迁移到独立文件，避免SQLite CursorWindow 2MB限制
class ChannelsFileStorage {
  static final ChannelsFileStorage _instance = ChannelsFileStorage._internal();
  factory ChannelsFileStorage() => _instance;
  ChannelsFileStorage._internal();

  Directory? _cachedDir;
  Future<Directory>? _dirFuture;

  /// 获取channels存储目录
  Future<Directory> _getChannelsDirectory() {
    if (_cachedDir != null) return Future.value(_cachedDir!);
    return _dirFuture ??= _resolveChannelsDirectory().then(
      (dir) {
        _cachedDir = dir;
        return dir;
      },
      onError: (Object e, StackTrace st) {
        _dirFuture = null;
        Error.throwWithStackTrace(e, st);
      },
    );
  }

  Future<Directory> _resolveChannelsDirectory() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final channelsDir = Directory(join(documentsDirectory.path, 'channels'));
    if (!await channelsDir.exists()) {
      await channelsDir.create(recursive: true);
    }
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
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsString(channelsJson, flush: true);
  }

  /// 读取channels原始JSON字符串
  Future<String?> loadChannels(int playlistId) async {
    final file = await _getChannelsFile(playlistId);
    if (await file.exists()) {
      return await file.readAsString();
    }
    return null;
  }

  /// 直接在后台 Isolate 读取并解析频道列表，避免主线程分配大字符串
  Future<List<Channel>?> loadParsedChannels(int playlistId) async {
    final file = await _getChannelsFile(playlistId);
    return parseChannelsFileAsync(file.path);
  }

  /// 删除指定playlist的channels文件
  Future<void> deleteChannels(int playlistId) async {
    final file = await _getChannelsFile(playlistId);
    if (await file.exists()) {
      await file.delete();
    }
  }

  /// 获取本地持久化 EPG 节目单缓存文件路径
  Future<File> getEpgCacheFile() async {
    final dir = await _getChannelsDirectory();
    return File(join(dir.path, 'epg_cache.json'));
  }

  /// 保存 EPG 节目单缓存
  Future<void> saveEpgCache(String epgJson) async {
    final file = await getEpgCacheFile();
    if (!await file.parent.exists()) {
      await file.parent.create(recursive: true);
    }
    await file.writeAsString(epgJson, flush: true);
  }
}
