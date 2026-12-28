import 'package:flutter/material.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/presentation/widgets/channel_item_widget.dart';

const double kChannelGridSpacing = 8.0;
const double kChannelCardAspectRatio = 16 / 12;

int computeChannelGridCrossAxisCount(double maxWidth, int sizeLevel) {
  int base;
  if (maxWidth < 380) {
    base = 2;
  } else if (maxWidth < 570) {
    base = 3;
  } else if (maxWidth < 800) {
    base = 4;
  } else {
    base = 6;
  }
  // sizeLevel: 2=默认; <2 列数减少(项更大); >2 列数增多(项更小)
  final count = base + (sizeLevel - 2);
  return count.clamp(2, 12);
}

double computeChannelGridItemWidth(double maxWidth, int sizeLevel) {
  final cross = computeChannelGridCrossAxisCount(maxWidth, sizeLevel);
  final usable =
      maxWidth - (cross - 1) * kChannelGridSpacing - 2 * kChannelGridSpacing;
  return usable / cross;
}

class ChannelListWidget extends StatelessWidget {
  final List<Channel> channels;

  /// 显示大小档位(0 最大 .. 4 最小,2=默认)。
  final int sizeLevel;

  const ChannelListWidget({
    super.key,
    required this.channels,
    this.sizeLevel = 2,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final crossAxisCount = computeChannelGridCrossAxisCount(
          constraints.maxWidth,
          sizeLevel,
        );
        final itemWidth = computeChannelGridItemWidth(
          constraints.maxWidth,
          sizeLevel,
        );

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: kChannelGridSpacing),
          child: GridView.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              mainAxisSpacing: kChannelGridSpacing,
              crossAxisSpacing: kChannelGridSpacing,
              childAspectRatio: kChannelCardAspectRatio,
            ),
            itemCount: channels.length,
            itemBuilder: (context, index) {
              final channel = channels[index];
              return ChannelItemWidget(
                key: ValueKey(channel.id),
                channel: channel,
                width: itemWidth,
              );
            },
          ),
        );
      },
    );
  }
}
