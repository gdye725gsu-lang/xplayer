import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'package:xplayer/utils/dialog.dart';
import 'package:xplayer/utils/toast.dart';

class ChannelActions {
  static Future<void> handleMoreAction(
    BuildContext context,
    Channel channel,
  ) async {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    final l10n = AppLocalizations.of(context)!;
    final isFavorited = mediaProvider.isFavoriteId(channel.id);

    await DialogUtils.showActionsDialog(
      context,
      title: null,
      builder: (dialogContext) => [
        XTextButton(
          text: isFavorited ? l10n.unfavorite : l10n.favorite,
          width: 150,
          autofocus: true,
          onPressed: () async {
            await toggleFavorite(mediaProvider, channel, l10n);
            if (dialogContext.mounted) {
              Navigator.of(dialogContext).pop();
            }
          },
        ),
      ],
    );
  }

  static Future<void> toggleFavorite(
    MediaProvider mediaProvider,
    Channel channel,
    AppLocalizations l10n,
  ) async {
    try {
      if (await mediaProvider.isFavorite(channel)) {
        await mediaProvider.removeFavorite(channel);
        showToast(l10n.removedFromFavorites);
      } else {
        await mediaProvider.addFavorite(channel);
        showToast(l10n.addedToFavorites);
      }
    } catch (e) {
      showToast(l10n.operationFailed(e.toString()));
    }
  }
}
