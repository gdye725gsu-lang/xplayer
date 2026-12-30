import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:bonsoir/bonsoir.dart';
import 'package:characters/characters.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xplayer/services/log_store.dart';

import '../services/remote/remote_protocol.dart';
import '../services/remote/remote_server.dart';

class RemoteProvider with ChangeNotifier {
  bool _disposed = false;

  void _log(String message) {
    LogStore.instance.d('remote', message);
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // TV-side server
  RemoteServer? _server;
  Future<void>? _startingServer;
  bool get isServerRunning => _server?.isRunning ?? false;

  Future<void> startServer({String serviceName = 'XPlayer TV'}) async {
    if (_server != null && _server!.isRunning) return;
    if (_startingServer != null) {
      await _startingServer;
      return;
    }
    final future = _startServerInternal(serviceName);
    _startingServer = future;
    try {
      await future;
    } finally {
      if (identical(_startingServer, future)) {
        _startingServer = null;
      }
    }
  }

  Future<void> _startServerInternal(String serviceName) async {
    if (_server != null && _server!.isRunning) return;
    final server = RemoteServer(
      serviceName: serviceName,
      onText: (text) async {
        final inserted = _replaceTextInFocused(text);
        _lastReceivedText = text;
        if (!inserted) {
          await Clipboard.setData(ClipboardData(text: text));
        }
        _notify();
      },
      onKey: (key) {
        _handleRemoteKey(key);
      },
    );
    await server.start();
    if (_disposed) {
      await server.stop();
      return;
    }
    _server = server;
    _log('Server started on port ${server.port}');
    _notify();
  }

  Future<void> stopServer() async {
    final server = _server;
    _server = null;
    await server?.stop();
    _notify();
  }

  String _lastReceivedText = '';
  String get lastReceivedText => _lastReceivedText;

  // Phone-side discovery
  BonsoirDiscovery? _discovery;
  final List<RemoteDeviceInfo> _devices = [];
  List<RemoteDeviceInfo> get devices => List.unmodifiable(_devices);
  StreamSubscription<BonsoirDiscoveryEvent>? _discoverySub;

  Future<void> startDiscovery() async {
    // Request required permissions on Android before discovery.
    if (Platform.isAndroid) {
      final req = <Permission>[
        Permission.nearbyWifiDevices,
        Permission.locationWhenInUse,
      ];
      final statuses = await req.request();
      _log(
        'Android permissions: nearbyWifiDevices=${statuses[Permission.nearbyWifiDevices]?.name}, location=${statuses[Permission.locationWhenInUse]?.name}',
      );
    }
    await stopDiscovery();
    if (_disposed) return;
    _devices.clear();
    final discovery = BonsoirDiscovery(type: '_xplayer._tcp');
    _discovery = discovery;
    _log('Discovery created for _xplayer._tcp');
    await discovery.ready;
    if (_disposed || !identical(_discovery, discovery)) {
      await discovery.stop();
      return;
    }
    _log('Discovery ready, starting listen');
    _discoverySub = discovery.eventStream?.listen((event) async {
      if (_disposed || !identical(_discovery, discovery)) return;
      if (event.type == BonsoirDiscoveryEventType.discoveryServiceFound) {
        final svc = event.service;
        if (svc != null) {
          _log('Service found: ${svc.name}:${svc.port}');
          try {
            await svc.resolve(discovery.serviceResolver);
            _log('Resolve requested for ${svc.name}');
          } catch (_) {}
        }
      } else if (event.type ==
          BonsoirDiscoveryEventType.discoveryServiceResolved) {
        final s = event.service;
        if (s == null) return;
        final json = s.toJson();
        _log(
          'Service resolved: ${s.name} -> addresses=${json['addresses'] ?? json['address']} port=${s.port}',
        );
        String? host;
        if (json['addresses'] is List &&
            (json['addresses'] as List).isNotEmpty) {
          final addrs = (json['addresses'] as List).whereType<String>().toList();
          if (addrs.isNotEmpty) {
            host = addrs.firstWhere(
              (a) => a.contains('.'),
              orElse: () => addrs.first,
            );
          }
        } else if (json['address'] is String) {
          host = json['address'] as String?;
        } else if (s.attributes['host'] is String &&
            (s.attributes['host'] as String).isNotEmpty) {
          host = s.attributes['host'] as String;
        }
        if (host == null || host.isEmpty) return;
        final info = RemoteDeviceInfo(
          id: s.attributes.containsKey('id')
              ? s.attributes['id']!.toString()
              : '${s.name}@$host:${s.port}',
          name: s.name,
          host: host,
          port: s.port,
        );
        final idx = _devices.indexWhere((d) => d.id == info.id);
        if (idx < 0) {
          _devices.add(info);
          _log(
            'Device added: ${info.name} ${info.host}:${info.port} (total=${_devices.length})',
          );
          _notify();
        } else {
          _devices[idx] = info;
          _notify();
        }
      } else if (event.type == BonsoirDiscoveryEventType.discoveryServiceLost) {
        final s = event.service;
        if (s == null) return;
        final lostId = s.attributes['id']?.toString();
        _devices.removeWhere(
          (d) => (lostId != null && d.id == lostId) || d.name == s.name,
        );
        _log('Service lost: ${s.name}');
        _notify();
      }
    });
    await discovery.start();
    _log('Discovery started');
  }

  Future<void> stopDiscovery() async {
    final sub = _discoverySub;
    _discoverySub = null;
    await sub?.cancel();
    final discovery = _discovery;
    _discovery = null;
    if (discovery != null) {
      try {
        await discovery.stop();
        _log('Discovery stopped');
      } catch (_) {}
    }
  }

  // Phone-side client connection
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _channelSub;
  bool get isConnected => _channel != null;
  RemoteDeviceInfo? _current;
  RemoteDeviceInfo? get current => _current;

  static String _formatWsHost(String rawHost) {
    var h = rawHost.trim();
    if (h.startsWith('[') && h.endsWith(']')) {
      h = h.substring(1, h.length - 1);
    }
    final zoneIdx = h.indexOf('%');
    if (zoneIdx > 0) {
      h = h.substring(0, zoneIdx);
    }
    return h.contains(':') ? '[$h]' : h;
  }

  Future<void> connect(RemoteDeviceInfo device) async {
    await disconnect();
    final hostPart = _formatWsHost(device.host);
    final uri = Uri.parse('ws://$hostPart:${device.port}/');
    try {
      final channel = WebSocketChannel.connect(uri);
      _channel = channel;
      _current = device;
      _channelSub = channel.stream.listen(
        (_) {},
        onError: (Object err) {
          _log('WebSocket error: $err');
          if (identical(_channel, channel)) {
            _channel = null;
            _current = null;
            _notify();
          }
        },
        onDone: () {
          if (identical(_channel, channel)) {
            _channel = null;
            _current = null;
            _notify();
          }
        },
        cancelOnError: true,
      );
      _notify();
    } catch (e) {
      _log('Connect failed: $e');
      _channel = null;
      _current = null;
      _notify();
    }
  }

  Future<void> disconnect() async {
    final sub = _channelSub;
    _channelSub = null;
    await sub?.cancel();
    final ch = _channel;
    _channel = null;
    _current = null;
    try {
      await ch?.sink.close();
    } catch (_) {}
    _notify();
  }

  // 发送文本（会用于首次发送；之后若启用“实时同步”，则由控制器监听触发）
  Future<bool> sendText(String text) async {
    final ch = _channel;
    if (ch == null) return false;
    try {
      final msg = RemoteMessage(RemoteMessageType.text, {'text': text});
      ch.sink.add(jsonEncode(msg.toJson()));
      return true;
    } catch (e) {
      _log('sendText error: $e');
      return false;
    }
  }

  Future<bool> sendKey(String key) async {
    final ch = _channel;
    if (ch == null) return false;
    try {
      final msg = RemoteMessage(RemoteMessageType.key, {'key': key});
      ch.sink.add(jsonEncode(msg.toJson()));
      return true;
    } catch (e) {
      _log('sendKey error: $e');
      return false;
    }
  }

  // ===== TV side helpers =====
  bool _replaceTextInFocused(String text) {
    try {
      final focus = FocusManager.instance.primaryFocus;
      final ctx = focus?.context;
      if (ctx == null) return false;
      final editable = ctx.findAncestorStateOfType<EditableTextState>();
      if (editable == null) return false;
      final value = editable.textEditingValue;
      // 全量替换为最新文本
      final newText = text;
      final updated = value.copyWith(
        text: newText,
        selection: TextSelection.collapsed(offset: newText.length),
        composing: TextRange.empty,
      );
      editable.userUpdateTextEditingValue(
        updated,
        SelectionChangedCause.keyboard,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  void _handleRemoteKey(String key) {
    final focus = FocusManager.instance.primaryFocus;
    final ctx = focus?.context;
    if (ctx == null) return;
    switch (key.toLowerCase()) {
      case 'up':
        Actions.maybeInvoke(
          ctx,
          const DirectionalFocusIntent(TraversalDirection.up),
        );
        break;
      case 'down':
        Actions.maybeInvoke(
          ctx,
          const DirectionalFocusIntent(TraversalDirection.down),
        );
        break;
      case 'left':
        Actions.maybeInvoke(
          ctx,
          const DirectionalFocusIntent(TraversalDirection.left),
        );
        break;
      case 'right':
        Actions.maybeInvoke(
          ctx,
          const DirectionalFocusIntent(TraversalDirection.right),
        );
        break;
      case 'enter':
      case 'ok':
        Actions.maybeInvoke(ctx, const ActivateIntent());
        break;
      case 'backspace':
      case 'delete':
        _deleteInFocused();
        break;
    }
  }

  void _deleteInFocused() {
    final focus = FocusManager.instance.primaryFocus;
    final ctx = focus?.context;
    if (ctx == null) return;
    final editable = ctx.findAncestorStateOfType<EditableTextState>();
    if (editable == null) return;
    final value = editable.textEditingValue;
    TextSelection sel = value.selection;
    if (!sel.isValid) {
      sel = TextSelection.collapsed(offset: value.text.length);
    }
    int start = sel.start;
    int end = sel.end;
    if (start < 0 ||
        end < 0 ||
        start > value.text.length ||
        end > value.text.length) {
      return;
    }
    if (start > end) {
      final tmp = start;
      start = end;
      end = tmp;
    }
    if (start == end) {
      if (start == 0) return;
      // 按完整字素簇(emoji / 组合字符 / UTF-16 代理对)回退一个字符,避免截断成乱码
      final prefix = value.text.substring(0, start);
      final trimmedPrefix = prefix.characters.skipLast(1).toString();
      final newText = trimmedPrefix + value.text.substring(end);
      final updated = value.copyWith(
        text: newText,
        selection: TextSelection.collapsed(offset: trimmedPrefix.length),
        composing: TextRange.empty,
      );
      editable.userUpdateTextEditingValue(
        updated,
        SelectionChangedCause.keyboard,
      );
      return;
    }
    final newText = value.text.replaceRange(start, end, '');
    final updated = value.copyWith(
      text: newText,
      selection: TextSelection.collapsed(offset: start),
      composing: TextRange.empty,
    );
    editable.userUpdateTextEditingValue(
      updated,
      SelectionChangedCause.keyboard,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _channelSub?.cancel();
    _channelSub = null;
    try {
      _channel?.sink.close();
    } catch (_) {}
    _channel = null;
    _discoverySub?.cancel();
    _discoverySub = null;
    _discovery?.stop();
    _discovery = null;
    _server?.stop();
    _server = null;
    super.dispose();
  }
}
