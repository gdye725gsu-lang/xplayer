import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:xplayer/services/sync/config_export_service.dart';
import 'package:xplayer/services/sync/sync_device.dart';

/// 源端「开放同步」:限时 HTTP 服务(/config、/ping)+ bonsoir 广播 _xplayersync._tcp。
class LanSyncServer {
  static const String serviceType = '_xplayersync._tcp';
  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  Timer? _autoStop;
  Future<void>? _starting;
  int _generation = 0;
  final ValueNotifier<bool> running = ValueNotifier(false);
  final ValueNotifier<int> remainingSec = ValueNotifier(0);
  int _port = 0;
  int get port => _port;

  Future<void> start({Duration ttl = const Duration(minutes: 3)}) {
    if (running.value) return Future.value();
    return _starting ??= _doStart(ttl).whenComplete(() => _starting = null);
  }

  Future<void> _doStart(Duration ttl) async {
    if (running.value) return;
    final gen = ++_generation;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    if (gen != _generation) {
      await server.close(force: true);
      return;
    }
    _server = server;
    _port = server.port;
    server.listen(_handle);

    BonsoirBroadcast? broadcast;
    try {
      final deviceName = await syncDeviceName();
      if (gen != _generation) {
        await server.close(force: true);
        if (identical(_server, server)) _server = null;
        return;
      }
      final service = BonsoirService(
        name: deviceName,
        type: serviceType,
        port: _port,
      );
      broadcast = BonsoirBroadcast(service: service);
      await broadcast.ready;
      if (gen != _generation) {
        try {
          await broadcast.stop();
        } catch (_) {}
        await server.close(force: true);
        if (identical(_server, server)) _server = null;
        return;
      }
      await broadcast.start();
      if (gen != _generation) {
        try {
          await broadcast.stop();
        } catch (_) {}
        await server.close(force: true);
        if (identical(_server, server)) _server = null;
        return;
      }
      _broadcast = broadcast;
    } catch (_) {
      try {
        await broadcast?.stop();
      } catch (_) {}
      await server.close(force: true);
      if (identical(_server, server)) _server = null;
      _port = 0;
      rethrow;
    }

    running.value = true;
    remainingSec.value = ttl.inSeconds;
    _autoStop?.cancel();
    _autoStop = Timer.periodic(const Duration(seconds: 1), (t) {
      remainingSec.value -= 1;
      if (remainingSec.value <= 0) unawaited(stop());
    });
  }

  Future<void> _handle(HttpRequest req) async {
    try {
      if (req.uri.path == '/config') {
        final bundle = await ConfigExportService().export();
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(bundle.toJson()));
      } else if (req.uri.path == '/ping') {
        req.response.write(Platform.localHostname);
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
    } catch (_) {
      req.response.statusCode = HttpStatus.internalServerError;
    } finally {
      await req.response.close();
    }
  }

  Future<void> stop() async {
    _generation++;
    _autoStop?.cancel();
    _autoStop = null;
    final broadcast = _broadcast;
    _broadcast = null;
    try {
      await broadcast?.stop();
    } catch (_) {}
    final server = _server;
    _server = null;
    _port = 0;
    try {
      await server?.close(force: true);
    } catch (_) {}
    running.value = false;
    remainingSec.value = 0;
  }

  void dispose() {
    unawaited(stop());
    running.dispose();
    remainingSec.dispose();
  }
}
