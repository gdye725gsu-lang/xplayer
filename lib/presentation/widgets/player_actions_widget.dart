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
import 'package:xplayer/services/sleep_timer.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/shared/components/ipv6_badge.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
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

  /// 当前播放的源地址(用于判断 IPv6 角标与多源序号)
  final String? sourceLink;

  /// 当前流是否有多档画质可选(决定画质按钮是否显示)
  final bool hasQualityOptions;
  final VoidCallback? showQualitySelect;
  final VoidCallback? showSleepTimer;

  /// 是否有多音轨(决定音轨按钮是否显示)
  final bool hasAudioTracks;
  final VoidCallback? showAudioTrackSelect;
  final VoidCallback? onCast;

  /// whisper.cpp 实时语音转字幕控制与语言切换
  final WhisperController? whisperController;
  final VoidCallback? onToggleWhisper;
  final VoidCallback? showWhisperSettings;

  /// 顶部返回与空白区域点击关闭浮层回调(可选)
  final VoidCallback? onBack;
  final VoidCallback? onDismiss;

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
    this.whisperController,
    this.onToggleWhisper,
    this.showWhisperSettings,
    this.onBack,
    this.onDismiss,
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

  Widget _buildLogoAvatar(int cacheHeight) {
    final fallbackIcon = Icon(
      Icons.live_tv_rounded,
      color: AppTokens.brand,
      size: 24,
    );
    final hasLogo =
        widget.channel.logo != null && widget.channel.logo!.trim().isNotEmpty;
    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      clipBehavior: Clip.antiAlias,
      alignment: Alignment.center,
      child: hasLogo
          ? Padding(
              padding: const EdgeInsets.all(6),
              child: CachedNetworkImage(
                imageUrl: widget.channel.logo!,
                height: 36,
                memCacheHeight: cacheHeight,
                fit: BoxFit.contain,
                errorWidget: (_, __, ___) => fallbackIcon,
              ),
            )
          : fallbackIcon,
    );
  }

  String? _sourceIndexBadgeText() {
    final seen = <String>[];
    for (final s in widget.channel.source) {
      if (!seen.contains(s.link)) {
        seen.add(s.link);
      }
    }
    if (seen.length <= 1) return null;
    final idx = widget.sourceLink != null
        ? seen.indexOf(widget.sourceLink!)
        : 0;
    final current = idx >= 0 ? idx + 1 : 1;
    return '$current/${seen.length}';
  }

  Widget _buildTopBar(AppLocalizations l, String channelTitle) {
    final sleepRem = sleepTimer.isActive ? sleepTimer.remaining : null;
    final whisper = widget.whisperController;
    final whisperOn = whisper?.isEnabled ?? false;
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xBF0A0C10), Color(0x000A0C10)],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 16, 12),
          child: Row(
            children: [
              XIconButton(
                icon: Icons.arrow_back_rounded,
                tooltipMessage: l.back,
                onPressed: widget.onBack,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  channelTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.none,
                  ),
                ),
              ),
              if (whisperOn) ...[
                GestureDetector(
                  onTap: widget.showWhisperSettings,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xCC161A22),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AppTokens.brand.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.closed_caption_rounded,
                          size: 14,
                          color: AppTokens.brand,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          whisper!.activeLanguageBadge,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (sleepRem != null) const SizedBox(width: 8),
              ],
              if (sleepRem != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xCC161A22),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: AppTokens.brand.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.bedtime_rounded,
                        size: 14,
                        color: AppTokens.brand,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '${sleepRem.inMinutes + 1}m',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wc = widget.whisperController;
    if (wc != null) {
      return ListenableBuilder(
        listenable: wc,
        builder: (ctx, _) => _buildControlsBody(ctx),
      );
    }
    return _buildControlsBody(context);
  }

  Widget _buildControlsBody(BuildContext context) {
    final globalProvider = Provider.of<GlobalProvider>(context, listen: false);
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final isMobile = globalProvider.isMobile;
    final mediaQuery = MediaQuery.of(context);
    final sideBySide = mediaQuery.size.width >= 880;
    final compact = mediaQuery.size.width < 600;
    final logoCacheHeight = (44 * mediaQuery.devicePixelRatio).round().clamp(
      44,
      256,
    );

    final l = AppLocalizations.of(context)!;
    final channelTitle = widget.channel.name.isNotEmpty
        ? widget.channel.name
        : widget.channel.id;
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

    final sourceBadge = _sourceIndexBadgeText();

    final infoRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildLogoAvatar(logoCacheHeight),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      channelTitle,
                      style: TextStyle(
                        color: Colors.white,
                        decoration: TextDecoration.none,
                        fontSize: compact ? 17 : 20,
                        fontWeight: FontWeight.w700,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ),
                  const SizedBox(width: 8),
                  _liveBadge(),
                  _streamInfoChip(),
                  if (sourceBadge != null) ...[
                    const SizedBox(width: 6),
                    _pillChip(sourceBadge),
                  ],
                  if (isIpv6Url(widget.sourceLink)) ...[
                    const SizedBox(width: 6),
                    const Ipv6Badge(),
                  ],
                ],
              ),
              if (curProg != null) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        curProg.title,
                        style: const TextStyle(
                          color: Colors.white,
                          decoration: TextDecoration.none,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${formatTime(curProg.start)}–${formatTime(curProg.stop)}',
                      style: const TextStyle(
                        color: Colors.white70,
                        decoration: TextDecoration.none,
                        fontSize: 12,
                      ),
                    ),
                    if (curRemaining != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        curRemaining,
                        style: const TextStyle(
                          color: Colors.white54,
                          decoration: TextDecoration.none,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
                if (curProgress != null) ...[
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: curProgress,
                      minHeight: 3.5,
                      backgroundColor: Colors.white.withValues(alpha: 0.16),
                      valueColor: AlwaysStoppedAnimation<Color>(
                        AppTokens.brand,
                      ),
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
      XIconButton(
        onPressed: _handlePlayPause,
        autofocus: !hasError,
        type: XIconButtonType.primary,
        icon: _isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
        label: _isPlaying ? l.pause : l.play,
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.refresh_rounded,
        label: l.refresh,
        autofocus: hasError,
        onPressed: () => widget.onRetryInit?.call(),
      ),
      const SizedBox(width: 8),
      XIconButton(
        onPressed: () async {
          await widget.onFavorite();
          if (!mounted) return;
          _updateIsFavorite();
        },
        iconColor: _isFavorite ? Colors.redAccent : Colors.white,
        icon: _isFavorite
            ? Icons.favorite_rounded
            : Icons.favorite_border_rounded,
        label: _isFavorite ? l.favorited : l.favorite,
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.format_list_bulleted_rounded,
        label: l.channelList,
        onPressed: () => widget.showChannelSelect?.call(),
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.swap_horiz_rounded,
        label: l.sourceSwitch,
        onPressed: () => widget.showSourceSwitch?.call(),
      ),
      const SizedBox(width: 8),
      if (widget.onToggleWhisper != null) ...[
        XIconButton(
          icon: (widget.whisperController?.isEnabled ?? false)
              ? Icons.closed_caption_rounded
              : Icons.closed_caption_off_rounded,
          iconColor: (widget.whisperController?.isEnabled ?? false)
              ? AppTokens.brand
              : Colors.white,
          label: (widget.whisperController?.isEnabled ?? false)
              ? l.whisperStop
              : l.whisperStart,
          tooltipMessage: l.whisperTitle,
          onPressed: () => widget.onToggleWhisper?.call(),
        ),
        const SizedBox(width: 8),
      ],
      if (widget.showWhisperSettings != null) ...[
        XIconButton(
          icon: Icons.translate_rounded,
          iconColor: (widget.whisperController?.isEnabled ?? false)
              ? AppTokens.brand
              : Colors.white,
          label:
              '${l.whisperAction} · ${widget.whisperController?.activeLanguageBadge ?? "AUTO"}',
          tooltipMessage: l.whisperLanguage,
          onPressed: () => widget.showWhisperSettings?.call(),
        ),
        const SizedBox(width: 8),
      ],
      if (widget.hasQualityOptions) ...[
        XIconButton(
          icon: Icons.hd_outlined,
          label: l.quality,
          onPressed: () => widget.showQualitySelect?.call(),
        ),
        const SizedBox(width: 8),
      ],
      if (widget.hasAudioTracks) ...[
        XIconButton(
          icon: Icons.audiotrack_rounded,
          label: l.audioTrack,
          onPressed: () => widget.showAudioTrackSelect?.call(),
        ),
        const SizedBox(width: 8),
      ],
      if (widget.onCast != null) ...[
        XIconButton(
          icon: Icons.cast_rounded,
          label: l.actionCast,
          onPressed: () => widget.onCast!(),
        ),
        const SizedBox(width: 8),
      ],
      XIconButton(
        icon: Icons.bedtime_outlined,
        iconColor: sleepTimer.isActive ? AppTokens.brand : Colors.white,
        label: l.actionSleep,
        onPressed: () => widget.showSleepTimer?.call(),
      ),
      const SizedBox(width: 8),
      XIconButton(
        icon: Icons.info_outline_rounded,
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

    final dockMargin = compact
        ? const EdgeInsets.fromLTRB(10, 0, 10, 8)
        : const EdgeInsets.fromLTRB(18, 0, 18, 14);

    final bottomDock = SafeArea(
      top: false,
      child: Container(
        width: double.infinity,
        margin: dockMargin,
        constraints: BoxConstraints(
          minHeight: 92,
          maxWidth: 1240,
          maxHeight: mediaQuery.size.height * 0.65,
        ),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14.0 : 18.0,
          vertical: compact ? 10.0 : 12.0,
        ),
        decoration: BoxDecoration(
          color: const Color(0xEB12151C),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x8A000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: sideBySide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: infoRow),
                  const SizedBox(width: 16),
                  Flexible(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: actionButtons,
                      ),
                    ),
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  infoRow,
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: actionButtons,
                    ),
                  ),
                ],
              ),
      ),
    );

    return Focus(
      skipTraversal: true,
      canRequestFocus: false,
      onKeyEvent: (_, __) {
        widget.onFocusChange?.call();
        return KeyEventResult.ignored;
      },
      child: Listener(
        onPointerDown: (_) => widget.onFocusChange?.call(),
        child: Column(
          children: [
            if (widget.onBack != null) _buildTopBar(l, channelTitle),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: widget.onDismiss,
                child: const SizedBox.expand(),
              ),
            ),
            Align(alignment: Alignment.bottomCenter, child: bottomDock),
          ],
        ),
      ),
    );
  }

  Widget _liveBadge() {
    final active = _isPlaying && !widget.backend.notifier.value.hasError;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: active
            ? AppTokens.brand.withValues(alpha: 0.18)
            : Colors.white.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: active
              ? AppTokens.brand.withValues(alpha: 0.55)
              : Colors.white.withValues(alpha: 0.18),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: active ? AppTokens.brand : Colors.white54,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            'LIVE',
            style: TextStyle(
              color: active ? AppTokens.brand : Colors.white70,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              decoration: TextDecoration.none,
            ),
          ),
        ],
      ),
    );
  }

  Widget _pillChip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          decoration: TextDecoration.none,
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: _pillChip(label),
    );
  }

  String formatTime(DateTime time) {
    return _hhmmFormat.format(time.toLocal());
  }
}
