import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

enum LogLevel { debug, info, warning, error }

extension LogLevelX on LogLevel {
  String get tagText {
    switch (this) {
      case LogLevel.debug:
        return 'D';
      case LogLevel.info:
        return 'I';
      case LogLevel.warning:
        return 'W';
      case LogLevel.error:
        return 'E';
    }
  }
}

class LogEntry {
  final DateTime time;
  final LogLevel level;
  final String tag;
  final String message;
  LogEntry(this.level, this.tag, this.message) : time = DateTime.now();

  static String _two(int n) => n.toString().padLeft(2, '0');
  static String _three(int n) => n.toString().padLeft(3, '0');

  String get timeText =>
      '${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}.${_three(time.millisecond)}';

  String format() => '$timeText ${level.tagText}/$tag: $message';
}

/// 全应用统一日志中心:进程内环形缓冲 + 监听通知。
class LogStore extends ChangeNotifier {
  LogStore._();
  static final LogStore instance = LogStore._();

  static const int _max = 2000;
  final ListQueue<LogEntry> _entries = ListQueue<LogEntry>(_max);
  List<LogEntry>? _cachedSnapshot;

  List<LogEntry> get entries =>
      _cachedSnapshot ??= List<LogEntry>.unmodifiable(_entries);

  bool _notifyScheduled = false;
  void _scheduleNotify() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      notifyListeners();
    });
  }

  void add(LogLevel level, String tag, String message) {
    if (_entries.length >= _max) {
      _entries.removeFirst();
    }
    _entries.addLast(LogEntry(level, tag, message));
    _cachedSnapshot = null;
    _scheduleNotify();
  }

  void d(String tag, String m) => add(LogLevel.debug, tag, m);
  void i(String tag, String m) => add(LogLevel.info, tag, m);
  void w(String tag, String m) => add(LogLevel.warning, tag, m);
  void e(String tag, String m) => add(LogLevel.error, tag, m);

  void clear() {
    _entries.clear();
    _cachedSnapshot = const <LogEntry>[];
    _scheduleNotify();
  }

  /// 导出纯文本(供复制 / HTTP)。可按级别与关键字过滤。
  String exportText({Set<LogLevel>? levels, String filter = ''}) {
    final f = filter.toLowerCase();
    return _entries
        .where((e) =>
            (levels == null || levels.contains(e.level)) &&
            (f.isEmpty ||
                e.message.toLowerCase().contains(f) ||
                e.tag.toLowerCase().contains(f)))
        .map((e) => e.format())
        .join('\n');
  }
}
