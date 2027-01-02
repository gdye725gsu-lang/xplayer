import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/services/player/playback_error_classifier.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/toast.dart';

/// Resolves localized situation headline and actionable prompt for [kind].
({String title, String prompt, IconData icon}) resolvePlaybackFailureStrings(
  AppLocalizations l,
  PlaybackFailureKind kind,
) {
  return switch (kind) {
    PlaybackFailureKind.permissionDenied => (
      title: l.errTitlePermissionDenied,
      prompt: l.errPromptPermissionDenied,
      icon: Icons.lock_outline_rounded,
    ),
    PlaybackFailureKind.sourceExpired => (
      title: l.errTitleSourceExpired,
      prompt: l.errPromptSourceExpired,
      icon: Icons.link_off_rounded,
    ),
    PlaybackFailureKind.unsupportedMethod => (
      title: l.errTitleUnsupportedMethod,
      prompt: l.errPromptUnsupportedMethod,
      icon: Icons.block_rounded,
    ),
    PlaybackFailureKind.rateLimited => (
      title: l.errTitleRateLimited,
      prompt: l.errPromptRateLimited,
      icon: Icons.hourglass_top_rounded,
    ),
    PlaybackFailureKind.originServerError => (
      title: l.errTitleOriginServer,
      prompt: l.errPromptOriginServer,
      icon: Icons.cloud_off_rounded,
    ),
    PlaybackFailureKind.timeoutOrReset => (
      title: l.errTitleTimeoutOrReset,
      prompt: l.errPromptTimeoutOrReset,
      icon: Icons.timer_off_outlined,
    ),
    PlaybackFailureKind.general => (
      title: l.loadingFailed,
      prompt: l.errPromptGeneral,
      icon: Icons.wifi_off_rounded,
    ),
  };
}

class PlayerErrorOverlay extends StatelessWidget {
  final String channelTitle;
  final String sourceUrl;
  final PlaybackFailureDiagnosis diagnosis;
  final String engineName;
  final String streamFormat;
  final int retryCount;
  final bool hasMultipleSources;
  final VoidCallback onRefresh;
  final VoidCallback? onShowDetails;
  final VoidCallback? onSwitchSource;
  final VoidCallback onBack;

  const PlayerErrorOverlay({
    super.key,
    required this.channelTitle,
    required this.sourceUrl,
    required this.diagnosis,
    required this.engineName,
    required this.streamFormat,
    required this.retryCount,
    required this.hasMultipleSources,
    required this.onRefresh,
    this.onShowDetails,
    this.onSwitchSource,
    required this.onBack,
  });

