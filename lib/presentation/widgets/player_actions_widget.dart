import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/providers/global_provider.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/shared/components/ipv6_badge.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/utils/url_utils.dart';

typedef PlayPauseCallback = void Function(bool isPlaying);
typedef FavoriteCallback = Future<void> Function();

/// 朝向模式:自动跟随设备 / 锁定竖屏 / 锁定横屏(锁定即使系统开了自动旋转也生效)。
enum _OrientMode { auto, portrait, landscape }

class PlayerActionsWidget extends StatefulWidget {
  final XPlayerBackend backend;
  final PlayPauseCallback onPlayPause;
  final FavoriteCallback onFavorite;
  final List<Channel> favoriteChannels;
  final Channel channel;
  final VoidCallback? onFocusChange;
  final VoidCallback? showChannelSelect;
  final VoidCallback? onRetryInit;
  final VoidCallback? showSourceSwitch;
  final VoidCallback? onToggleDiag;

  /// 当前播放的源地址(用于判断 IPv6 角标)
  final String? sourceLink;

  /// 当前流是否有多档画质可选(决定画质按钮是否显示)
  final bool hasQualityOptions;
  final VoidCallback? showQualitySelect;
  final VoidCallback? showSleepTimer;

  /// 是否有多音轨(决定音轨按钮是否显示)
  final bool hasAudioTracks;
  final VoidCallback? showAudioTrackSelect;
  final VoidCallback? onCast;

  const PlayerActionsWidget({
    super.key,
    required this.backend,
    required this.onPlayPause,
    required this.onFavorite,
    required this.favoriteChannels,
    required this.channel,
    this.onFocusChange,
    this.showChannelSelect,
    this.onRetryInit,
    this.showSourceSwitch,
    this.onToggleDiag,
    this.sourceLink,
    this.hasQualityOptions = false,
    this.showQualitySelect,
    this.showSleepTimer,
    this.hasAudioTracks = false,
    this.showAudioTrackSelect,
    this.onCast,
  });

  @override
  State<PlayerActionsWidget> createState() => _PlayerActionsWidgetState();
}

class _PlayerActionsWidgetState extends State<PlayerActionsWidget> {
  static final DateFormat _hhmmFormat = DateFormat('HH:mm');

  late bool _isPlaying;
  bool _isFavorite = false;
  _OrientMode _orientMode = _OrientMode.auto;

  @override
  void initState() {
    super.initState();
    final v0 = widget.backend.notifier.value;
    _isPlaying = v0.isPlaying || v0.isBuffering;
    _syncIsFavorite();
    if (!v0.hasError) {
      widget.backend.notifier.addListener(_updateIsPlaying);
    }
  }

