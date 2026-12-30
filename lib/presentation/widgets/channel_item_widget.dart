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
    final (testResult, isFavorite) = context
        .select<MediaProvider, (ChannelTestResult?, bool)>(
          (mp) => (
            mp.getChannelTestResult(channel.id),
            mp.isFavoriteId(channel.id),
          ),
        );
    final groupTitle = channel.source.isNotEmpty
        ? channel.source.first.groupTitle.trim()
        : '';
    final displayTitle = channel.id.isNotEmpty ? channel.id : channel.name;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: XBaseButton(
        onPressed: () {
          final favs =
              Provider.of<MediaProvider>(context, listen: false)
                  .favoriteChannels;
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => PlayerScreen(
                channel: channel,
                favoriteChannels: favs,
              ),
            ),
          );
        },
        onMore: () => ChannelActions.handleMoreAction(context, channel),
        // 菜单键留给首页"回到在播小窗";频道"更多操作"仍可长按 OK 触发,避免与之冲突
        menuKeyAsMore: false,
        child: (isFocused) => SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: 16 / 9,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 显示台标
                    Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(8.0),
                      decoration: const BoxDecoration(
                        color: AppTokens.surfaceThumb,
                        borderRadius: BorderRadius.vertical(
                          top: Radius.circular(AppDimens.radius),
                          bottom: Radius.circular(AppDimens.radius),
                        ),
                      ),
                      child: _buildLogo(isFocused, dpr),
                    ),
                    // Group Title - 左下角(仅非空时展示)
                    if (groupTitle.isNotEmpty)
                      Positioned(
                        bottom: 8.0,
                        left: 8.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8.0,
                            vertical: 4.0,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.surfaceBadge,
                            borderRadius: BorderRadius.circular(
                              AppDimens.radiusSm,
                            ),
                          ),
                          child: Text(
                            groupTitle,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: width * 0.06,
                            ),
                          ),
                        ),
                      ),
                    // Latency Tag 或错误提示 - 右上角
                    if (testResult != null)
                      Positioned(
                        top: 8.0,
                        right: 8.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8.0,
                            vertical: 4.0,
                          ),
                          decoration: BoxDecoration(
                            color: _getStatusColor(testResult),
                            borderRadius: BorderRadius.circular(4.0),
                          ),
                          child: Text(
                            _getStatusText(testResult),
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: width * 0.06,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      right: 8.0,
                      bottom: 8.0,
                      child: Icon(
                        isFavorite ? Icons.favorite : Icons.favorite_border,
                        color: isFavorite ? Colors.red : Colors.white,
                        size: width * 0.12,
                      ),
                    ),
                    if (isFocused)
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: AppTokens.focusPlayOverlay,
                            borderRadius: BorderRadius.circular(
                              AppDimens.radius,
                            ),
                          ),
                          child: Center(
                            child: Icon(
                              Icons.play_circle,
                              color: Colors.white,
                              size: width * 0.3,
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
                      vertical: 4.0,
                      horizontal: 8.0,
                    ),
                    child: Center(
                      child: Text(
                        displayTitle,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: width * 0.07,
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
      ),
    );
  }

  /// 构建 Logo(无 URL 时直接返回占位图标,避免发起无效网络请求;指定 memCacheWidth 降低纹理内存)
  Widget _buildLogo(bool isFocused, double dpr) {
    final innerWidth = (width - 16.0).clamp(24.0, double.infinity);
    final logoWidth = innerWidth * 0.4 * (isFocused ? 1.1 : 1.0);
    final logo = channel.logo;
    if (logo == null || logo.isEmpty) {
      return Icon(
        Icons.live_tv,
        color: Colors.white70,
        size: logoWidth * 0.8,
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
            Icons.signal_wifi_statusbar_connected_no_internet_4,
            color: Colors.white70,
            size: logoWidth * 0.8,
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
        return Colors.red;
      case TestStatus.testing:
        return Colors.blue;
      case TestStatus.idle:
        return Colors.grey;
    }
  }

  Color _getLatencyColor(LatencyLevel level) {
    switch (level) {
      case LatencyLevel.excellent:
        return Colors.green;
      case LatencyLevel.good:
        return Colors.orange;
      case LatencyLevel.poor:
        return Colors.red;
      case LatencyLevel.unknown:
        return Colors.grey;
    }
  }
}
