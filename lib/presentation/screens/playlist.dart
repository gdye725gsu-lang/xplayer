import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/widgets/bg_wrapper.dart';
import 'package:xplayer/presentation/widgets/playlist_dialog.dart';
import 'package:xplayer/presentation/widgets/playlist_widget.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/shared/components/x_icon_button.dart';
import 'package:xplayer/utils/toast.dart';

class PlaylistListScreen extends StatelessWidget {
  const PlaylistListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final localizations = AppLocalizations.of(context)!;
    return BgWrapper(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          leading: XIconButton(
            icon: Icons.arrow_back_rounded,
            tooltipMessage: localizations.back,
            hoverBgOnly: true,
            onPressed: () {
              Navigator.of(context).pop();
            },
          ),
          title: Text(
            localizations.playlist,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          backgroundColor: Colors.transparent,
          elevation: 0,
          iconTheme: const IconThemeData(color: Colors.white),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: XIconButton(
                tooltipMessage: localizations.addPlaylistTooltip,
                icon: Icons.add_rounded,
                onPressed: () => _showAddDialog(context),
              ),
            ),
          ],
        ),
        body: Consumer<MediaProvider>(
          builder: (context, mediaProvider, _) {
            return PlaylistListWidget(
              playlists: mediaProvider.playlists,
              currentPlaylistId: mediaProvider.currentPlaylistId,
              onSelect: (id) async {
                await mediaProvider.updateCurrentPlaylist(id);
              },
              onDelete: (id) async {
                await mediaProvider.removePlaylist(id);
                showToast(localizations.deleteSuccess);
              },
              onLoadAll: () async {
                await mediaProvider.fetchPlaylists();
              },
              onRefresh: (id, url) async {
                try {
                  await mediaProvider.refreshPlaylistWithM3uById(id, url);
                  showToast(localizations.refreshSuccess);
                } catch (error) {
                  showToast(localizations.refreshFailed(error.toString()));
                }
              },
            );
          },
        ),
      ),
    );
  }

  void _showAddDialog(BuildContext context) {
    final mediaProvider = Provider.of<MediaProvider>(context, listen: false);
    showDialog<void>(
      context: context,
      builder: (_) {
        return PlaylistDialog(
          isNew: true,
          onSuccess: (Playlist playlist) async {
            await mediaProvider.fetchPlaylists();
          },
        );
      },
    );
  }
}
