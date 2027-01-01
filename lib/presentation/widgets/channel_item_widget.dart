import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/actions/channel_actions.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/channel_test_result.dart';
import 'package:xplayer/presentation/screens/player.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/components/x_base_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

class ChannelItemWidget extends StatelessWidget {
  final Channel channel;
  final double width;
  final bool? hideTitle;

  const ChannelItemWidget({
    super.key,
    required this.channel,
    required this.width,
    this.hideTitle,
  });

  @override
  Widget build(BuildContext context) {
    final (
      testResult,
      isFavorite,
    ) = context.select<MediaProvider, (ChannelTestResult?, bool)>(
      (mp) =>
          (mp.getChannelTestResult(channel.id), mp.isFavoriteId(channel.id)),
    );
    final groupTitle = channel.source.isNotEmpty
        ? channel.source.first.groupTitle.trim()
        : '';
    final displayTitle = channel.id.isNotEmpty ? channel.id : channel.name;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return XBaseButton(
      onPressed: () {
        final favs = Provider.of<MediaProvider>(
          context,
          listen: false,
        ).favoriteChannels;
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) =>
                PlayerScreen(channel: channel, favoriteChannels: favs),
          ),
        );
      },
      onMore: () => ChannelActions.handleMoreAction(context, channel),
      menuKeyAsMore: false,
      child: (isFocused) => AnimatedContainer(
        duration: AppDurations.fast,
        width: width,
        decoration: BoxDecoration(
          color: AppTokens.surfaceGlass,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isFocused
                ? AppTokens.brand
                : Colors.white.withValues(alpha: 0.10),
            width: isFocused ? 1.8 : 1.0,
          ),
          boxShadow: isFocused
              ? [
                  BoxShadow(
                    color: AppTokens.brand.withValues(alpha: 0.25),
                    blurRadius: 14,
                    offset: const Offset(0, 4),
                  ),
                ]
              : const [
                  BoxShadow(
                    color: Color(0x4D000000),
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  ),
                ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(8.0),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.04),
                    ),
                    child: _buildLogo(isFocused, dpr),
                  ),
                  if (groupTitle.isNotEmpty)
                    Positioned(
                      bottom: 6.0,
                      left: 6.0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7.0,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: AppTokens.surfaceBadge,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.12),
                          ),
                        ),
                        child: Text(
                          groupTitle,
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: (width * 0.058).clamp(9.5, 12.0),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  if (testResult != null)
                    Positioned(
                      top: 6.0,
                      right: 6.0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7.0,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: _getStatusColor(testResult),
                          borderRadius: BorderRadius.circular(6.0),
                        ),
                        child: Text(
                          _getStatusText(testResult),
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: (width * 0.058).clamp(9.5, 12.0),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    right: 7.0,
                    bottom: 6.0,
                    child: Icon(
                      isFavorite
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      color: isFavorite ? Colors.redAccent : Colors.white54,
                      size: (width * 0.11).clamp(14.0, 22.0),
                    ),
                  ),
                  if (isFocused)
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: const BoxDecoration(
                          color: AppTokens.focusPlayOverlay,
                        ),
                        child: Center(
                          child: Icon(
                            Icons.play_circle_fill_rounded,
                            color: AppTokens.brand,
                            size: width * 0.28,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (hideTitle != true)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 3.0,
                    horizontal: 8.0,
                  ),
                  child: Center(
                    child: Text(
                      displayTitle,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: (width * 0.068).clamp(11.0, 14.5),
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogo(bool isFocused, double dpr) {
    final innerWidth = (width - 16.0).clamp(24.0, double.infinity);
    final logoWidth = innerWidth * 0.4 * (isFocused ? 1.08 : 1.0);
    final logo = channel.logo;
    if (logo == null || logo.isEmpty) {
      return Icon(
        Icons.live_tv_rounded,
        color: AppTokens.brand.withValues(alpha: 0.78),
        size: logoWidth * 0.78,
      );
    }
    final cacheWidth = (innerWidth * 0.44 * dpr).round().clamp(48, 320);
    return SizedBox(
      width: logoWidth,
      child: CachedNetworkImage(
        imageUrl: logo,
        memCacheWidth: cacheWidth,
        fit: BoxFit.fitWidth,
        errorWidget: (_, __, ___) {
          return Icon(
            Icons.live_tv_rounded,
            color: Colors.white54,
            size: logoWidth * 0.78,
          );
        },
      ),
    );
  }

  String _getStatusText(ChannelTestResult result) {
    switch (result.status) {
      case TestStatus.success:
        return '${result.latency}ms';
      case TestStatus.timeout:
        return result.errorMessage ?? '超时';
      case TestStatus.failed:
        return result.errorMessage ?? '失败';
      case TestStatus.testing:
        return '测试中';
      case TestStatus.idle:
        return '';
    }
  }

  Color _getStatusColor(ChannelTestResult result) {
    switch (result.status) {
      case TestStatus.success:
        return _getLatencyColor(result.latencyLevel);
      case TestStatus.timeout:
      case TestStatus.failed:
        return AppTokens.error.withValues(alpha: 0.88);
      case TestStatus.testing:
        return AppTokens.info.withValues(alpha: 0.88);
      case TestStatus.idle:
        return Colors.black54;
    }
  }

  Color _getLatencyColor(LatencyLevel level) {
    switch (level) {
      case LatencyLevel.excellent:
        return const Color(0xD91B8E4B);
      case LatencyLevel.good:
        return const Color(0xD9C77700);
      case LatencyLevel.poor:
        return const Color(0xD9C62828);
      case LatencyLevel.unknown:
        return Colors.black54;
    }
  }
}
