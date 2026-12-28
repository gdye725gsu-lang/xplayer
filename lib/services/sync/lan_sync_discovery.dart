import 'dart:async';
import 'dart:io' show Platform;
import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:xplayer/services/sync/lan_sync_server.dart';
import 'package:xplayer/services/sync/sync_device.dart';

String _formatUrlHost(String rawHost) {
  var h = rawHost.trim();
  if (h.startsWith('[') && h.endsWith(']')) {
    h = h.substring(1, h.length - 1);
  }
  final zoneIdx = h.indexOf('%');
  if (zoneIdx >= 0) {
    h = h.substring(0, zoneIdx);
  }
  return h.contains(':') ? '[$h]' : h;
}

class SyncPeer {
  final String name;
  final String host;
  final int port;
  const SyncPeer({required this.name, required this.host, required this.port});
  String get configUrl => 'http://${_formatUrlHost(host)}:$port/config';
}

/// 接收端:bonsoir 发现 _xplayersync._tcp,解析为 SyncPeer 列表。
class LanSyncDiscovery {
  BonsoirDiscovery? _discovery;
  StreamSubscription? _sub;
  String _ownName = ''; // 本机服务名,用于过滤掉自己
  int _generation = 0;
  final ValueNotifier<List<SyncPeer>> peers = ValueNotifier([]);

  Future<void> start() async {
    await stop();
    final gen = ++_generation;
    final ownName = await syncDeviceName();
    if (gen != _generation) return;
    _ownName = ownName;

    // Android NSD/mDNS 发现需要这些权限(否则搜不到设备),与遥控发现一致。
    if (Platform.isAndroid) {
      try {
        await [
          Permission.nearbyWifiDevices,
          Permission.locationWhenInUse,
        ].request();
      } catch (_) {}
      if (gen != _generation) return;
    }

    final discovery = BonsoirDiscovery(type: LanSyncServer.serviceType);
    try {
      await discovery.ready;
      if (gen != _generation) {
        try {
          await discovery.stop();
        } catch (_) {}
        return;
      }
      _discovery = discovery;
      _sub = discovery.eventStream?.listen((event) async {
        final active = _discovery;
        if (active == null || gen != _generation) return;
        if (event.type == BonsoirDiscoveryEventType.discoveryServiceFound) {
          final f = event.service;
          if (f == null ||
              f.type != LanSyncServer.serviceType ||
              f.name == _ownName) {
            return;
          }
          try {
            await f.resolve(active.serviceResolver);
          } catch (_) {}
        } else if (event.type ==
            BonsoirDiscoveryEventType.discoveryServiceResolved) {
          final s = event.service;
          if (s == null) return;
          if (s.type != LanSyncServer.serviceType || s.name == _ownName) return;
          final json = s.toJson();
          String? str(String k) {
            final v = json[k] ?? json['service.$k'];
            return v is String && v.isNotEmpty ? v : null;
          }

          String? host;
          final addrs = (json['addresses'] ?? json['service.addresses']);
          if (addrs is List && addrs.isNotEmpty) {
            final list = addrs.cast<String>();
            host = list.firstWhere(
              (a) => a.contains('.'),
              orElse: () => list.first,
            );
          } else {
            host = str('address') ??
                str('host') ??
                (s.attributes['host'] is String &&
                        (s.attributes['host'] as String).isNotEmpty
                    ? s.attributes['host'] as String
                    : null);
          }
          final port = (json['port'] as num?)?.toInt() ??
              (json['service.port'] as num?)?.toInt() ??
              s.port;
          if (host == null || host.isEmpty || port <= 0) {
            debugPrint(
                '[lansync] resolved but skipped: host=$host port=$port json=$json');
            return;
          }
          if (host.endsWith('.')) host = host.substring(0, host.length - 1);
          final zoneIdx = host.indexOf('%');
          if (zoneIdx > 0) host = host.substring(0, zoneIdx);
          final peer = SyncPeer(name: s.name, host: host, port: port);
          final list = [...peers.value]
            ..removeWhere((p) => p.host == peer.host && p.port == peer.port);
          list.add(peer);
          peers.value = list;
          debugPrint(
              '[lansync] peer listed: ${peer.name} ${peer.host}:${peer.port} (total ${list.length})');
        }
      });
      await discovery.start();
    } catch (_) {
      if (identical(_discovery, discovery)) {
        await stop();
      } else {
        try {
          await discovery.stop();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<void> stop() async {
    _generation++;
    await _sub?.cancel();
    _sub = null;
    final discovery = _discovery;
    _discovery = null;
    try {
      await discovery?.stop();
    } catch (_) {}
    peers.value = [];
  }

  void dispose() {
    unawaited(stop());
    peers.dispose();
  }
}