  void _openDefaultDetailsDialog(BuildContext context) {
    PlayerErrorDetailsDialog.show(
      context,
      channelTitle: channelTitle,
      sourceUrl: sourceUrl,
      diagnosis: diagnosis,
      engineName: engineName,
      streamFormat: streamFormat,
      retryCount: retryCount,
      onRefresh: onRefresh,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final resolved = resolvePlaybackFailureStrings(l, diagnosis.kind);
    final badge = diagnosis.statusBadge;

    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 460),
        margin: const EdgeInsets.symmetric(horizontal: 24),
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
        decoration: BoxDecoration(
          color: const Color(0xEB12151C),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x80000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: AppTokens.error.withValues(alpha: 0.14),
                shape: BoxShape.circle,
                border: Border.all(
                  color: AppTokens.error.withValues(alpha: 0.35),
                ),
              ),
              alignment: Alignment.center,
              child: Icon(resolved.icon, color: Colors.redAccent, size: 30),
            ),
            const SizedBox(height: 14),
            Text(
              channelTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    resolved.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Color(0xFFFF8A80),
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                if (badge != null && badge.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: AppTokens.error.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: AppTokens.error.withValues(alpha: 0.38),
                      ),
                    ),
                    child: Text(
                      badge,
                      style: const TextStyle(
                        color: Color(0xFFFFB4AB),
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              resolved.prompt,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 13.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: [
                XTextButton(
                  key: const ValueKey('player_error_refresh_btn'),
                  text: l.refresh,
                  autofocus: true,
                  size: XTextButtonSize.flexible,
                  type: XTextButtonType.primary,
                  onPressed: onRefresh,
                ),
                XTextButton(
                  key: const ValueKey('player_error_details_btn'),
                  text: l.errorDetails,
                  size: XTextButtonSize.flexible,
                  onPressed:
                      onShowDetails ?? () => _openDefaultDetailsDialog(context),
                ),
                if (hasMultipleSources && onSwitchSource != null)
                  XTextButton(
                    key: const ValueKey('player_error_switch_source_btn'),
                    text: l.sourceSwitch,
                    size: XTextButtonSize.flexible,
                    onPressed: onSwitchSource,
                  ),
                XTextButton(
                  key: const ValueKey('player_error_back_btn'),
                  text: l.back,
                  size: XTextButtonSize.flexible,
                  onPressed: onBack,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class PlayerErrorDetailsDialog extends StatelessWidget {
  final String channelTitle;
  final String sourceUrl;
  final PlaybackFailureDiagnosis diagnosis;
  final String engineName;
  final String streamFormat;
  final int retryCount;
  final VoidCallback? onRefresh;

  const PlayerErrorDetailsDialog({
    super.key,
    required this.channelTitle,
    required this.sourceUrl,
    required this.diagnosis,
    required this.engineName,
    required this.streamFormat,
    required this.retryCount,
    this.onRefresh,
  });

  static Future<void> show(
    BuildContext context, {
    required String channelTitle,
    required String sourceUrl,
    required PlaybackFailureDiagnosis diagnosis,
    required String engineName,
    required String streamFormat,
    required int retryCount,
    VoidCallback? onRefresh,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => PlayerErrorDetailsDialog(
        channelTitle: channelTitle,
        sourceUrl: sourceUrl,
        diagnosis: diagnosis,
        engineName: engineName,
        streamFormat: streamFormat,
        retryCount: retryCount,
        onRefresh: onRefresh,
      ),
    );
  }

  String _formatClipboardReport(AppLocalizations l) {
    final resolved = resolvePlaybackFailureStrings(l, diagnosis.kind);
    return [
      '${l.infoChannel}: $channelTitle',
      '${l.errDetailCategory}: ${resolved.title}',
      if (diagnosis.httpStatus != null)
        '${l.errDetailHttpStatus}: HTTP ${diagnosis.httpStatus}',
      '${l.errDetailEngine}: ${engineName.isEmpty ? "—" : engineName}',
      '${l.errDetailFormat}: ${streamFormat.isEmpty ? "—" : streamFormat}',
      '${l.infoRetries}: $retryCount',
      '${l.infoSource}: ${sourceUrl.isEmpty ? "—" : sourceUrl}',
      '${l.errDetailRaw}: ${diagnosis.rawError.isEmpty ? "—" : diagnosis.rawError}',
    ].join('\n');
  }

  Widget _detailRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value.isEmpty ? '—' : value,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final resolved = resolvePlaybackFailureStrings(l, diagnosis.kind);

    return AlertDialog(
      backgroundColor: AppTokens.surfacePanel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radiusXl),
        side: const BorderSide(color: AppTokens.borderSubtle),
      ),
      title: Text(
        l.errorDetailsTitle,
        style: const TextStyle(
          color: AppTokens.textPrimary,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTokens.error.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppTokens.error.withValues(alpha: 0.28),
                  ),
                ),
                child: Text(
                  resolved.prompt,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _detailRow(l.infoChannel, channelTitle),
              _detailRow(l.errDetailCategory, resolved.title),
              _detailRow(
                l.errDetailHttpStatus,
                diagnosis.httpStatus != null
                    ? 'HTTP ${diagnosis.httpStatus}'
                    : '—',
              ),
              _detailRow(l.errDetailEngine, engineName),
              _detailRow(l.errDetailFormat, streamFormat),
              _detailRow(l.infoRetries, '$retryCount'),
              _detailRow(l.infoSource, sourceUrl),
              _detailRow(
                l.errDetailRaw,
                diagnosis.rawError.isEmpty
                    ? l.loadingFailed
                    : diagnosis.rawError,
              ),
            ],
          ),
        ),
      ),
      actions: [
        XTextButton(
          text: l.copyErrorDetails,
          size: XTextButtonSize.flexible,
          onPressed: () async {
            await Clipboard.setData(
              ClipboardData(text: _formatClipboardReport(l)),
            );
            try {
              showToast(l.errorDetailsCopied);
            } catch (_) {}
          },
        ),
        if (onRefresh != null)
          XTextButton(
            text: l.refresh,
            size: XTextButtonSize.flexible,
            type: XTextButtonType.primary,
            onPressed: () {
              Navigator.of(context).pop();
              onRefresh!();
            },
          ),
        XTextButton(
          text: l.hintGotIt,
          size: XTextButtonSize.flexible,
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
