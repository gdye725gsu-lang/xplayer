import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:m3u_parser_nullsafe/m3u_parser_nullsafe.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:xml/xml.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/data/models/programme_model.dart';
import 'package:xplayer/data/repositories/channels_file_storage.dart';
import 'package:xplayer/data/repositories/playlist_database_recovery.dart';
import 'package:xplayer/extensions/m3u.dart';
import 'package:xplayer/services/update/update_proxy.dart';
import 'package:xplayer/shared/build_flags.dart';
import 'package:xplayer_player/xplayer_player.dart' show prepareM3uForPlayback;

final Converter<List<int>, Object?> _epgUtf8JsonDecoder = utf8.decoder.fuse(
  json.decoder,
);

Uint8List _maybeGunzip(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
    try {
      return Uint8List.fromList(gzip.decode(bytes));
    } catch (_) {
      return bytes;
    }
  }
  return bytes;
}

M3uList _decodeAndParseM3u(Uint8List rawBytes) {
  final data = _maybeGunzip(rawBytes);
  final body = utf8.decode(data, allowMalformed: true);
  return M3uList.load(prepareM3uForPlayback(body));
}

List<Programme> _decodeAndParseEpg(Uint8List rawBytes) {
  final data = _maybeGunzip(rawBytes);
  final body = utf8.decode(data, allowMalformed: true);
  final document = XmlDocument.parse(body);
  final programmes = <Programme>[];
  final seen = <String>{};
  for (final element in document.findAllElements('programme')) {
    final parsed = Programme.tryFromXmlElement(element);
    if (parsed != null) {
      final key =
          '${parsed.channel}|${parsed.start.millisecondsSinceEpoch}'
          '|${parsed.stop.millisecondsSinceEpoch}|${parsed.title}';
      if (seen.add(key)) {
        programmes.add(parsed);
      }
    }
  }
  return programmes;
}

List<Programme> _readAndParseEpgCacheSync(String filePath, int cutoffEpochMs) {
  try {
    final file = File(filePath);
    if (!file.existsSync()) return const [];
    final bytes = file.readAsBytesSync();
    if (bytes.isEmpty) return const [];
    final decoded = _epgUtf8JsonDecoder.convert(bytes);
    if (decoded is! List) return const [];
    final result = <Programme>[];
    for (final item in decoded) {
      if (item is Map) {
        final p = Programme.tryFromJson(Map<String, dynamic>.from(item));
        if (p != null && p.stop.millisecondsSinceEpoch >= cutoffEpochMs) {
          result.add(p);
        }
      }
    }
    return result;
  } catch (_) {
    return const [];
  }
}

String _encodeEpgCacheSync(List<Programme> programmes) {
  return jsonEncode(programmes.map((p) => p.toJson()).toList(growable: false));
}

/// 直接读取 SQLite 文件头（偏移 60..63 字节的 big-endian `user_version`），
/// 避免每次冷启动额外执行一次完整的 `openDatabase` + `close`。
Future<int?> _readSqliteUserVersion(File dbFile) async {
  RandomAccessFile? raf;
  try {
    raf = await dbFile.open(mode: FileMode.read);
    final header = await raf.read(64);
    if (header.length < 64) return null;
    // "SQLite format 3\0"
    if (header[0] != 0x53 ||
        header[1] != 0x51 ||
        header[2] != 0x4c ||
        header[3] != 0x69) {
      return null;
    }
    return ByteData.sublistView(header).getInt32(60, Endian.big);
  } catch (_) {
    return null;
  } finally {
    await raf?.close();
  }
}

class PlaylistRepository {
  static final PlaylistRepository _instance = PlaylistRepository._internal();
  factory PlaylistRepository() => _instance;
  PlaylistRepository._internal();

  Database? _database;
  Future<Database>? _dbOpenFuture;
  final _fileStorage = ChannelsFileStorage();

  Future<Database> get database {
    if (_database != null) return Future.value(_database!);
    return _dbOpenFuture ??= _initDB().then(
      (db) {
        _database = db;
        return db;
      },
      onError: (Object e, StackTrace st) {
        _dbOpenFuture = null;
        Error.throwWithStackTrace(e, st);
      },
    );
  }

  Future<Database> _initDB() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    final path = p.join(documentsDirectory.path, 'playlists-2.db');

