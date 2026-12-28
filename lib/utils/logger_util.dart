import 'package:flutter/foundation.dart';
import 'package:xplayer/services/log_store.dart';

enum Level { debug, info, warning, error }

class Logger {
  Logger._();

  // 各级别:始终写入应用日志中心(release 也捕获);控制台仅 debug 模式打印。
  static void debug(String message, [dynamic error, StackTrace? stackTrace]) =>
      _printLog(Level.debug, message, error, stackTrace);

  static void info(String message, [dynamic error, StackTrace? stackTrace]) =>
      _printLog(Level.info, message, error, stackTrace);

  static void warning(
    String message, [
    dynamic error,
    StackTrace? stackTrace,
  ]) =>
      _printLog(Level.warning, message, error, stackTrace);

  static void error(String message, [dynamic error, StackTrace? stackTrace]) =>
      _printLog(Level.error, message, error, stackTrace);

  static LogLevel _storeLevel(Level level) {
    switch (level) {
      case Level.debug:
        return LogLevel.debug;
      case Level.info:
        return LogLevel.info;
      case Level.warning:
        return LogLevel.warning;
      case Level.error:
        return LogLevel.error;
    }
  }

  static void _printLog(
    Level level,
    String message, [
    dynamic error,
    StackTrace? stackTrace,
  ]) {
    final text =
        '$message${error != null ? '\nError: $error' : ''}${stackTrace != null ? '\nStack: $stackTrace' : ''}';
    LogStore.instance.add(_storeLevel(level), 'app', text);
    if (kDebugMode) {
      debugPrint('${_getLevelPrefix(level)}: $text');
    }
  }

  static String _getLevelPrefix(Level level) {
    switch (level) {
      case Level.debug:
        return '[DEBUG]';
      case Level.info:
        return '[INFO]';
      case Level.warning:
        return '[WARNING]';
      case Level.error:
        return '[ERROR]';
    }
  }
}
