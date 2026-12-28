import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/data/repositories/playlist_repository.dart';
import 'package:xplayer/data/repositories/favorites_repository.dart';
import 'package:xplayer/providers/locale_provider.dart';
import 'package:xplayer/providers/media_provider.dart';
import 'package:xplayer/services/sync/config_bundle.dart';
import 'package:xplayer/services/sync/config_export_service.dart';
import 'package:xplayer/services/sync/sync_selection.dart';
import 'package:xplayer/services/update/update_proxy.dart';
import 'package:xplayer/shared/theme/theme_settings.dart';
import 'package:xplayer/utils/player_settings.dart';

class ImportResult {
  final int playlistsAdded, playlistsSkipped, favoritesAdded, favoritesSkipped;
  final bool proxyApplied;
  final int settingsApplied;
  final int followedAdded;

  const ImportResult(
    this.playlistsAdded,
    this.playlistsSkipped,
    this.favoritesAdded,
    this.favoritesSkipped,
    this.proxyApplied,
    this.settingsApplied, [
    this.followedAdded = 0,
  ]);
}

/// 热重载导入后的本机内存状态(供局域网同步与 iCloud 同步共用)。
Future<void> reloadImportedAppState({
  MediaProvider? mediaProvider,
  LocaleProvider? localeProvider,
}) async {
  if (mediaProvider != null) {
    await mediaProvider.fetchPlaylists();
    await mediaProvider.fetchFavoriteChannels();
    await mediaProvider.loadGridSizeLevel();
    await mediaProvider.loadAutoRefreshOnLaunch();
    if (mediaProvider.currentPlaylistId == -1 &&
        mediaProvider.playlists.isNotEmpty) {
      await mediaProvider.updateCurrentPlaylist(
        mediaProvider.playlists.first.id!,
      );
    }
  }
  if (localeProvider != null) {
    await localeProvider.loadLocale();
  }
  await loadRenderMode();
  await loadNativeEngineMode();
  await loadRecentModuleSetting();
  await loadFavoritesRowSetting();
  await loadMiniPlayerSetting();
  await loadThemeColor();
}

/// 把(按勾选过滤的)ConfigBundle 应用到本机。播放列表/收藏/追踪词合并去重;代理/设置覆盖。
class ConfigImportService {
  Future<ImportResult> import(ConfigBundle b, SyncSelection sel) async {
    final repo = PlaylistRepository();
    final favRepo = FavoritesRepository();
    final prefs = await SharedPreferences.getInstance();

    // 播放列表(跳过本机文件路径与已存在 url;单次事务批量写入并携带 epgUrl)
    final picked = selectedPlaylists(b, sel);
    final existingUrls = (await repo.getAllPlaylists())
        .map((p) => p.url)
        .toSet();
    final toAdd = playlistsToAdd(picked, existingUrls: existingUrls);
    await repo.insertPlaylistsBatch([
      for (final p in toAdd)
        Playlist(
          name: p.name,
          url: p.url,
          epgUrl: (p.epgUrl != null && p.epgUrl!.isNotEmpty) ? p.epgUrl : null,
        ),
    ]);
    final plAdded = toAdd.length;
    final plSkipped = picked.length - toAdd.length;

    // 代理(覆盖)
    bool proxyApplied = false;
    if (sel.proxy && b.proxy != null) {
      await UpdateProxy.set(b.proxy!.hostPort);
      await UpdateProxy.setUseForUpdate(b.proxy!.useForUpdate);
      await UpdateProxy.setUseForSource(b.proxy!.useForSource);
      proxyApplied = true;
    }

    // 收藏(同 id 跳过;单次事务批量写入)
    final pickedFavs = b.favorites
        .where((f) => sel.favoriteIds.contains(f['id']))
        .toList();
    final existingFavIds = (await favRepo.getAllFavorites())
        .map((c) => c.id)
        .toSet();
    final favToAdd = favoritesToAdd(pickedFavs, existingIds: existingFavIds);
    final favChannels = <Channel>[];
    for (final f in favToAdd) {
      final rawSources = jsonDecode(f['source'] as String? ?? '[]');
      final sources = (rawSources is List)
          ? rawSources
              .whereType<Map>()
              .map((e) => Source.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const <Source>[];
      favChannels.add(
        Channel(
          id: f['id'] as String,
          name: f['name'] as String? ?? '',
          logo: f['logo'] as String?,
          source: sources,
        ),
      );
    }
    await favRepo.addFavoritesBatch(favChannels);
    final favAdded = favToAdd.length;
    final favSkipped = pickedFavs.length - favToAdd.length;

    // 节目追踪关键词(忽略大小写合并)
    final pickedFollowed = b.followedTitles
        .where((t) => sel.followedTitles.contains(t))
        .toList();
    final existingFollowed =
        prefs.getStringList(ConfigExportService.followedTitlesPrefKey) ??
        const <String>[];
    final followedToAdd = followedTitlesToAdd(
      pickedFollowed,
      existing: existingFollowed,
    );
    if (followedToAdd.isNotEmpty) {
      await prefs.setStringList(ConfigExportService.followedTitlesPrefKey, [
        ...existingFollowed,
        ...followedToAdd,
      ]);
    }

    // 设置(逐键覆盖,仅勾选)
    int settingsApplied = 0;
    for (final k in sel.settingKeys) {
      if (!b.settings.containsKey(k)) continue;
      final v = b.settings[k];
      if (v is bool) {
        await prefs.setBool(k, v);
      } else if (v is int) {
        await prefs.setInt(k, v);
      } else if (v is String) {
        await prefs.setString(k, v);
      } else {
        continue;
      }
      settingsApplied++;
    }

    return ImportResult(
      plAdded,
      plSkipped,
      favAdded,
      favSkipped,
      proxyApplied,
      settingsApplied,
      followedToAdd.length,
    );
  }
}