    // 在打开数据库前，通过 64 字节文件头快速检查是否需要从 v1 迁移并创建备份
    final dbFile = File(path);
    if (await dbFile.exists()) {
      final version = await _readSqliteUserVersion(dbFile);
      if (version != null && version > 0 && version < 2) {
        await PlaylistDatabaseRecovery.createBackup();
      }
    }

    return await openDatabase(
      path,
      version: 2, // 升级到版本2，将channels迁移到文件存储
      onCreate: (db, version) async {
        // 新安装直接创建不含channels字段的表
        await db.execute('''
          CREATE TABLE Playlists (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            url TEXT NOT NULL,
            epgUrl TEXT,
            created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
            updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          // 从版本1升级到版本2：将channels从数据库迁移到文件
          await _migrateChannelsToFiles(db);
        }
      },
    );
  }

  /// 数据迁移：将channels从数据库迁移到文件存储
  Future<void> _migrateChannelsToFiles(Database db) async {
    // 1. 先获取所有playlist的ID（不读取大字段）
    final List<Map<String, dynamic>> idList = await db.rawQuery(
      'SELECT id FROM Playlists',
    );

    // 2. 逐个读取channels数据并保存到文件（避免一次性加载所有大数据）
    for (final item in idList) {
      final id = item['id'] as int;
      try {
        final result = await db.rawQuery(
          'SELECT channels FROM Playlists WHERE id = ? LIMIT 1',
          [id],
        );
        if (result.isNotEmpty) {
          final channels = result[0]['channels'] as String?;
          if (channels != null && channels.isNotEmpty) {
            await _fileStorage.saveChannels(id, channels);
          }
        }
      } catch (_) {}
    }

    // 3. 重建表（SQLite不支持DROP COLUMN，需要重建表）
    await db.execute('''
      CREATE TABLE Playlists_new (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        url TEXT NOT NULL,
        epgUrl TEXT,
        created_at TIMESTAMP,
        updated_at TIMESTAMP
      )
    ''');

    // 4. 复制数据（不包括channels字段），保留原有id
    await db.execute('''
      INSERT INTO Playlists_new (id, name, url, epgUrl, created_at, updated_at)
      SELECT id, name, url, epgUrl, created_at, updated_at FROM Playlists
    ''');

    // 5. 删除旧表并重命名新表
    await db.execute('DROP TABLE Playlists');
    await db.execute('ALTER TABLE Playlists_new RENAME TO Playlists');
  }

  // 插入新的播放列表
  Future<Playlist> insertPlaylist(Playlist playlist) async {
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    final id = await db.insert('Playlists', {
      'name': playlist.name,
      'url': playlist.url,
      'epgUrl': playlist.epgUrl,
      'created_at': now,
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    return Playlist(
      name: playlist.name,
      url: playlist.url,
      epgUrl: playlist.epgUrl,
      id: id,
    );
  }

  /// 批量插入播放列表（用于同步导入，单次事务提交）。
  Future<void> insertPlaylistsBatch(List<Playlist> playlists) async {
    if (playlists.isEmpty) return;
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    final batch = db.batch();
    for (final playlist in playlists) {
      batch.insert('Playlists', {
        'name': playlist.name,
        'url': playlist.url,
        'epgUrl': playlist.epgUrl,
        'created_at': now,
        'updated_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  // 更新现有的播放列表
  Future<int> updatePlaylist(Playlist playlist) async {
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    return await db.update(
      'Playlists',
      {
        'name': playlist.name,
        'url': playlist.url,
        'epgUrl': playlist.epgUrl,
        'updated_at': now,
      },
      where: 'id = ?',
      whereArgs: [playlist.id],
    );
  }

  // 删除播放列表
  Future<int> deletePlaylist(int id) async {
    final db = await database;
    final existing = await getPlaylistById(id);

    // 同时删除channels文件
    await _fileStorage.deleteChannels(id);

    final deleted = await db.delete(
      'Playlists',
      where: 'id = ?',
      whereArgs: [id],
    );

    // 若该播放列表引用的是应用文档目录 m3u/ 下的本地拷贝文件且无其它列表引用，一并清理
    if (existing != null && existing.url.isNotEmpty) {
      await _cleanupManagedLocalM3uIfUnused(existing.url);
    }

    return deleted;
  }

  Future<void> _cleanupManagedLocalM3uIfUnused(String url) async {
    try {
      final uri = Uri.tryParse(url);
      final filePath = (uri != null && uri.scheme == 'file')
          ? uri.toFilePath()
          : url;
      final docs = await getApplicationDocumentsDirectory();
      final managedDir = p.normalize(p.join(docs.path, 'm3u'));
      final normalizedTarget = p.normalize(filePath);
      if (!p.isWithin(managedDir, normalizedTarget)) return;

      final remaining = await getAllPlaylists();
      if (remaining.any((item) => item.url == url)) return;

      final file = File(normalizedTarget);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  // 获取所有播放列表（不加载 channels 字段，避免数据过大）
  Future<List<Playlist>> getAllPlaylists() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'Playlists',
      columns: ['id', 'name', 'url', 'epgUrl', 'created_at', 'updated_at'],
    );
    return maps.map(Playlist.fromMap).toList();
  }

  // 根据 ID 获取播放列表（不加载 channels 字段，避免数据过大）
  Future<Playlist?> getPlaylistById(int id) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'Playlists',
      columns: ['id', 'name', 'url', 'epgUrl', 'created_at', 'updated_at'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (maps.isNotEmpty) {
      return Playlist.fromMap(maps.first);
    }
    return null;
  }

  /// 获取播放列表的channels数据（从文件存储读取）
  Future<String?> getPlaylistChannels(int playlistId) async {
    return await _fileStorage.loadChannels(playlistId);
  }

  /// 直接在后台 Isolate 读取并反序列化播放列表的 channels 数据
  Future<List<Channel>?> getPlaylistParsedChannels(int playlistId) async {
    return await _fileStorage.loadParsedChannels(playlistId);
  }

  /// 保存播放列表的channels数据（到文件存储）
  Future<void> savePlaylistChannels(int playlistId, String channelsJson) async {
    await _fileStorage.saveChannels(playlistId, channelsJson);
  }

  Future<Uint8List> _downloadBytes(Uri uri) async {
    final httpClient = HttpClient()
      ..autoUncompress = true
      ..connectionTimeout = const Duration(seconds: 15)
      ..idleTimeout = const Duration(seconds: 15);
    // 企业内网证书处理（Zscaler等代理证书）
    httpClient.badCertificateCallback = (
      X509Certificate cert,
      String host,
      int port,
    ) => true;

    final sourceProxy = await UpdateProxy.forSource();
    if (sourceProxy != null) {
      httpClient.findProxy = (_) => 'PROXY $sourceProxy';
    }

    try {
      final request = await httpClient
          .getUrl(uri)
          .timeout(const Duration(seconds: 15));
      request.headers.set(HttpHeaders.userAgentHeader, kAppUserAgent);
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      if (response.statusCode != HttpStatus.ok) {
        throw Exception(
          'Failed to load resource (${uri.host}), status code: ${response.statusCode}',
        );
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(const Duration(seconds: 25))) {
        builder.add(chunk);
      }
      return builder.takeBytes();
    } finally {
      httpClient.close();
    }
  }

  Future<Uint8List> _loadRawBytesFromUrlOrFile(String url) async {
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return _downloadBytes(uri);
    }
    final filePath = (uri != null && uri.scheme == 'file')
        ? uri.toFilePath()
        : trimmed;
    final file = File(filePath);
    if (!await file.exists()) {
      throw Exception('Local file not found: $filePath');
    }
    return await file.readAsBytes();
  }

  /// 从给定的URL下载M3U文件并解析它。
  Future<M3uList> loadM3UFromUrl(String url) async {
    final rawBytes = await _loadRawBytesFromUrlOrFile(url);
    if (rawBytes.length < 16384) {
      return _decodeAndParseM3u(rawBytes);
    }
    return Isolate.run(() => _decodeAndParseM3u(rawBytes));
  }

  /// 提取 M3U 头部中的 EPG 地址（同时支持 `x-tvg-url` 与 `url-tvg`）。
  static String _extractHeaderEpgUrl(M3uList m3uList) {
    final attrs = m3uList.header?.attributes;
    if (attrs == null || attrs.isEmpty) return '';
    for (final entry in attrs.entries) {
      final k = entry.key.toLowerCase();
      if (k == 'x-tvg-url' || k == 'url-tvg') {
        final v = entry.value.trim();
        if (v.isNotEmpty) return v;
      }
    }
    return '';
  }

  /// 根据播放列表ID更新播放列表的JSON内容。
  Future<M3uList> updatePlaylistWithM3uById(int playlistId, String url) async {
    final playlist = await getPlaylistById(playlistId);

    // 下载并解析M3U文件
    final m3uList = await loadM3UFromUrl(url);

    // 提取 EPG URL；若 M3U 未声明则保留已配置的 epgUrl，避免刷新时冲掉用户已有的节目单地址
    final headerEpgUrl = _extractHeaderEpgUrl(m3uList);

    // 将 M3uList 转换为 JSON 字符串（大列表放到后台 Isolate 序列化）
    final channels = m3uList.toChannels();
    final channelsJson = channels.length > 200
        ? await Isolate.run(() => jsonEncode(channels))
        : jsonEncode(channels);

    if (playlist != null) {
      final effectiveEpgUrl = headerEpgUrl.isNotEmpty
          ? headerEpgUrl
          : (playlist.epgUrl ?? '');
      final newPlaylist = playlist.copyWith(epgUrl: effectiveEpgUrl);

      // 更新数据库中的播放列表记录（不包含channels）
      await updatePlaylist(newPlaylist);

      // 将channels保存到文件存储
      await savePlaylistChannels(playlistId, channelsJson);
    }

    return m3uList;
  }

  Future<List<Programme>> fetchAndParseEpgData(String url) async {
    final rawBytes = await _loadRawBytesFromUrlOrFile(url);
    if (rawBytes.isEmpty) return const [];
    return Isolate.run(() => _decodeAndParseEpg(rawBytes));
  }

  /// 获取所有播放列表的节目单并返回合并后的 `List<Programme>`。
  /// 自动拆分逗号分隔的 `x-tvg-url` 并按 URL 去重，避免重复下载解析同一份大型 XMLTV。
  Future<List<Programme>> fetchAllPlaylistsProgrammes() async {
    final playlists = await getAllPlaylists();
    final uniqueUrls = <String>{};
    for (final playlist in playlists) {
      final raw = playlist.epgUrl;
      if (raw == null || raw.trim().isEmpty) continue;
      for (final part in raw.split(',')) {
        final u = part.trim();
        if (u.isNotEmpty) uniqueUrls.add(u);
      }
    }
    if (uniqueUrls.isEmpty) return const [];

    final futures = uniqueUrls.map((epgUrl) async {
      try {
        return await fetchAndParseEpgData(epgUrl);
      } catch (_) {
        return const <Programme>[];
      }
    }).toList();

    final results = await Future.wait(futures);
    return results.expand((element) => element).toList();
  }

  /// 从本地磁盘缓存快速恢复上次解析的 EPG 节目单，避免冷启动等待大型 XMLTV 下载。
  Future<List<Programme>> loadCachedProgrammes() async {
    try {
      final file = await _fileStorage.getEpgCacheFile();
      if (!await file.exists()) return const [];
      final stat = await file.stat();
      if (stat.size <= 0) return const [];
      final cutoffMs = DateTime.now()
          .subtract(const Duration(hours: 24))
          .millisecondsSinceEpoch;
      final filePath = file.path;
      if (stat.size < 16384) {
        return _readAndParseEpgCacheSync(filePath, cutoffMs);
      }
      return await Isolate.run(
        () => _readAndParseEpgCacheSync(filePath, cutoffMs),
      );
    } catch (_) {
      return const [];
    }
  }

  /// 将最新 EPG 节目单裁剪掉 24 小时前已结束条目后持久化到本地缓存。
  Future<void> saveCachedProgrammes(List<Programme> programmes) async {
    try {
      final cutoffMs = DateTime.now()
          .subtract(const Duration(hours: 24))
          .millisecondsSinceEpoch;
      final pruned = programmes
          .where((p) => p.stop.millisecondsSinceEpoch >= cutoffMs)
          .toList(growable: false);
      final encoded = pruned.length > 200
          ? await Isolate.run(() => _encodeEpgCacheSync(pruned))
          : _encodeEpgCacheSync(pruned);
      await _fileStorage.saveEpgCache(encoded);
    } catch (_) {}
  }
}
