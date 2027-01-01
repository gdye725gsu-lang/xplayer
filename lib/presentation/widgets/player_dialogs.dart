import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/audio_track_selector_widget.dart';
import 'package:xplayer/presentation/widgets/channel_selector_widget.dart';
import 'package:xplayer/presentation/widgets/channel_source_widget.dart';
import 'package:xplayer/presentation/widgets/quality_selector_widget.dart';
import 'package:xplayer/presentation/widgets/whisper_settings_sheet.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/services/sleep_timer.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/hls_probe.dart';

class PlayerDialogs {
  static Widget _buildSheetHeader({
    required BuildContext dialogContext,
    required IconData icon,
    required String title,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
      child: Row(
        children: [
          Icon(icon, size: 18, color: AppTokens.brand),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w700,
                decoration: TextDecoration.none,
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(
              Icons.close_rounded,
              color: Colors.white70,
              size: 20,
            ),
            onPressed: () {
              if (dialogContext.mounted) {
                Navigator.of(dialogContext).pop();
              }
            },
          ),
        ],
      ),
    );
  }

  static void showChannelSelectWidget(
    BuildContext context,
    Channel selectedChannel,
    ValueChanged<Channel> onSelected,
  ) {
    final bool wide = MediaQuery.of(context).size.width >= 720;
    final title = AppLocalizations.of(context)!.channelList;
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Barrier',
      barrierDismissible: true,
      barrierColor: Colors.black38,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, __, ___) {
        final size = MediaQuery.of(dialogContext).size;
        return Align(
          alignment: wide ? Alignment.center : Alignment.centerLeft,
          child: Container(
            width: wide
                ? min(1120.0, size.width * 0.90)
                : min(size.width * 0.90, max(296.0, size.width * 0.84)),
            height: wide ? size.height * 0.88 : size.height,
            decoration: BoxDecoration(
              color: const Color(0xEE12151C),
              borderRadius: wide
                  ? BorderRadius.circular(18)
                  : BorderRadius.zero,
              border: wide
                  ? Border.all(color: Colors.white.withValues(alpha: 0.12))
                  : Border(
                      right: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x80000000),
                  blurRadius: 24,
                  offset: Offset(0, 8),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: SafeArea(
                child: Column(
                  children: [
                    _buildSheetHeader(
                      dialogContext: dialogContext,
                      icon: Icons.format_list_bulleted_rounded,
                      title: title,
                    ),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.10),
                    ),
                    Expanded(
                      child: ChannelSelectorWidget(
                        currentChannel: selectedChannel,
                        onSelected: (channel) {
                          onSelected(channel);
                          if (dialogContext.mounted) {
                            Navigator.of(dialogContext).pop();
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (_, anim, __, child) {
        final curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
        );
        return wide
            ? FadeTransition(opacity: curved, child: child)
            : SlideTransition(
                position: Tween(
                  begin: const Offset(-1.0, 0.0),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              );
      },
    );
  }

  /// 通用右侧深色玻璃浮层容器（切源 / 画质 / 睡眠定时 / 音轨共用）。
  static void _rightSheet(
    BuildContext context, {
    required IconData icon,
    required String title,
    required Widget Function(BuildContext dialogContext) builder,
  }) {
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Barrier',
      barrierDismissible: true,
      barrierColor: Colors.black26,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, __, ___) {
        final size = MediaQuery.of(dialogContext).size;
        final sheetWidth = min(
          size.width * 0.84,
          max(256.0, size.width * 0.30),
        );
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: sheetWidth,
            height: size.height,
            decoration: BoxDecoration(
              color: const Color(0xF012151C),
              border: Border(
                left: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x73000000),
                  blurRadius: 24,
                  offset: Offset(-6, 0),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: SafeArea(
                child: Column(
                  children: [
                    _buildSheetHeader(
                      dialogContext: dialogContext,
                      icon: icon,
                      title: title,
                    ),
                    Divider(
                      height: 1,
                      color: Colors.white.withValues(alpha: 0.10),
                    ),
                    Expanded(child: builder(dialogContext)),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (_, anim, __, child) => SlideTransition(
        position: Tween(
          begin: const Offset(1.0, 0.0),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
        child: child,
      ),
    );
  }

  static void showSourceSwitcher(
    BuildContext context,
    Channel channel,
    String link,
    Future<void> Function(String link) onSourceSwitch,
  ) {
    final l = AppLocalizations.of(context)!;
    _rightSheet(
      context,
      icon: Icons.swap_horiz_rounded,
      title: l.sourceSwitch,
      builder: (dialogContext) => ChannelSourceWidget(
        channel: channel,
        link: link,
        onSourceSwitch: (selectedLink) async {
          await onSourceSwitch(selectedLink);
          if (dialogContext.mounted) {
            Navigator.of(dialogContext).pop();
          }
        },
      ),
    );
  }

  /// 画质(多码率)选择浮层 —— 侧边浮层,与切源一致
  static void showQualitySwitcher(
    BuildContext context,
    List<HlsVariant> variants,
    String? currentUrl,
    Future<void> Function(String? url) onSelect,
  ) {
    final l = AppLocalizations.of(context)!;
    _rightSheet(
      context,
      icon: Icons.hd_outlined,
      title: l.quality,
      builder: (dialogContext) => QualitySelectorWidget(
        variants: variants,
        currentUrl: currentUrl,
        onSelect: (variantUrl) async {
          await onSelect(variantUrl);
          if (dialogContext.mounted) {
            Navigator.of(dialogContext).pop();
          }
        },
      ),
    );
  }

  /// 睡眠定时浮层:关闭 / 15 / 30 / 60 / 90 分钟。null = 关闭。
  static void showSleepTimerSwitcher(
    BuildContext context,
    Future<void> Function(Duration? d) onSelect,
  ) {
    final l = AppLocalizations.of(context)!;
    final options = <(String, Duration?)>[
      (l.sleepOff, null),
      (l.sleepMinutes(15), const Duration(minutes: 15)),
      (l.sleepMinutes(30), const Duration(minutes: 30)),
      (l.sleepMinutes(60), const Duration(minutes: 60)),
      (l.sleepMinutes(90), const Duration(minutes: 90)),
    ];
    _rightSheet(
      context,
      icon: Icons.bedtime_outlined,
      title: l.actionSleep,
      builder: (dialogContext) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: options.map((o) {
              final selected = o.$2 == null
                  ? !sleepTimer.isActive
                  : (sleepTimer.isActive &&
                        sleepTimer.remaining != null &&
                        (sleepTimer.remaining!.inMinutes - o.$2!.inMinutes)
                                .abs() <=
                            1);
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: XTextButton(
                  text: o.$1,
                  size: XTextButtonSize.large,
                  width: 196,
                  autofocus: selected,
                  textStyle: const TextStyle(fontSize: 13),
                  type: selected
                      ? XTextButtonType.primary
                      : XTextButtonType.defaultType,
                  onPressed: () async {
                    await onSelect(o.$2);
                    if (dialogContext.mounted) {
                      Navigator.of(dialogContext).pop();
                    }
                  },
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  /// 音轨选择浮层。
  static void showAudioTrackSwitcher(
    BuildContext context,
    List<AudioTrack> tracks,
    Future<void> Function(String id) onSelect,
  ) {
    final l = AppLocalizations.of(context)!;
    _rightSheet(
      context,
      icon: Icons.audiotrack_rounded,
      title: l.audioTrack,
      builder: (dialogContext) => AudioTrackSelectorWidget(
        tracks: tracks,
        onSelect: (id) async {
          await onSelect(id);
          if (dialogContext.mounted) {
            Navigator.of(dialogContext).pop();
          }
        },
      ),
    );
  }

  /// whisper.cpp 实时语音转字幕与语言切换浮层。
  static void showWhisperSheet(
    BuildContext context, {
    required WhisperController controller,
    required VoidCallback onToggleStartStop,
  }) {
    final l = AppLocalizations.of(context)!;
    _rightSheet(
      context,
      icon: Icons.subtitles_rounded,
      title: l.whisperTitle,
      builder: (_) => WhisperSettingsSheet(
        controller: controller,
        onToggleStartStop: onToggleStartStop,
      ),
    );
  }
}
