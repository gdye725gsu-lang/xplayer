import 'package:flutter/material.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/services/whisper/whisper_controller.dart';
import 'package:xplayer/shared/components/dpad_escapable.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

/// Player side-sheet panel for `ggml-org/whisper.cpp` voice-to-text:
/// prominent Start/Stop button, instant language switching, translate-to-English
/// toggle, and GGML model management.
class WhisperSettingsSheet extends StatefulWidget {
  final WhisperController controller;
  final VoidCallback onToggleStartStop;

  const WhisperSettingsSheet({
    super.key,
    required this.controller,
    required this.onToggleStartStop,
  });

  @override
  State<WhisperSettingsSheet> createState() => _WhisperSettingsSheetState();
}

class _WhisperSettingsSheetState extends State<WhisperSettingsSheet> {
  late final TextEditingController _serverController;
  bool _showServerInput = false;

  @override
  void initState() {
    super.initState();
    _serverController = TextEditingController(
      text: widget.controller.serverUrl,
    );
    _showServerInput = widget.controller.serverUrl.isNotEmpty;
  }

  @override
  void dispose() {
    _serverController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final active = c.isEnabled;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildStartStopCard(l, c, active),
              if (c.isDownloadingModel) ...[
                const SizedBox(height: 12),
                _buildDownloadProgressCard(l, c),
              ] else if (c.hasError && active) ...[
                const SizedBox(height: 10),
                _buildErrorBanner(l),
              ],
              const SizedBox(height: 18),
              _sectionLabel(l.whisperLanguage),
              const SizedBox(height: 8),
              _buildLanguageGrid(l, c),
              if (c.language != 'en') ...[
                const SizedBox(height: 12),
                _buildTranslateSwitch(l, c),
              ],
              const SizedBox(height: 18),
              _sectionLabel(l.whisperModel),
              const SizedBox(height: 8),
              _buildModelTile(
                controller: c,
                id: 'tiny',
                label: l.whisperModelTiny,
              ),
              const SizedBox(height: 8),
              _buildModelTile(
                controller: c,
                id: 'base',
                label: l.whisperModelBase,
              ),
              if (!c.isModelDownloaded && !c.isDownloadingModel) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: () => c.downloadSelectedModel(),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                      color: AppTokens.brand.withValues(alpha: 0.55),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 11),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: Icon(
                    Icons.download_rounded,
                    size: 18,
                    color: AppTokens.brand,
                  ),
                  label: Text(
                    l.whisperDownloadModel,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () =>
                    setState(() => _showServerInput = !_showServerInput),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 6,
                    horizontal: 4,
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.dns_outlined,
                        size: 15,
                        color: Colors.white54,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l.whisperServerOptional,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Icon(
                        _showServerInput
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 18,
                        color: Colors.white54,
                      ),
                    ],
                  ),
                ),
              ),
              if (_showServerInput) ...[
                const SizedBox(height: 6),
                DpadEscapable(
                  child: TextField(
                    controller: _serverController,
                    style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    onChanged: (v) => c.setServerUrl(v),
                    decoration: InputDecoration(
                      hintText: 'http://127.0.0.1:8080/inference',
                      hintStyle: const TextStyle(
                        color: Colors.white38,
                        fontSize: 12,
                      ),
                      isDense: true,
                      filled: true,
                      fillColor: Colors.white.withValues(alpha: 0.06),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: AppTokens.brand),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _sectionLabel(String text) {
    return Text(
      text,
      style: const TextStyle(
        color: Colors.white70,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.3,
      ),
    );
  }

  Widget _buildStartStopCard(
    AppLocalizations l,
    WhisperController c,
    bool active,
  ) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        autofocus: true,
        borderRadius: BorderRadius.circular(16),
        onTap: widget.onToggleStartStop,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            gradient: active
                ? LinearGradient(
                    colors: [
                      AppTokens.brand,
                      AppTokens.brand.withValues(alpha: 0.78),
                    ],
                  )
                : null,
            color: active ? null : Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: active
                  ? Colors.white.withValues(alpha: 0.28)
                  : AppTokens.brand.withValues(alpha: 0.45),
              width: 1.2,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: active
                      ? Colors.black.withValues(alpha: 0.20)
                      : AppTokens.brand.withValues(alpha: 0.18),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(
                  active ? Icons.stop_rounded : Icons.play_arrow_rounded,
                  color: active ? Colors.white : AppTokens.brand,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      active ? l.whisperStop : l.whisperStart,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      active
                          ? '${l.whisperListening} · ${c.activeLanguageBadge}'
                          : 'ggml-org/whisper.cpp · ${c.activeLanguageBadge}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? Colors.white : Colors.white60,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  active ? 'ON' : 'OFF',
                  style: TextStyle(
                    color: active ? Colors.white : Colors.white60,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDownloadProgressCard(AppLocalizations l, WhisperController c) {
    final pct = (c.downloadProgress * 100).round();
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppTokens.brand,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l.whisperDownloading,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
              Text(
                '$pct%',
                style: TextStyle(
                  color: AppTokens.brand,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: c.downloadProgress > 0 ? c.downloadProgress : null,
              minHeight: 4,
              backgroundColor: Colors.white.withValues(alpha: 0.12),
              valueColor: AlwaysStoppedAnimation<Color>(AppTokens.brand),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(AppLocalizations l) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: AppTokens.error.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTokens.error.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: Colors.redAccent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l.whisperError,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLanguageGrid(AppLocalizations l, WhisperController c) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: WhisperController.supportedLanguages.map((opt) {
        final selected = c.language == opt.code;
        final label = opt.code == 'auto' ? l.whisperLangAuto : opt.nativeLabel;
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: () => c.setLanguage(opt.code),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: selected
                    ? AppTokens.brand.withValues(alpha: 0.22)
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: selected
                      ? AppTokens.brand
                      : Colors.white.withValues(alpha: 0.12),
                  width: selected ? 1.4 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    opt.badge,
                    style: TextStyle(
                      color: selected ? AppTokens.brand : Colors.white54,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildTranslateSwitch(AppLocalizations l, WhisperController c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        children: [
          Icon(Icons.translate_rounded, size: 17, color: AppTokens.brand),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l.whisperTranslateToEn,
              style: const TextStyle(color: Colors.white, fontSize: 13),
            ),
          ),
          Switch(
            value: c.translateToEnglish,
            activeThumbColor: AppTokens.brand,
            onChanged: (v) => c.setTranslateToEnglish(v),
          ),
        ],
      ),
    );
  }

  Widget _buildModelTile({
    required WhisperController controller,
    required String id,
    required String label,
  }) {
    final selected = controller.modelId == id;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => controller.setModelId(id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? AppTokens.brand.withValues(alpha: 0.16)
                : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? AppTokens.brand.withValues(alpha: 0.85)
                  : Colors.white.withValues(alpha: 0.10),
            ),
          ),
          child: Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                size: 18,
                color: selected ? AppTokens.brand : Colors.white54,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: selected ? Colors.white : Colors.white70,
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              if (selected && controller.isModelDownloaded)
                Icon(
                  Icons.check_circle_rounded,
                  size: 16,
                  color: AppTokens.brand,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
