import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/screens/lan_sync_preview_screen.dart';
import 'package:xplayer/services/sync/config_bundle.dart';
import 'package:xplayer/services/sync/lan_sync_discovery.dart';
import 'package:xplayer/shared/components/x_base_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/toast.dart';

/// 接收端:发现局域网内「开放同步」的设备 → 选一台 → 拉取配置 → 预览。
class LanSyncScreen extends StatefulWidget {
  const LanSyncScreen({super.key});

  @override
  State<LanSyncScreen> createState() => _LanSyncScreenState();
}

class _LanSyncScreenState extends State<LanSyncScreen> {
  static const int _maxBundleBytes = 16 * 1024 * 1024;

  final LanSyncDiscovery _discovery = LanSyncDiscovery();
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _discovery.start();
  }

  @override
  void dispose() {
    _discovery.dispose();
    super.dispose();
  }

  Future<void> _pull(SyncPeer peer) async {
    final l = AppLocalizations.of(context)!;
    setState(() => _loading = true);
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
      final req = await client
          .getUrl(Uri.parse(peer.configUrl))
          .timeout(const Duration(seconds: 8));
      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      final out = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 8))) {
        if (out.length + chunk.length > _maxBundleBytes) {
          throw const FormatException('LAN sync bundle too large');
        }
        out.add(chunk);
      }
      final body = utf8.decode(out.takeBytes());
      final decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const FormatException('Invalid LAN sync bundle');
      }
      final bundle = ConfigBundle.fromJson(Map<String, dynamic>.from(decoded));
      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => LanSyncPreviewScreen(bundle: bundle)),
      );
    } catch (e) {
      if (mounted) showToast('${l.syncFailed}: $e');
    } finally {
      client?.close(force: true);
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return Scaffold(
      backgroundColor: AppTokens.surfaceCanvas,
      appBar: AppBar(
        title: Text(
          l.lanSync,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      body: ValueListenableBuilder<List<SyncPeer>>(
        valueListenable: _discovery.peers,
        builder: (_, peers, __) {
          if (peers.isEmpty) {
            return Center(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 360),
                margin: const EdgeInsets.all(24),
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 28,
                ),
                decoration: BoxDecoration(
                  color: AppTokens.surfaceGlass,
                  borderRadius: BorderRadius.circular(AppDimens.radiusXl),
                  border: Border.all(color: AppTokens.borderSubtle),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: AppTokens.brand,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l.lanSyncSearching,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ),
            );
          }
          return Stack(
            children: [
              ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                itemCount: peers.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final p = peers[i];
                  return XBaseButton(
                    autofocus: i == 0,
                    onPressed: _loading ? null : () => _pull(p),
                    child: (focused) => AnimatedContainer(
                      duration: AppDurations.fast,
                      decoration: BoxDecoration(
                        color: focused
                            ? AppTokens.brand.withValues(alpha: 0.18)
                            : AppTokens.surfaceGlass,
                        borderRadius: BorderRadius.circular(AppDimens.radiusLg),
                        border: Border.all(
                          color: focused
                              ? AppTokens.brand
                              : AppTokens.borderSubtle,
                        ),
                      ),
                      child: ListTile(
                        leading: Icon(
                          Icons.devices_rounded,
                          color: focused ? AppTokens.brand : Colors.white,
                        ),
                        title: Text(
                          p.name,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          '${p.host}:${p.port}',
                          style: const TextStyle(color: Colors.white54),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          color: Colors.white54,
                        ),
                      ),
                    ),
                  );
                },
              ),
              if (_loading)
                Positioned.fill(
                  child: ColoredBox(
                    color: const Color(0x88000000),
                    child: Center(
                      child: CircularProgressIndicator(color: AppTokens.brand),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
