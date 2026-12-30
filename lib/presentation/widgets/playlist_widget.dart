import 'package:flutter/material.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/playlist_dialog.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/utils/dialog.dart';
import 'package:xplayer/utils/toast.dart';

import '../../data/models/playlist_model.dart';

class PlaylistListWidget extends StatelessWidget {
  final List<Playlist> playlists;
  final ValueChanged<int> onDelete;
  final void Function(int id, String url) onRefresh;
  final VoidCallback onLoadAll;

  const PlaylistListWidget({
    super.key,
    required this.playlists,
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
    return ListView.builder(
      itemCount: playlists.length,
      itemBuilder: (context, index) {
        final playlist = playlists[index];
        final playlistId = playlist.id;
        return ListTile(
          style: ListTileStyle.drawer,
          title: Text(
            playlist.name,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w500,
            ),
          ),
          subtitle: Text(
            playlist.url,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white.withValues(alpha: 0.68)),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              XIconButton(
                icon: Icons.edit,
                onPressed: () => _showEditDialog(context, playlist),
              ),
              if (playlistId != null) ...[
                const SizedBox(width: 8),
                XIconButton(
                  onPressed: () => onRefresh(playlistId, playlist.url),
                  icon: Icons.refresh,
                ),
                const SizedBox(width: 8),
                XIconButton(
                  icon: Icons.delete,
                  type: XIconButtonType.danger,
                  onPressed: () => DialogUtils.showConfirmDialog(
                    context,
                    () => onDelete(playlistId),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
