import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/audio_track_selector_widget.dart';
import 'package:xplayer/presentation/widgets/channel_selector_widget.dart';
import 'package:xplayer/presentation/widgets/channel_source_widget.dart';
import 'package:xplayer/presentation/widgets/quality_selector_widget.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/services/sleep_timer.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/utils/hls_probe.dart';

class PlayerDialogs {
  static void showChannelSelectWidget(
    BuildContext context,
    Channel selectedChannel,
    ValueChanged<Channel> onSelected,
  ) {
    final bool wide = MediaQuery.of(context).size.width >= 720;
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Barrier',
      barrierDismissible: true,
      barrierColor: Colors.black.withOpacity(0.25),
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, __, ___) {
        final size = MediaQuery.of(dialogContext).size;
        return Align(
          alignment: wide ? Alignment.center : Alignment.centerLeft,
          child: Container(
            width: wide ? size.width * 0.9 : max(280, size.width * 0.85),
            height: size.height,
            color: const Color.fromRGBO(0, 0, 0, 0.55),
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
        );
      },
      transitionBuilder: (_, anim, __, child) {
        return SlideTransition(
          position:
              Tween(begin: const Offset(-1.0, 0.0), end: const Offset(0.0, 0.0))
                  .animate(anim),
          child: child,
        );
      },
    );
  }

  static void showSourceSwitcher(
    BuildContext context,
    Channel channel,
    String link,
    Future<void> Function(String link) onSourceSwitch,
  ) {
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Barrier',
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, __, ___) {
        final size = MediaQuery.of(dialogContext).size;
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: max(200, size.width * 0.3),
            height: size.height,
            decoration: const BoxDecoration(
              color: Color.fromRGBO(48, 48, 48, 0.86),
            ),
            child: SafeArea(
              child: ChannelSourceWidget(
                channel: channel,
                link: link,
                onSourceSwitch: (selectedLink) async {
                  await onSourceSwitch(selectedLink);
                  if (dialogContext.mounted) {
                    Navigator.of(dialogContext).pop();
                  }
                },
              ),
            ),
          ),
        );
      },
      transitionBuilder: (_, anim, __, child) {
        return SlideTransition(
          position:
              Tween(begin: const Offset(1.0, 0.0), end: const Offset(0.0, 0.0))
                  .animate(anim),
          child: child,
        );
      },
    );
  }

  /// 画质(多码率)选择浮层 —— 侧边浮层,与切源一致
  static void showQualitySwitcher(
    BuildContext context,
    List<HlsVariant> variants,
    String? currentUrl,
    Future<void> Function(String? url) onSelect,
  ) {
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Barrier',
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, __, ___) {
        final size = MediaQuery.of(dialogContext).size;
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: max(220, size.width * 0.3),
            height: size.height,
            decoration: const BoxDecoration(
              color: Color.fromRGBO(48, 48, 48, 0.86),
            ),
            child: QualitySelectorWidget(
              variants: variants,
              currentUrl: currentUrl,
              onSelect: (variantUrl) async {
                await onSelect(variantUrl);
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
              },
            ),
          ),
        );
      },
      transitionBuilder: (_, anim, __, child) {
        return SlideTransition(
          position:
              Tween(begin: const Offset(1.0, 0.0), end: const Offset(0.0, 0.0))
                  .animate(anim),
          child: child,
        );
      },
    );
  }

  /// 通用右侧浮层容器(睡眠/音轨复用)。
  static void _rightSheet(
    BuildContext context,
    Widget Function(BuildContext dialogContext) builder,
  ) {
    showGeneralDialog<void>(
      context: context,
      barrierLabel: 'Barrier',
      barrierDismissible: true,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 200),
      pageBuilder: (dialogContext, __, ___) {
        final size = MediaQuery.of(dialogContext).size;
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: max(220, size.width * 0.3),
            height: size.height,
            decoration: const BoxDecoration(
              color: Color.fromRGBO(48, 48, 48, 0.86),
            ),
            child: builder(dialogContext),
          ),
        );
      },
      transitionBuilder: (_, anim, __, child) => SlideTransition(
        position:
            Tween(begin: const Offset(1.0, 0.0), end: const Offset(0.0, 0.0))
                .animate(anim),
        child: child,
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
      (dialogContext) => Center(
        child: SingleChildScrollView(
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
                padding: const EdgeInsets.only(bottom: 8),
                child: XTextButton(
                  text: o.$1,
                  size: XTextButtonSize.large,
                  width: 180,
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
    _rightSheet(
      context,
      (dialogContext) => AudioTrackSelectorWidget(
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
}
