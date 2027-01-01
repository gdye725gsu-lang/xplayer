import 'package:flutter/material.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/playlist_dialog.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';
import 'package:xplayer/utils/dialog.dart';
import 'package:xplayer/utils/toast.dart';

import '../../data/models/playlist_model.dart';

class PlaylistListWidget extends StatelessWidget {
  final List<Playlist> playlists;
  final int? currentPlaylistId;
  final ValueChanged<int>? onSelect;
  final ValueChanged<int> onDelete;
  final void Function(int id, String url) onRefresh;
  final VoidCallback onLoadAll;

  const PlaylistListWidget({
    super.key,
    required this.playlists,
    this.currentPlaylistId,
    this.onSelect,
    required this.onDelete,
    required this.onRefresh,
    required this.onLoadAll,
  });

  void _showEditDialog(BuildContext context, Playlist playlist) {
    final updateSuccessMsg = AppLocalizations.of(context)!.updateSuccess;
    showDialog<void>(
      context: context,
      builder: (_) {
        return PlaylistDialog(
          isNew: false,
          initialPlaylist: playlist,
          onSuccess: (Playlist updated) {
            showToast(updateSuccessMsg);
            onLoadAll();
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (playlists.isEmpty) {
      return Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          decoration: BoxDecoration(
            color: AppTokens.surfaceGlass,
            borderRadius: BorderRadius.circular(AppDimens.radiusXl),
            border: Border.all(color: AppTokens.borderSubtle),
          ),
          child: Text(
            AppLocalizations.of(context)!.emptyStateTitle,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
      itemCount: playlists.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final playlist = playlists[index];
        final playlistId = playlist.id;
        final isActive = playlistId != null && currentPlaylistId == playlistId;

        return Container(
          decoration: BoxDecoration(
            color: AppTokens.surfaceGlass,
            borderRadius: BorderRadius.circular(AppDimens.radiusLg),
            border: Border.all(
              color: isActive
                  ? AppTokens.brand.withValues(alpha: 0.65)
                  : AppTokens.borderSubtle,
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 12,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 6,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppDimens.radiusLg),
            ),
            onTap: playlistId != null && onSelect != null
                ? () => onSelect!(playlistId)
                : null,
            leading: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: isActive
                    ? AppTokens.brand.withValues(alpha: 0.18)
                    : Colors.white.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: isActive
                      ? AppTokens.brand.withValues(alpha: 0.45)
                      : AppTokens.borderSubtle,
                ),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.playlist_play_rounded,
                color: isActive ? AppTokens.brand : Colors.white70,
                size: 22,
              ),
            ),
            title: Text(
              playlist.name,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                playlist.url,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 12.5),
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                XIconButton(
                  icon: Icons.edit_rounded,
                  onPressed: () => _showEditDialog(context, playlist),
                ),
                if (playlistId != null) ...[
                  const SizedBox(width: 8),
                  XIconButton(
                    onPressed: () => onRefresh(playlistId, playlist.url),
                    icon: Icons.refresh_rounded,
                  ),
                  const SizedBox(width: 8),
                  XIconButton(
                    icon: Icons.delete_outline_rounded,
                    type: XIconButtonType.danger,
                    onPressed: () => DialogUtils.showConfirmDialog(
                      context,
                      () => onDelete(playlistId),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
