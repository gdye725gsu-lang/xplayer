import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/channel_item_widget.dart';
import 'package:xplayer/presentation/widgets/channel_list_widget.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/player_settings.dart';

Widget _sectionTitleRow(String title, {Widget? trailing}) {
  return Padding(
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
    child: Row(
      children: [
        Container(
          width: 3.5,
          height: 14,
          decoration: BoxDecoration(
            color: AppTokens.brand,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
          ),
        ),
        const Spacer(),
        if (trailing != null) trailing,
      ],
    ),
  );
}

/// 首页横向频道行。单项复用 [ChannelItemWidget]，与全部频道一致。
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
          _sectionTitleRow(title, trailing: trailing),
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
                  child: ChannelItemWidget(channel: channel, width: itemWidth),
                );
              },
            ),
          ),
        ],
      );
    },
  );
}

/// 「全部频道」小标题：当收藏行在首页可见时显示，否则不占位。
class AllChannelsHeader extends StatelessWidget {
  const AllChannelsHeader({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final hasFavs = context.select<MediaProvider, bool>(
      (mp) => mp.currentPlaylistFavorites.isNotEmpty,
    );
    return ValueListenableBuilder<bool>(
      valueListenable: showFavoritesRow,
      builder: (_, showFavs, __) {
        if (!showFavs || !hasFavs) return const SizedBox.shrink();
        return _sectionTitleRow(l.allChannels);
      },
    );
  }
}

/// 首页「收藏」横向行：仅显示当前播放列表内的收藏；空时不显示。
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
