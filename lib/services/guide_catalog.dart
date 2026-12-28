import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/data/models/programme_model.dart';
import 'package:xplayer/data/repositories/playlist_repository.dart';
import 'package:xplayer/extensions/m3u.dart';

class GuideChannel {
  GuideChannel(this.channel, this.playlistName)
      : _nameLower = channel.name.toLowerCase(),
        _idLower = channel.id.toLowerCase();
  final Channel channel;
  final String playlistName;
  final String _nameLower;
  final String _idLower;
}

class GuideCatalog {
  GuideCatalog(this.channels, {this.partial = false}) {
    for (final entry in channels) {
      byId.putIfAbsent(entry._idLower, () => entry);
    }
  }
  final List<GuideChannel> channels;
  final bool partial;
  final Map<String, GuideChannel> byId = {};

  static Future<GuideCatalog> load(
    List<Playlist> playlists, {
    bool refresh = false,
  }) async {
    final repo = PlaylistRepository();
    final channels = <GuideChannel>[];
    var partial = false;
    for (final playlist in playlists) {
      final id = playlist.id;
      if (id == null || id < 0) continue;
      try {
        final cached = await repo.getPlaylistChannels(id);
        var list = await parseChannelsAsync(cached ?? '');
        if (refresh || list.isEmpty) {
          try {
            list = (await repo.updatePlaylistWithM3uById(
              id,
              playlist.url,
            )).toChannels();
          } catch (_) {
            partial = true;
          }
        }
        channels.addAll(
          list
              .where((c) => c.source.isNotEmpty)
              .map((c) => GuideChannel(c, playlist.name)),
        );
      } catch (_) {
        partial = true;
      }
    }
    return GuideCatalog(channels, partial: partial);
  }

  List<GuideChannel> findChannels(String query) {
    final term = query.trim().toLowerCase();
    if (term.isEmpty) return channels;
    return channels.where((e) => e._nameLower.contains(term)).toList();
  }

  List<Programme> findShows(
    List<Programme> programmes,
    Iterable<String> keywords,
    DateTime now,
  ) {
    final terms = keywords
        .map((k) => k.trim().toLowerCase())
        .where((k) => k.isNotEmpty)
        .toList();
    final matches = <Programme>[];
    for (final p in programmes) {
      if (!p.stop.isAfter(now)) continue;
      if (!byId.containsKey(p.channel.toLowerCase())) continue;
      if (terms.isNotEmpty) {
        final titleLower = p.title.toLowerCase();
        if (!terms.any(titleLower.contains)) continue;
      }
      matches.add(p);
    }
    matches.sort((a, b) => a.start.compareTo(b.start));
    return matches;
  }
}
