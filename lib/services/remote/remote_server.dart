import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:xplayer/services/cast/dlna_discovery.dart' show isPrivateIPv4;
import 'package:xplayer/services/remote/remote_protocol.dart';

typedef TextInputHandler = void Function(String text);
typedef KeyInputHandler = void Function(String key);

class RemoteServer {
  final String serviceName;
  final TextInputHandler onText;
  final KeyInputHandler? onKey;

  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  final Set<WebSocket> _sockets = <WebSocket>{};
  Future<void>? _starting;
  int _generation = 0;
  final String _id = const Uuid().v4();
  int _port = 0;

  RemoteServer({
    required this.serviceName,
    required this.onText,
    this.onKey,
  });

  bool get isRunning => _server != null;
  int get port => _port;

  Future<void> start() {
    if (_server != null) return Future.value();
    return _starting ??= _doStart().whenComplete(() => _starting = null);
  }

  Future<void> _doStart() async {
    if (_server != null) return;
    final gen = ++_generation;
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    if (gen != _generation) {
      await server.close(force: true);
      return;
    }
    _server = server;
    _port = server.port;
    final localIp = await _getLocalIPv4() ?? '0.0.0.0';

    final service = BonsoirService(
      name: serviceName,
      type: '_xplayer._tcp',
      port: _port,
      attributes: {
        'id': _id,
        'platform': Platform.operatingSystem,
        'host': localIp,
      },
    );
    final broadcast = BonsoirBroadcast(service: service);
    try {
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
    } catch (e) {
      try {
        await broadcast.stop();
      } catch (_) {}
      await server.close(force: true);
      if (identical(_server, server)) _server = null;
      _port = 0;
      rethrow;
    }

    unawaited(_handleRequests(server));
  }

  Future<String?> _getLocalIPv4() async {
    try {
      final ifs = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final ni in ifs) {
        for (final addr in ni.addresses) {
          final ip = addr.address;
          if (isPrivateIPv4(ip)) return ip;
        }
      }
      for (final ni in ifs) {
        for (final addr in ni.addresses) {
          final ip = addr.address;
          if (ip.isNotEmpty && !ip.startsWith('169.254.')) return ip;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _handleRequests(HttpServer server) async {
    try {
      await for (final req in server) {
        if (WebSocketTransformer.isUpgradeRequest(req)) {
          try {
            final socket = await WebSocketTransformer.upgrade(req);
            _handleSocket(socket);
          } catch (_) {
            try {
              req.response.statusCode = HttpStatus.internalServerError;
              await req.response.close();
            } catch (_) {}
          }
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set('content-type', 'application/json');
          req.response.write(jsonEncode({
            'name': serviceName,
            'id': _id,
            'port': _port,
          }));
          await req.response.close();
        }
      }
    } catch (_) {}
  }

  void _handleSocket(WebSocket socket) {
    _sockets.add(socket);
    socket.listen(
      (data) {
        try {
          final textPayload =
              data is String ? data : utf8.decode(data as List<int>);
          final decoded = jsonDecode(textPayload);
          if (decoded is! Map) return;
          final msg = RemoteMessage.fromJson(Map<String, dynamic>.from(decoded));
          switch (msg.type) {
            case RemoteMessageType.hello:
              socket.add(jsonEncode(
                RemoteMessage(RemoteMessageType.ack, {
                  'ok': true,
                  'id': _id,
                  'name': serviceName,
                }).toJson(),
              ));
              break;
            case RemoteMessageType.text:
              final text = msg.payload['text']?.toString() ?? '';
              onText(text);
              socket.add(jsonEncode(
                RemoteMessage(RemoteMessageType.ack, {'ok': true}).toJson(),
              ));
              break;
            case RemoteMessageType.key:
              final key = msg.payload['key']?.toString() ?? '';
              onKey?.call(key);
              socket.add(jsonEncode(
                RemoteMessage(RemoteMessageType.ack, {'ok': true}).toJson(),
              ));
              break;
            default:
              socket.add(jsonEncode(
                RemoteMessage(
                  RemoteMessageType.error,
                  {'message': 'unsupported'},
                ).toJson(),
              ));
          }
        } catch (e) {
          if (kDebugMode) {
            debugPrint('RemoteServer parse error: $e');
          }
        }
      },
      onDone: () => _sockets.remove(socket),
      onError: (_) => _sockets.remove(socket),
    );
  }

  Future<void> stop() async {
    _generation++;
    final broadcast = _broadcast;
    _broadcast = null;
    try {
      await broadcast?.stop();
    } catch (_) {}

    final activeSockets = _sockets.toList();
    _sockets.clear();
    for (final ws in activeSockets) {
      try {
        await ws.close();
      } catch (_) {}
    }

    final server = _server;
    _server = null;
    _port = 0;
    try {
      await server?.close(force: true);
    } catch (_) {}
  }
}