  @override
  void didUpdateWidget(PlayerActionsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.backend, oldWidget.backend)) {
      try {
        oldWidget.backend.notifier.removeListener(_updateIsPlaying);
      } catch (_) {}
      final v = widget.backend.notifier.value;
      _isPlaying = v.isPlaying || v.isBuffering;
      if (!v.hasError) {
        widget.backend.notifier.addListener(_updateIsPlaying);
      }
    }
    if (widget.favoriteChannels != oldWidget.favoriteChannels ||
        widget.channel.id != oldWidget.channel.id) {
      _syncIsFavorite();
    }
  }

  void _syncIsFavorite() {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final fav = mediaProvider.isFavoriteId(widget.channel.id);
    if (fav != _isFavorite) {
      _isFavorite = fav;
    }
  }

  void _updateIsFavorite() {
    if (!mounted) return;
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final fav = mediaProvider.isFavoriteId(widget.channel.id);
    if (fav != _isFavorite) {
      setState(() => _isFavorite = fav);
    }
  }

  @override
  void dispose() {
    try {
      widget.backend.notifier.removeListener(_updateIsPlaying);
    } catch (_) {}
    super.dispose();
  }

  void _updateIsPlaying() {
    final v = widget.backend.notifier.value;
    final playing = v.isPlaying || v.isBuffering;
    if (playing != _isPlaying && mounted) {
      setState(() => _isPlaying = playing);
    }
  }

  void _handlePlayPause() {
    if (_isPlaying) {
      widget.backend.pause();
    } else {
      widget.backend.play();
    }
    widget.onPlayPause(_isPlaying);
  }

  void _cycleOrientation() {
    setState(() {
      _orientMode = _OrientMode.values[(_orientMode.index + 1) % 3];
    });
    switch (_orientMode) {
      case _OrientMode.auto:
        SystemChrome.setPreferredOrientations(const []);
        break;
      case _OrientMode.portrait:
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
        break;
      case _OrientMode.landscape:
        SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        break;
    }
  }

  IconData get _orientIcon {
    switch (_orientMode) {
      case _OrientMode.auto:
        return Icons.screen_rotation;
      case _OrientMode.portrait:
        return Icons.screen_lock_portrait;
      case _OrientMode.landscape:
        return Icons.screen_lock_landscape;
    }
  }

  @override
  Widget build(BuildContext context) {
    final iDWidget = Text(
      widget.channel.id,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 50,
        decoration: TextDecoration.none,
      ),
    );

    final globalProvider = Provider.of<GlobalProvider>(context, listen: false);
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final isMobile = globalProvider.isMobile;
    final mediaQuery = MediaQuery.of(context);
    final wide = mediaQuery.size.width >= 600;
    final logoCacheHeight = (42 * mediaQuery.devicePixelRatio).round().clamp(
          42,
          256,
        );

    final l = AppLocalizations.of(context)!;
    final nowTs = DateTime.now();
    final (_, curProg, nextProg) = mediaProvider.currentAndNextProgramme(
      widget.channel.id,
      nowTs,
    );
    double? curProgress;
    String? curRemaining;
    if (curProg != null) {
      final totalSec = curProg.stop.difference(curProg.start).inSeconds;
      final elapsedSec = nowTs.difference(curProg.start).inSeconds;
      if (totalSec > 0) curProgress = (elapsedSec / totalSec).clamp(0.0, 1.0);
      final remMin = curProg.stop.difference(nowTs).inMinutes;
      if (remMin > 0) curRemaining = l.epgRemaining(remMin);
    }

    final infoRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (widget.channel.logo != null && widget.channel.logo!.isNotEmpty)
          CachedNetworkImage(
            imageUrl: widget.channel.logo!,
            height: 42,
            memCacheHeight: logoCacheHeight,
            fit: BoxFit.fitHeight,
            errorWidget: (context, url, error) => iDWidget,
          )
        else
          iDWidget,
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      curProg != null
                          ? curProg.title
                          : (widget.channel.name.isNotEmpty
                              ? widget.channel.name
                              : widget.channel.id),
                      style: const TextStyle(
                        color: Colors.white,
                        decoration: TextDecoration.none,
                        fontSize: 22,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _streamInfoChip(),
                  if (isIpv6Url(widget.sourceLink)) ...[
                    const SizedBox(width: 6),
                    const Ipv6Badge(),
                  ],
                ],
              ),
              if (curProg != null) ...[
                const SizedBox(height: 2),
                Row(
                  children: [
                    Text(
                      '${formatTime(curProg.start)}-${formatTime(curProg.stop)}',
                      style: const TextStyle(
                        color: Colors.white70,
                        decoration: TextDecoration.none,
                        fontSize: 12,
                      ),
                    ),
                    if (curRemaining != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        curRemaining,
                        style: const TextStyle(
                          color: Colors.white54,
                          decoration: TextDecoration.none,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
                if (curProgress != null) ...[
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: curProgress,
                      minHeight: 3,
                      backgroundColor: Colors.white24,
                      valueColor:
                          const AlwaysStoppedAnimation<Color>(Colors.redAccent),
                    ),
                  ),
                ],
              ],
              if (nextProg != null) ...[
                const SizedBox(height: 4),
                Text(
                  '${l.epgNext} ${formatTime(nextProg.start)}  ${nextProg.title}',
                  style: const TextStyle(
                    color: Colors.white54,
                    decoration: TextDecoration.none,
                    fontSize: 12,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ],
          ),
        ),
      ],
    );

    final hasError = widget.backend.notifier.value.hasError;
    final actionButtons = <Widget>[
      if (hasError) ...[
        XIconButton(
          icon: Icons.refresh,
          label: l.retry,
          autofocus: true,
          onPressed: () => widget.onRetryInit?.call(),
        ),
        const SizedBox(width: 8),
      ],
      XIconButton(
        onPressed: _handlePlayPause,
        autofocus: !hasError,
        icon: _isPlaying ? Icons.pause : Icons.play_arrow,
        label: _isPlaying ? l.pause : l.play,
      ),
      const SizedBox(width: 8),
      XIconButton(
        onPressed: () async {
          await widget.onFavorite();
          if (!mounted) return;
          _updateIsFavorite();
        },
        iconColor: _isFavorite ? Colors.red : Colors.white,
        icon: _isFavorite ? Icons.favorite : Icons.favorite_outline,
        label: _isFavorite ? l.favorited : l.favorite,
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.list,
        label: l.channelList,
        onPressed: () => widget.showChannelSelect?.call(),
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.swap_horiz,
        label: l.sourceSwitch,
        onPressed: () => widget.showSourceSwitch?.call(),
      ),
      const SizedBox(width: 8),
      if (widget.hasQualityOptions) ...[
        XIconButton(
          icon: Icons.high_quality,
          label: l.quality,
          onPressed: () => widget.showQualitySelect?.call(),
        ),
        const SizedBox(width: 8),
      ],
      if (widget.hasAudioTracks) ...[
        XIconButton(
          icon: Icons.audiotrack,
          label: l.audioTrack,
          onPressed: () => widget.showAudioTrackSelect?.call(),
        ),
        const SizedBox(width: 8),
      ],
      if (widget.onCast != null) ...[
        XIconButton(
          icon: Icons.live_tv,
          label: l.actionCast,
          onPressed: () => widget.onCast!(),
        ),
        const SizedBox(width: 8),
      ],
      XIconButton(
        icon: Icons.bedtime,
        label: l.actionSleep,
        onPressed: () => widget.showSleepTimer?.call(),
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.info_outline,
        label: l.actionDiag,
        onPressed: () => widget.onToggleDiag?.call(),
      ),
      if (isMobile) const SizedBox(width: 8),
      if (isMobile)
        XIconButton(
          icon: _orientIcon,
          label: l.actionRotate,
          onPressed: _cycleOrientation,
        ),
    ];

    return Focus(
      skipTraversal: true,
      canRequestFocus: false,
      onKeyEvent: (_, __) {
        widget.onFocusChange?.call();
        return KeyEventResult.ignored;
      },
      child: Listener(
        onPointerDown: (_) => widget.onFocusChange?.call(),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            width: double.infinity,
            constraints: BoxConstraints(
              minHeight: 96,
              maxHeight: mediaQuery.size.height,
            ),
            color: const Color.fromRGBO(48, 48, 48, 0.86),
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(child: infoRow),
                      const SizedBox(width: 16),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: actionButtons,
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      infoRow,
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: actionButtons,
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  String? _resolutionLabel() {
    final Size s = widget.backend.notifier.value.size;
    final int lines = (s.width < s.height ? s.width : s.height).round();
    if (lines <= 0) return null;
    if (lines >= 2000) return '4K';
    if (lines >= 1000) return '1080P';
    if (lines >= 700) return '720P';
    if (lines >= 576) return '576P';
    return 'SD';
  }

  Widget _streamInfoChip() {
    final String? label = _resolutionLabel();
    if (label == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.18),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          decoration: TextDecoration.none,
        ),
      ),
    );
  }

  String formatTime(DateTime time) {
    return _hhmmFormat.format(time.toLocal());
  }
}
