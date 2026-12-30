import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/utils/recent_util.dart';

class RecentRepository {
  static final RecentRepository _instance = RecentRepository._internal();
  factory RecentRepository() => _instance;
  RecentRepository._internal();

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
    final path = join(await getDatabasesPath(), 'recent.db');
    return await openDatabase(path, version: 1, onCreate: _onCreate);
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE recent (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        logo TEXT,
        source TEXT NOT NULL,
        played_at INTEGER NOT NULL
      )
    ''');
  }

  Future<void> addRecent(Channel channel) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert(
        'recent',
        {
          'id': channel.id,
          'name': channel.name,
          'logo': channel.logo,
          'source': jsonEncode(channel.source.map((s) => s.toJson()).toList()),
          'played_at': DateTime.now().millisecondsSinceEpoch,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.rawDelete(
        'DELETE FROM recent WHERE id NOT IN '
        '(SELECT id FROM recent ORDER BY played_at DESC LIMIT ?)',
        [kRecentMax],
      );
    });
  }

  Future<List<Channel>> getRecent() async {
    final db = await database;
    final maps = await db.query('recent', orderBy: 'played_at DESC');
    return maps.map((map) {
      final rawSources = jsonDecode(map['source'] as String? ?? '[]');
      final sources = (rawSources is List)
          ? rawSources
              .whereType<Map>()
              .map((item) => Source.fromJson(Map<String, dynamic>.from(item)))
              .toList()
          : const <Source>[];
      return Channel(
        id: map['id']?.toString() ?? '',
        name: map['name']?.toString() ?? '',
        logo: map['logo']?.toString(),
        source: sources,
      );
    }).toList();
  }

  Future<void> removeRecent(String id) async {
    final db = await database;
    await db.delete('recent', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearRecent() async {
    final db = await database;
    await db.delete('recent');
  }
}
