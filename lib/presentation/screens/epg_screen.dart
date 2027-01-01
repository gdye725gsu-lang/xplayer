import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/programme_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/screens/player.dart';
import 'package:xplayer/presentation/widgets/epg_channel_column.dart';
import 'package:xplayer/presentation/widgets/epg_programme_block.dart';
import 'package:xplayer/presentation/widgets/epg_time_axis.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/epg_metrics.dart';

import 'guide_studio.dart';

class EpgScreen extends StatefulWidget {
  const EpgScreen({super.key});

  @override
  State<EpgScreen> createState() => _EpgScreenState();
}

class _EpgScreenState extends State<EpgScreen> {
  static const double _kHorizontalOverscanPx = 480.0;

  final ScrollController _hCtrl = ScrollController(); // 主区横向(时间)
  final ScrollController _vCtrl = ScrollController(); // 主区纵向(频道)
  final ScrollController _axisCtrl = ScrollController(); // 时间轴,跟随 _hCtrl
  final ScrollController _colCtrl = ScrollController(); // 频道列,跟随 _vCtrl
  Timer? _nowTimer;
  DateTime _now = DateTime.now();
  bool _scrolledToNow = false;

  @override
  void initState() {
    super.initState();
    _hCtrl.addListener(() {
      if (_axisCtrl.hasClients && _axisCtrl.offset != _hCtrl.offset) {
        _axisCtrl.jumpTo(_hCtrl.offset);
      }
    });
    _vCtrl.addListener(() {
      if (_colCtrl.hasClients && _colCtrl.offset != _vCtrl.offset) {
        _colCtrl.jumpTo(_vCtrl.offset);
      }
    });
    // 每分钟只刷新「现在线」位置;复用 MediaProvider.programmesByChannel 缓存避免重排全量节目单
    _nowTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _nowTimer?.cancel();
    _hCtrl.dispose();
    _vCtrl.dispose();
    _axisCtrl.dispose();
    _colCtrl.dispose();
    super.dispose();
  }

  void _scrollToNow(EpgMetrics metrics) {
    if (_scrolledToNow || !_hCtrl.hasClients) return;
    _scrolledToNow = true;
    final target = (metrics.xForTime(_now) - 80).clamp(
      0.0,
      _hCtrl.position.maxScrollExtent,
    );
    _hCtrl.jumpTo(target);
  }

  void _openChannel(Channel c, MediaProvider media) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PlayerScreen(channel: c, favoriteChannels: media.favoriteChannels),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final media = Provider.of<MediaProvider>(context);
    final grouped = media.programmesByChannel;
    final metrics = EpgMetrics.fromProgrammes(media.programmes, now: _now);
    final channels = channelsWithIndexedEpg(media.channels, grouped);
    final nowX = metrics.xForTime(_now);

    if (channels.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _scrollToNow(metrics),
      );
    }

    return Scaffold(
      backgroundColor: AppTokens.surfaceCanvas,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(
          l.epg,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        iconTheme: const IconThemeData(color: Colors.white),
        actions: [
          IconButton(
            icon: const Icon(Icons.manage_search_rounded),
            tooltip: l.proProgrammeFinder,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => const GuideStudioScreen(startWithShows: true),
              ),
            ),
          ),
        ],
      ),
      body: channels.isEmpty
          ? _empty(l)
          : Column(
              children: [
                Row(
                  children: [
                    SizedBox(
                      width: metrics.channelColWidth,
                      height: metrics.timeAxisHeight,
                    ),
                    Expanded(
                      child: EpgTimeAxis(
                        metrics: metrics,
                        controller: _axisCtrl,
                      ),
                    ),
                  ],
                ),
                Expanded(
                  child: Row(
                    children: [
                      EpgChannelColumn(
                        channels: channels,
                        metrics: metrics,
                        controller: _colCtrl,
                      ),
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, viewportConstraints) {
                            final viewportW = viewportConstraints.maxWidth;
                            return SingleChildScrollView(
                              controller: _hCtrl,
                              scrollDirection: Axis.horizontal,
                              child: SizedBox(
                                width: metrics.contentWidth,
                                child: AnimatedBuilder(
                                  animation: _hCtrl,
                                  builder: (context, _) {
                                    final scrollX = _hCtrl.hasClients
                                        ? _hCtrl.offset
                                        : (nowX - 80).clamp(
                                            0.0,
                                            metrics.contentWidth,
                                          );
                                    final cullStart =
                                        scrollX - _kHorizontalOverscanPx;
                                    final cullEnd =
                                        scrollX +
                                        viewportW +
                                        _kHorizontalOverscanPx;
                                    return ListView.builder(
                                      controller: _vCtrl,
                                      itemExtent: metrics.rowHeight,
                                      itemCount: channels.length,
                                      itemBuilder: (ctx, i) {
                                        final c = channels[i];
                                        final progs =
                                            grouped[c.id.toLowerCase()] ??
                                            const [];
                                        return RepaintBoundary(
                                          child: _row(
                                            c,
                                            progs,
                                            metrics,
                                            nowX,
                                            cullStart,
                                            cullEnd,
                                            media,
                                          ),
                                        );
                                      },
                                    );
                                  },
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _row(
    Channel c,
    List<Programme> progs,
    EpgMetrics metrics,
    double nowX,
    double cullStart,
    double cullEnd,
    MediaProvider media,
  ) {
    final visibleBlocks = <Widget>[];
    for (final p in progs) {
      final left = metrics.xForTime(p.start);
      if (left > cullEnd) break;
      final width = metrics.widthForRange(p.start, p.stop);
      if (left + width < cullStart) continue;
      visibleBlocks.add(
        Positioned(
          left: left,
          top: 0,
          width: width,
          height: metrics.rowHeight,
          child: EpgProgrammeBlock(
            programme: p,
            live: isLive(p, _now),
            onTap: () => _openChannel(c, media),
          ),
        ),
      );
    }

    return SizedBox(
      width: metrics.contentWidth,
      height: metrics.rowHeight,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          ...visibleBlocks,
          if (nowX >= cullStart && nowX <= cullEnd)
            Positioned(
              left: nowX,
              top: 0,
              height: metrics.rowHeight,
              width: 2,
              child: ColoredBox(color: AppTokens.brand),
            ),
        ],
      ),
    );
  }

  Widget _empty(AppLocalizations l) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
        decoration: BoxDecoration(
          color: AppTokens.surfaceGlass,
          borderRadius: BorderRadius.circular(AppDimens.radiusXl),
          border: Border.all(color: AppTokens.borderSubtle),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 58,
              height: 58,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.06),
                shape: BoxShape.circle,
                border: Border.all(color: AppTokens.borderSubtle),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.event_busy_rounded,
                color: AppTokens.brand,
                size: 28,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              l.epgEmptyTitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              l.epgEmptyHint,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white60, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
