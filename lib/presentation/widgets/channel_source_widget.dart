import 'package:flutter/widgets.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/shared/components/ipv6_badge.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/utils/url_utils.dart';

typedef OnSourceSwitchCallback = Future<void> Function(String link);

class ChannelSourceWidget extends StatelessWidget {
  static final RegExp _leadingSeparatorRegex = RegExp(r'^[-_]+');

  final Channel channel;
  final String link;
  final OnSourceSwitchCallback? onSourceSwitch;

  const ChannelSourceWidget({
    super.key,
    required this.channel,
    required this.link,
    this.onSourceSwitch,
  });

  String _formatSourceName(BuildContext context, String name, int index1Based) {
    final upperName = name.toUpperCase();
    final upperId = channel.id.toUpperCase();
    final modifiedTitle = upperName
        .replaceAll(upperId, '')
        .replaceAll(_leadingSeparatorRegex, '')
        .trim();
    final hasId = upperId.isNotEmpty && upperName.contains(upperId);

    // title 不含频道 id,或去掉 id 后为空(title 本身就等于频道 id / title 为空)
    // → 回退为「源 N」,避免源名字空白
    if (!hasId || modifiedTitle.isEmpty) {
      return '${AppLocalizations.of(context)!.source}$index1Based';
    }
    return modifiedTitle;
  }

  List<Source> get _dedupSources {
    final seen = <String>{};
    final result = <Source>[];
    for (final s in channel.source) {
      if (seen.add(s.link)) {
        result.add(s);
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final list = _dedupSources;
    // 源较多时可纵向滚动,避免超出浮层被裁切
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < list.length; i++)
              Column(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      XTextButton(
                        text: _formatSourceName(context, list[i].title, i + 1),
                        size: XTextButtonSize.large,
                        width: 196,
                        autofocus: link == list[i].link,
                        onPressed: () {
                          if (link != list[i].link && onSourceSwitch != null) {
                            onSourceSwitch!(list[i].link);
                          }
                        },
                        type: link == list[i].link
                            ? XTextButtonType.primary
                            : XTextButtonType.defaultType,
                      ),
                      // IPv6 源:右上角浮标
                      if (isIpv6Url(list[i].link))
                        const Positioned(
                          top: -6,
                          right: -6,
                          child: Ipv6Badge(corner: true),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
