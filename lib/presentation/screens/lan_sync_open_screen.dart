import 'package:flutter/material.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/bg_wrapper.dart';
import 'package:xplayer/services/sync/lan_sync_server.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

/// 源端「开放同步」：开启后限时广播 + 提供配置；显示深色玻璃卡片状态与倒计时。
class LanSyncOpenScreen extends StatefulWidget {
  const LanSyncOpenScreen({super.key});

  @override
  State<LanSyncOpenScreen> createState() => _LanSyncOpenScreenState();
}

class _LanSyncOpenScreenState extends State<LanSyncOpenScreen> {
  final LanSyncServer _server = LanSyncServer();

  @override
  void initState() {
    super.initState();
    _server.start();
  }

  @override
  void dispose() {
    _server.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return BgWrapper(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(
            l.lanSyncOpen,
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
        body: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 420),
            margin: const EdgeInsets.all(24),
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
            decoration: BoxDecoration(
              color: AppTokens.surfaceGlass,
              borderRadius: BorderRadius.circular(AppDimens.radiusXl),
              border: Border.all(color: AppTokens.borderSubtle),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x73000000),
                  blurRadius: 24,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: AppTokens.brand.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppTokens.brand.withValues(alpha: 0.45),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.wifi_tethering_rounded,
                    color: AppTokens.brand,
                    size: 34,
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  l.lanSyncOpenHint,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 20),
                ValueListenableBuilder<int>(
                  valueListenable: _server.remainingSec,
                  builder: (_, s, __) => Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.06),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: AppTokens.borderSubtle),
                    ),
                    child: Text(
                      l.lanSyncRemaining(s),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                XTextButton(
                  text: l.lanSyncStop,
                  type: XTextButtonType.primary,
                  onPressed: () {
                    _server.stop();
                    Navigator.of(context).pop();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
