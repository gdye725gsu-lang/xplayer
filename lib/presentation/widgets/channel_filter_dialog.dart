import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/components/x_dialog_shell.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

/// 分组弹窗(右上角分组图标打开)。
class ChannelGroupDialog extends StatelessWidget {
  const ChannelGroupDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final media = Provider.of<MediaProvider>(context);
    final groups = media.availableGroups;
    final selected = media.selectedGroup;

    return XDialogShell(
      title: l.groups,
      child: SingleChildScrollView(
        child: Wrap(
          spacing: AppDimens.s8,
          runSpacing: AppDimens.s8,
          children: [
            _chip(
              l.allGroups,
              selected == null || selected.isEmpty,
              () => media.setSelectedGroup(null),
            ),
            for (final g in groups)
              _chip(g, selected == g, () => media.setSelectedGroup(g)),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label, bool active, VoidCallback onTap) {
    return XTextButton(
      text: label,
      size: XTextButtonSize.flexible,
      type: active ? XTextButtonType.primary : XTextButtonType.defaultType,
      onPressed: onTap,
    );
  }
}

/// 显示大小弹窗(右上角大小图标打开)。
class ChannelSizeDialog extends StatelessWidget {
  const ChannelSizeDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final media = Provider.of<MediaProvider>(context);
    final level = media.gridSizeLevel; // 0 最大 .. 4 最小

    return XDialogShell(
      title: l.itemSize,
      child: Row(
        children: [
          Text(
            l.itemSize,
            style: const TextStyle(color: AppTokens.textSecondary),
          ),
          const Spacer(),
          XIconButton(
            icon: Icons.zoom_out, // 更小(列更多)
            onPressed: level >= 4
                ? null
                : () => media.setGridSizeLevel(level + 1),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppDimens.s8),
            child: Text(
              '${5 - level} / 5',
              style: const TextStyle(color: AppTokens.textPrimary),
            ),
          ),
          XIconButton(
            icon: Icons.zoom_in, // 更大(列更少)
            onPressed: level <= 0
                ? null
                : () => media.setGridSizeLevel(level - 1),
          ),
        ],
      ),
    );
  }
}

/// 「启动时自动更新」弹窗:分别开关 刷新频道 / 刷新节目单。沿用统一弹窗外壳与设计 token。
class AutoRefreshDialog extends StatelessWidget {
  const AutoRefreshDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return XDialogShell(
      title: l.autoRefreshOnLaunch,
      child: Consumer<MediaProvider>(
        builder: (context, mp, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _row(
              label: l.refreshChannels,
              value: mp.autoRefreshChannels,
              onChanged: (v) => mp.setAutoRefreshChannels(v),
            ),
            const SizedBox(height: AppDimens.s8),
            _row(
              label: l.refreshProgrammes,
              value: mp.autoRefreshProgrammes,
              onChanged: (v) => mp.setAutoRefreshProgrammes(v),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row({
    required String label,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(color: AppTokens.textPrimary),
          ),
        ),
        Switch(
          value: value,
          activeThumbColor: AppTokens.brand,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
