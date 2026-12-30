import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:xplayer/data/models/channel_model.dart';

class FavoritesRepository {
  static final FavoritesRepository _instance = FavoritesRepository._internal();
  factory FavoritesRepository() => _instance;
  FavoritesRepository._internal();

  static Database? _database;
  static Future<Database>? _dbOpenFuture;

  Future<Database> get database {
    if (_database != null) return Future.value(_database!);
    return _dbOpenFuture ??= _initDatabase().then((db) {
      _database = db;
      return db;
    }, onError: (Object e, StackTrace st) {
      _dbOpenFuture = null;
      Error.throwWithStackTrace(e, st);
    });
  }

  Future<Database> _initDatabase() async {
    final path = join(await getDatabasesPath(), 'favorites-2.db');
    return await openDatabase(
      path,
      version: 1,
      onCreate: _onCreate,
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE favorites (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        logo TEXT,
        source TEXT NOT NULL,
        created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL,
        updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL
      )
    ''');
  }

  Map<String, dynamic> _toRow(Channel channel, String fallbackIso) {
    return {
      'id': channel.id,
      'name': channel.name,
      'logo': channel.logo,
      'source': jsonEncode(channel.source.map((s) => s.toJson()).toList()),
      'created_at': (channel.createdAt?.toUtc().toIso8601String()) ?? fallbackIso,
      'updated_at': (channel.updatedAt?.toUtc().toIso8601String()) ?? fallbackIso,
    };
  }

  Future<void> addFavorite(Channel channel) async {
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    await db.insert(
      'favorites',
      _toRow(channel, now),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// 批量写入收藏频道（用于同步导入，单次事务提交）。
  Future<void> addFavoritesBatch(List<Channel> channels) async {
    if (channels.isEmpty) return;
    final db = await database;
    final now = DateTime.now().toUtc().toIso8601String();
    final batch = db.batch();
    for (final channel in channels) {
      batch.insert(
        'favorites',
        _toRow(channel, now),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<void> removeFavorite(String id) async {
    final db = await database;
    await db.delete(
      'favorites',
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<Channel>> getAllFavorites() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query('favorites');

    return maps.map((map) {
      final rawSources = jsonDecode(map['source'] as String? ?? '[]');
      final List<Source> sources = (rawSources is List)
          ? rawSources
              .whereType<Map>()
              .map((item) => Source.fromJson(Map<String, dynamic>.from(item)))
              .toList()
          : const [];

      return Channel(
        id: map['id']?.toString() ?? '',
        name: map['name']?.toString() ?? '',
        logo: map['logo']?.toString(),
        source: sources,
        createdAt: _parseSqlTimestamp(map['created_at']),
        updatedAt: _parseSqlTimestamp(map['updated_at']),
      );
    }).toList();
  }

  static DateTime? _parseSqlTimestamp(Object? value) {
    if (value == null) return null;
    final raw = value.toString().trim();
    if (raw.isEmpty) return null;
    // SQLite CURRENT_TIMESTAMP 格式为 'YYYY-MM-DD HH:MM:SS'（UTC 但无 Z 后缀）
    if (raw.length == 19 && raw[10] == ' ') {
      return DateTime.tryParse('${raw.replaceFirst(' ', 'T')}Z');
    }
    return DateTime.tryParse(raw);
  }

  Future<bool> isFavorite(String id) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      'favorites',
      columns: const ['id'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return maps.isNotEmpty;
  }
}
