import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/bg_wrapper.dart';
import 'package:xplayer/presentation/widgets/channel_list_widget.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

/// 导航栏「源与节目单」下的「最近播放」页面，采用与播放器一致的深色玻璃风格。
class RecentlyPlayedScreen extends StatelessWidget {
  const RecentlyPlayedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return BgWrapper(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          leading: XIconButton(
            icon: Icons.arrow_back_rounded,
            tooltipMessage: l.back,
            hoverBgOnly: true,
            onPressed: () => Navigator.of(context).pop(),
          ),
          title: Selector<MediaProvider, int>(
            selector: (_, mp) => mp.recentChannels.length,
            builder: (_, count, __) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l.recentlyPlayed,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTokens.brand.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AppTokens.brand.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        color: AppTokens.brand,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            Selector<MediaProvider, bool>(
              selector: (_, mp) => mp.recentChannels.isNotEmpty,
              builder: (ctx, hasItems, _) {
                if (!hasItems) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Center(
                    child: XTextButton(
                      text: l.clearHistory,
                      size: XTextButtonSize.defaultSize,
                      onPressed: () => ctx.read<MediaProvider>().clearRecent(),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
        body: Selector<MediaProvider, (List<Channel>, int)>(
          selector: (_, mp) => (mp.recentChannels, mp.gridSizeLevel),
          builder: (_, data, __) {
            final (recent, sizeLevel) = data;
            if (recent.isEmpty) {
              return Center(
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 360),
                  margin: const EdgeInsets.symmetric(horizontal: 24),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 28,
                    vertical: 30,
                  ),
                  decoration: BoxDecoration(
                    color: AppTokens.surfaceGlass,
                    borderRadius: BorderRadius.circular(AppDimens.radiusXl),
                    border: Border.all(color: AppTokens.borderSubtle),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          shape: BoxShape.circle,
                          border: Border.all(color: AppTokens.borderSubtle),
                        ),
                        alignment: Alignment.center,
                        child: Icon(
                          Icons.history_rounded,
                          color: AppTokens.brand,
                          size: 28,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        l.noRecentChannels,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.only(top: 6),
              child: ChannelListWidget(channels: recent, sizeLevel: sizeLevel),
            );
          },
        ),
      ),
    );
  }
}
