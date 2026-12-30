import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/channel_item_widget.dart';
import 'package:xplayer/presentation/widgets/channel_list_widget.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/utils/player_settings.dart';

/// 首页横向频道行(最近播放 / 收藏 共用)。单项复用 [ChannelItemWidget],与全部频道一致。
Widget _channelRow(
  BuildContext context, {
  required String title,
  required List<Channel> channels,
  required int sizeLevel,
  Widget? trailing,
}) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final itemWidth = computeChannelGridItemWidth(
        constraints.maxWidth,
        sizeLevel,
      );
      final itemHeight = itemWidth / kChannelCardAspectRatio;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Row(
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                if (trailing != null) trailing,
              ],
            ),
          ),
          SizedBox(
            height: itemHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: kChannelGridSpacing,
              ),
              itemCount: channels.length,
              separatorBuilder: (_, __) =>
                  const SizedBox(width: kChannelGridSpacing),
              itemBuilder: (_, i) {
                final channel = channels[i];
                return SizedBox(
                  key: ValueKey(channel.id),
                  width: itemWidth,
                  height: itemHeight,
                  child: ChannelItemWidget(
                    channel: channel,
                    width: itemWidth,
                  ),
                );
              },
            ),
          ),
        ],
      );
    },
  );
}

/// 「全部频道」小标题:当最近播放行或收藏行可见时显示(与上方留间距),否则不占位。
class AllChannelsHeader extends StatelessWidget {
  const AllChannelsHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final (hasRecent, hasFavs) = context
        .select<MediaProvider, (bool, bool)>(
          (mp) => (
            mp.recentChannels.isNotEmpty,
            mp.currentPlaylistFavorites.isNotEmpty,
          ),
        );
    return AnimatedBuilder(
      animation: Listenable.merge([showRecentModule, showFavoritesRow]),
      builder: (_, __) {
        final recentVisible = showRecentModule.value && hasRecent;
        final favVisible = showFavoritesRow.value && hasFavs;
        if (!recentVisible && !favVisible) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: Text(
            l.allChannels,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        );
      },
    );
  }
}

/// 首页「最近播放」横向行。空列表或开关关时不显示(不占位)。
class RecentPlayedWidget extends StatelessWidget {
  const RecentPlayedWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return ValueListenableBuilder<bool>(
      valueListenable: showRecentModule,
      builder: (_, show, __) {
        if (!show) return const SizedBox.shrink();
        return Selector<MediaProvider, (List<Channel>, int)>(
          selector: (_, mp) => (mp.recentChannels, mp.gridSizeLevel),
          builder: (context, data, ___) {
            final (recent, sizeLevel) = data;
            if (recent.isEmpty) return const SizedBox.shrink();
            return _channelRow(
              context,
              title: l.recentlyPlayed,
              channels: recent,
              sizeLevel: sizeLevel,
              trailing: InkWell(
                onTap: () =>
                    Provider.of<MediaProvider>(context, listen: false)
                        .clearRecent(),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Text(
                    l.clearAll,
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 首页「收藏」横向行:仅显示当前播放列表内的收藏;空时不显示。
class FavoritesRowWidget extends StatelessWidget {
  const FavoritesRowWidget({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return ValueListenableBuilder<bool>(
      valueListenable: showFavoritesRow,
      builder: (_, show, __) {
        if (!show) return const SizedBox.shrink();
        return Selector<MediaProvider, (List<Channel>, int)>(
          selector: (_, mp) => (mp.currentPlaylistFavorites, mp.gridSizeLevel),
          builder: (context, data, ___) {
            final (favs, sizeLevel) = data;
            if (favs.isEmpty) return const SizedBox.shrink();
            return _channelRow(
              context,
              title: l.favorites,
              channels: favs,
              sizeLevel: sizeLevel,
            );
          },
        );
      },
    );
  }
}
