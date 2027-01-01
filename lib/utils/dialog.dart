import 'dart:async' show FutureOr;
import 'package:flutter/material.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/shared/components/x_base_button.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

class DialogUtils {
  static ShapeBorder _glassDialogShape() => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(AppDimens.radiusXl),
    side: const BorderSide(color: AppTokens.borderSubtle),
  );

  static Future<void> showConfirmDialog(
    BuildContext context,
    FutureOr<void> Function() onConfirm,
  ) async {
    return showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        final l10n = AppLocalizations.of(dialogContext)!;
        return AlertDialog(
          backgroundColor: AppTokens.surfacePanel,
          surfaceTintColor: Colors.transparent,
          shape: _glassDialogShape(),
          title: Text(
            l10n.confirmDelete,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          content: Text(
            l10n.areYouSureToDelete,
            style: const TextStyle(color: AppTokens.textSecondary),
          ),
          actions: <Widget>[
            XTextButton(
              text: l10n.cancel,
              width: 120,
              onPressed: () => Navigator.of(dialogContext).pop(),
            ),
            XTextButton(
              text: l10n.confirm,
              width: 120,
              type: XTextButtonType.danger,
              onPressed: () async {
                await onConfirm();
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
              },
            ),
          ],
        );
      },
    );
  }

  /// 显示带有自定义内容的对话框
  static Future<T?> showCustomDialog<T extends Object?>(
    BuildContext context, {
    String? title,
    Widget? content,
    Widget Function(BuildContext dialogContext)? contentBuilder,
    String? confirmButtonText = '确定',
    VoidCallback? onConfirmPressed,
    String? cancelButtonText = '取消',
    VoidCallback? onCancelPressed,
    bool barrierDismissible = true,
  }) async {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      barrierColor: Colors.black54,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: AppTokens.surfacePanel,
          surfaceTintColor: Colors.transparent,
          shape: _glassDialogShape(),
          title: title != null
              ? Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                )
              : null,
          content: contentBuilder != null
              ? contentBuilder(dialogContext)
              : content,
          actions: <Widget>[
            if (cancelButtonText != null)
              XTextButton(
                onPressed: () {
                  onCancelPressed?.call();
                  Navigator.of(dialogContext).pop();
                },
                text: cancelButtonText,
              ),
            if (confirmButtonText != null)
              XTextButton(
                type: XTextButtonType.primary,
                onPressed: () {
                  onConfirmPressed?.call();
                  Navigator.of(dialogContext).pop();
                },
                text: confirmButtonText,
              ),
          ],
        );
      },
    );
  }

  /// 展示选项的弹窗
  static Future<Map<String, dynamic>?> showOptionsDialog(
    BuildContext context, {
    required List<Map<String, dynamic>> options,
    required ValueChanged<Map<String, dynamic>> onOptionSelected,
    String? currentId,
    String? title = '请选择',
  }) async {
    await showCustomDialog<Map<String, dynamic>>(
      context,
      title: title,
      contentBuilder: (dialogContext) => SizedBox(
        width: 360,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(dialogContext).size.height * 0.6,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: options.map((option) {
                final isSelected = option['value'] == currentId;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: XBaseButton(
                    autofocus: isSelected,
                    onPressed: () {
                      if (option['value'] != null && !isSelected) {
                        onOptionSelected(option);
                      }
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                    },
                    child: (isFocused) => AnimatedContainer(
                      duration: AppDurations.fast,
                      decoration: BoxDecoration(
                        color: isFocused || isSelected
                            ? AppTokens.brand.withValues(alpha: 0.18)
                            : Colors.white.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(AppDimens.radius),
                        border: Border.all(
                          color: isFocused || isSelected
                              ? AppTokens.brand.withValues(alpha: 0.75)
                              : AppTokens.borderSubtle,
                        ),
                      ),
                      child: ListTile(
                        dense: true,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(AppDimens.radius),
                        ),
                        title: Text(
                          option['label']?.toString() ??
                              AppLocalizations.of(dialogContext)!.unknownOption,
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        trailing: isSelected
                            ? Icon(
                                Icons.check_circle_rounded,
                                color: AppTokens.brand,
                                size: 20,
                              )
                            : null,
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
      cancelButtonText: null,
      confirmButtonText: null,
    );
    return null;
  }

  /// 展示带有自定义子部件和操作的弹窗
  static Future<void> showActionsDialog(
    BuildContext context, {
    required List<Widget> Function(BuildContext dialogContext) builder,
    String? title = '请选择',
  }) async {
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: AppTokens.surfacePanel,
          surfaceTintColor: Colors.transparent,
          shape: _glassDialogShape(),
          title: title != null
              ? Text(
                  title,
                  style: const TextStyle(
                    color: AppTokens.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                )
              : null,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: builder(dialogContext),
          ),
          actions: const [],
        );
      },
    );
  }
}
