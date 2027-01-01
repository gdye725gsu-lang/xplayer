import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/channel_test_result.dart';
import 'package:xplayer/data/models/iptv_presets.dart';
import 'package:xplayer/data/models/playlist_model.dart';
import 'package:xplayer/data/models/programme_model.dart';
import 'package:xplayer/data/repositories/favorites_repository.dart';
import 'package:xplayer/data/repositories/playlist_repository.dart';
import 'package:xplayer/data/repositories/recent_repository.dart';
import 'package:xplayer/extensions/m3u.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/services/channel_test_service.dart';
import 'package:xplayer/shared/build_flags.dart';
import 'package:xplayer/utils/channel_filter.dart';
import 'package:xplayer/utils/playlist_util.dart';
import 'package:xplayer/utils/recent_util.dart';
import 'package:xplayer/utils/toast.dart';

class MediaProvider with ChangeNotifier {
  final PlaylistRepository _playlistRepository = PlaylistRepository();
  final FavoritesRepository _favoritesRepository = FavoritesRepository();
  final RecentRepository _recentRepository = RecentRepository();
  final ChannelTestService _testService = ChannelTestService();

  /// 仅在可同步配置(播放列表、收藏)变更时递增,供 iCloud 自动同步监听,
  /// 避免频道测速/搜索/节目单刷新触发无意义的全量导出。
  final ValueNotifier<int> configRevision = ValueNotifier<int>(0);

  List<Playlist> _playlists = [];
  int _currentPlaylistId = -1;
  List<Channel> _channels = [];
  List<Channel> _favoriteChannels = [];
  List<Channel> _recentChannels = [];
  List<Programme> _programmes = [];

  // 频道筛选状态(分组 + 搜索)
  String _searchQuery = '';
  String? _selectedGroup;

  // 首页频道项显示大小档位(0 最大 .. 4 最小,2=默认)
  int _gridSizeLevel = 2;

  // 每个频道用户手动选择并记住的源链接(channelId -> link;持久化)
  Map<String, String> _preferredSources = {};

  // 测速后是否隐藏「无法播放」的频道(可恢复,持久化)
  bool _hideUnplayable = false;

  // 启动时是否自动联网更新(后台静默,不阻塞进入;持久化,默认开)。
  // 频道 / 节目单 各自独立开关。
  bool _autoRefreshChannels = true;
  bool _autoRefreshProgrammes = true;

  // 频道测试相关
  final Map<String, ChannelTestResult> _channelTestResults = {};
  bool _isTesting = false;
  int _testProgress = 0;
  int _testTotal = 0;
  int _testResultsVersion = 0;
  Timer? _testNotifyTimer;
  DateTime _lastTestNotify = DateTime.fromMillisecondsSinceEpoch(0);

  // 初始化加载状态
  bool _isInitializing = true;
  int _channelsLoadToken = 0;
  bool _disposed = false;

  AppLocalizations? _localizations;

  // ---- 播放列表频道内存 LRU 缓存（最多保留最近 4 个播放列表，实现 0ms 秒切） ----
  static const int _kMaxInMemoryPlaylistCache = 4;
  final Map<int, List<Channel>> _playlistChannelsCache = <int, List<Channel>>{};

  List<Channel>? _getPlaylistChannelsCache(int playlistId) {
    final cached = _playlistChannelsCache.remove(playlistId);
    if (cached != null) {
      _playlistChannelsCache[playlistId] = cached;
    }
    return cached;
  }

  void _putPlaylistChannelsCache(int playlistId, List<Channel> list) {
    _playlistChannelsCache.remove(playlistId);
    while (_playlistChannelsCache.length >= _kMaxInMemoryPlaylistCache) {
      _playlistChannelsCache.remove(_playlistChannelsCache.keys.first);
    }
    _playlistChannelsCache[playlistId] = list;
  }

  // ---- 派生缓存 ----
  List<Channel>? _mergedChannelsSource;
  List<Channel>? _mergedChannelsCache;

  List<Channel>? _groupsSource;
  List<String>? _availableGroupsCache;

  List<Channel>? _filteredSource;
  String? _filteredQuery;
  String? _filteredGroup;
  bool? _filteredHideUnplayable;
  int _filteredTestVersion = -1;
  List<Channel>? _filteredChannelsCache;

  Set<String>? _favoriteIdSetCache;
  List<Channel>? _currentPlaylistFavSource;
  List<Channel>? _currentPlaylistFavoritesCache;

  List<Programme>? _programmesIndexSource;
  Map<String, List<Programme>>? _programmesByChannelCache;

  void _bumpConfigRevision() {
    if (!_disposed) {
      configRevision.value++;
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  List<Playlist> get playlists => _playlists;
  int get currentPlaylistId => _currentPlaylistId;

  Playlist get currentPlaylist {
    for (final p in _playlists) {
      if (p.id == _currentPlaylistId) return p;
    }
    return Playlist(
      name: _localizations?.favorites ?? 'Favorites',
      url: '',
      id: -1,
    );
  }

  List<Channel> get channels {
    if (identical(_channels, _mergedChannelsSource) &&
        _mergedChannelsCache != null) {
      return _mergedChannelsCache!;
    }
    final merged = _mergeChannels(_channels);
    _mergedChannelsSource = _channels;
    _mergedChannelsCache = merged;
    return merged;
  }

  /// 当前搜索关键字与选中分组。
  String get searchQuery => _searchQuery;
  String? get selectedGroup => _selectedGroup;

  /// 应用「搜索 + 分组」过滤后的频道(供网格展示)。
  /// 若已测速:可选隐藏「无法播放」的频道,并把「可播放」排到前面。
  List<Channel> get filteredChannels {
    final current = channels;
    if (identical(current, _filteredSource) &&
        _filteredQuery == _searchQuery &&
        _filteredGroup == _selectedGroup &&
        _filteredHideUnplayable == _hideUnplayable &&
        _filteredTestVersion == _testResultsVersion &&
        _filteredChannelsCache != null) {
      return _filteredChannelsCache!;
    }

    var list = filterChannels(
      current,
      query: _searchQuery,
      group: _selectedGroup,
    );
    if (_channelTestResults.isNotEmpty) {
      if (_hideUnplayable) {
        list = list.where((c) {
          final r = _channelTestResults[c.id];
          // 仅隐藏明确失败/超时的;未测与成功的保留
          return r == null ||
              (r.status != TestStatus.failed && r.status != TestStatus.timeout);
        }).toList();
      }

      // 可播放优先:成功(按延迟升序) → 未测 → 失败/超时
      int rank(Channel c) {
        final r = _channelTestResults[c.id];
        if (r == null) return 1;
        if (r.status == TestStatus.success) return 0;
        return 2;
      }

      final sorted = [...list];
      sorted.sort((a, b) {
        final ra = rank(a), rb = rank(b);
        if (ra != rb) return ra - rb;
        final la = _channelTestResults[a.id]?.latency ?? 1 << 30;
        final lb = _channelTestResults[b.id]?.latency ?? 1 << 30;
        return la.compareTo(lb);
      });
      list = sorted;
    }

    _filteredSource = current;
    _filteredQuery = _searchQuery;
    _filteredGroup = _selectedGroup;
    _filteredHideUnplayable = _hideUnplayable;
    _filteredTestVersion = _testResultsVersion;
    _filteredChannelsCache = list;
    return list;
  }

  /// 是否已有测速结果(决定「隐藏无法播放」入口是否出现)。
  bool get hasTestResults => _channelTestResults.isNotEmpty;

  /// 是否隐藏无法播放的频道。
  bool get hideUnplayable => _hideUnplayable;

  /// 启动时是否自动刷新频道 / 节目单(后台静默)。
  bool get autoRefreshChannels => _autoRefreshChannels;
  bool get autoRefreshProgrammes => _autoRefreshProgrammes;

  /// 当前频道里去重的分组(供筛选 chips)。
  List<String> get availableGroups {
    final current = channels;
    if (identical(current, _groupsSource) && _availableGroupsCache != null) {
      return _availableGroupsCache!;
    }
    final groups = distinctGroups(current);
    _groupsSource = current;
    _availableGroupsCache = groups;
    return groups;
  }

  /// 首页频道项显示大小档位(0..4)。
  int get gridSizeLevel => _gridSizeLevel;

  /// 某频道用户记住的源链接(无则返回 null)。
  String? preferredSourceLink(String channelId) => _preferredSources[channelId];

  List<Channel> get favoriteChannels => _favoriteChannels;
  List<Programme> get programmes => _programmes;

  /// O(1) 收藏 ID 集合查询（大小写无关，与频道合并策略一致）。
  Set<String> get _favoriteIds => _favoriteIdSetCache ??= _favoriteChannels
      .map((c) => c.id.toLowerCase())
      .toSet();

  bool isFavoriteId(String id) => _favoriteIds.contains(id.toLowerCase());

  /// 按小写频道 ID 索引并按开始时间升序排列的节目单映射。
  Map<String, List<Programme>> get programmesByChannel {
    final source = programmes;
    if (identical(source, _programmesIndexSource) &&
        _programmesByChannelCache != null) {
      return _programmesByChannelCache!;
    }
    final index = <String, List<Programme>>{};
    for (final p in source) {
      final key = p.channel.toLowerCase();
      if (key.isEmpty) continue;
      (index[key] ??= <Programme>[]).add(p);
    }
    for (final list in index.values) {
      list.sort((a, b) => a.start.compareTo(b.start));
    }
    _programmesIndexSource = source;
    _programmesByChannelCache = index;
    return index;
  }

  /// 获取指定频道按时间升序排列的节目列表。
  List<Programme> programmesForChannel(String? channelId) {
    if (channelId == null || channelId.isEmpty) return const [];
    return programmesByChannel[channelId.toLowerCase()] ?? const [];
  }

  /// O(log M) 二分查找指定频道当前与下一档节目。
  (int, Programme?, Programme?) currentAndNextProgramme(
    String? channelId, [
    DateTime? now,
  ]) {
    final sorted = programmesForChannel(channelId);
    if (sorted.isEmpty) return (-1, null, null);
    return PlaylistUtil.findCurrentAndNextFromSorted(
      sorted,
      now ?? DateTime.now(),
    );
  }

  // 测试相关 getter
  Map<String, ChannelTestResult> get channelTestResults => _channelTestResults;
  bool get isTesting => _isTesting;
  int get testProgress => _testProgress;
  int get testTotal => _testTotal;
  String get testProgressText => '$_testProgress / $_testTotal';

  // 初始化状态 getter
  bool get isInitializing => _isInitializing;

  void setLocalizations(AppLocalizations localizations) {
    _localizations = localizations;
  }

  Future<void> fetchPlaylists() async {
    final storePlaylists = await _playlistRepository.getAllPlaylists();
    _playlists = [...storePlaylists];
    _notify();
  }

  Future<void> addPlaylist(String name, String url) async {
    final newPlaylist = await _playlistRepository.insertPlaylist(
      Playlist(name: name, url: url),
    );
    _playlists = [..._playlists, newPlaylist];
    _bumpConfigRevision();
    _notify();
  }

  /// 按 URL 去重添加：已存在同 URL 的播放列表则直接返回(不重复创建)。
  /// 用于「推荐源」——重复点击或点已添加过的预置只会切换、不会产生重复项。
  Future<Playlist> addOrGetPlaylistByUrl(String name, String url) async {
    for (final p in _playlists) {
      if (p.url == url) return p;
    }
    final created = await _playlistRepository.insertPlaylist(
      Playlist(name: name, url: url),
    );
    _playlists = [..._playlists, created];
    _bumpConfigRevision();
    _notify();
    return created;
  }

  Future<void> removePlaylist(int id) async {
    _playlistChannelsCache.remove(id);
    await _playlistRepository.deletePlaylist(id);
    _playlists = _playlists.where((playlist) => playlist.id != id).toList();
    _bumpConfigRevision();

    if (_currentPlaylistId == id) {
      final fallbackId = _playlists.isNotEmpty
          ? (_playlists.first.id ?? -1)
          : -1;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('lastSelectedPlaylistId', fallbackId.toString());
      await updateCurrentPlaylist(fallbackId);
      return;
    }
    _notify();
  }

  Future<void> updatePlaylist(Playlist playlist) async {
    final idx = _playlists.indexWhere((p) => p.id == playlist.id);
    if (idx >= 0 &&
        playlist.id != null &&
        _playlists[idx].url != playlist.url) {
      _playlistChannelsCache.remove(playlist.id);
    }
    await _playlistRepository.updatePlaylist(playlist);
    if (idx >= 0) {
      final updated = [..._playlists];
      updated[idx] = playlist;
      _playlists = updated;
    } else {
      final all = await _playlistRepository.getAllPlaylists();
      _playlists = [...all];
    }
    _bumpConfigRevision();
    _notify();
  }

  Future<void> updateCurrentPlaylist(int newId) async {
    if (newId != _currentPlaylistId) {
      if (_isTesting) {
        _testService.cancelTest();
        _testNotifyTimer?.cancel();
        _testNotifyTimer = null;
        _isTesting = false;
      }
      if (_channelTestResults.isNotEmpty) {
        _channelTestResults.clear();
        _testProgress = 0;
        _testTotal = 0;
        _testResultsVersion++;
      }
    }
    _resetFilters(); // 切换播放列表时清空搜索/分组
    setState(newId);
    await fetchChannels(); // 切换播放单后立即刷新频道列表
    _notify();
  }

  void setState(int newId) {
    _currentPlaylistId = newId;
    _currentPlaylistFavoritesCache = null;
    _notify();
  }

  /// 设置搜索关键字。
  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    _searchQuery = query;
    _notify();
  }

  /// 设置选中分组(null/空 表示全部)。
  void setSelectedGroup(String? group) {
    if (_selectedGroup == group) return;
    _selectedGroup = group;
    _notify();
  }

  void _applyStartupPrefsSync(SharedPreferences prefs) {
    _gridSizeLevel = (prefs.getInt('grid_size_level') ?? 2).clamp(0, 4);
    final rawSources = prefs.getString('preferred_sources');
    if (rawSources != null && rawSources.isNotEmpty) {
      try {
        final map = jsonDecode(rawSources) as Map<String, dynamic>;
        _preferredSources = map.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
    }
    _hideUnplayable = prefs.getBool('hide_unplayable') ?? false;
    final legacy = prefs.getBool('auto_refresh_on_launch');
    _autoRefreshChannels =
        prefs.getBool('auto_refresh_channels') ?? legacy ?? true;
    _autoRefreshProgrammes =
        prefs.getBool('auto_refresh_programmes') ?? legacy ?? true;
  }

  /// 读取持久化的显示大小档位。
  Future<void> loadGridSizeLevel([SharedPreferences? existingPrefs]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    _gridSizeLevel = (prefs.getInt('grid_size_level') ?? 2).clamp(0, 4);
    _notify();
  }

  /// 设置并持久化显示大小档位(0..4)。
  Future<void> setGridSizeLevel(int level) async {
    _gridSizeLevel = level.clamp(0, 4);
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('grid_size_level', _gridSizeLevel);
  }

  /// 读取持久化的「每频道偏好源」映射。
  Future<void> loadPreferredSources([SharedPreferences? existingPrefs]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    final raw = prefs.getString('preferred_sources');
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      _preferredSources = map.map((k, v) => MapEntry(k, v.toString()));
      _notify();
    } catch (_) {
      // 解析失败则保持空表,使用默认源
    }
  }

  /// 记住某频道用户选择的源链接并持久化。
  Future<void> setPreferredSource(String channelId, String link) async {
    if (channelId.isEmpty) return;
    _preferredSources[channelId] = link;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('preferred_sources', jsonEncode(_preferredSources));
  }

  /// 读取持久化的「隐藏无法播放」开关。
  Future<void> loadHideUnplayable([SharedPreferences? existingPrefs]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    _hideUnplayable = prefs.getBool('hide_unplayable') ?? false;
    _notify();
  }

  /// 设置并持久化「隐藏无法播放」开关。
  Future<void> setHideUnplayable(bool value) async {
    _hideUnplayable = value;
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('hide_unplayable', value);
  }

  /// 读取「启动时自动更新」开关(默认开)。
  Future<void> loadAutoRefreshOnLaunch([
    SharedPreferences? existingPrefs,
  ]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    // 兼容旧版单一开关:新键缺失时回退旧键,旧键也无则默认开。
    final legacy = prefs.getBool('auto_refresh_on_launch');
    _autoRefreshChannels =
        prefs.getBool('auto_refresh_channels') ?? legacy ?? true;
    _autoRefreshProgrammes =
        prefs.getBool('auto_refresh_programmes') ?? legacy ?? true;
    _notify();
  }

  /// 设置并持久化「启动自动刷新频道」开关。
  Future<void> setAutoRefreshChannels(bool value) async {
    _autoRefreshChannels = value;
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_refresh_channels', value);
  }

  /// 设置并持久化「启动自动刷新节目单」开关。
  Future<void> setAutoRefreshProgrammes(bool value) async {
    _autoRefreshProgrammes = value;
    _notify();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('auto_refresh_programmes', value);
  }

  void _resetFilters() {
    _searchQuery = '';
    _selectedGroup = null;
  }

  Future<int> _resolveInitialPlaylistId(SharedPreferences prefs) async {
    final lastId = prefs.getString('lastSelectedPlaylistId');
    final parsed = lastId != null ? int.tryParse(lastId) : null;
    if (parsed != null &&
        (parsed == -1 || _playlists.any((p) => p.id == parsed))) {
      return parsed;
    }
    if (_playlists.isNotEmpty && _playlists.first.id != null) {
      final firstId = _playlists.first.id!;
      await prefs.setString('lastSelectedPlaylistId', firstId.toString());
      return firstId;
    }
    return -1;
  }

  Future<void> loadLastSelectedPlaylistId([
    SharedPreferences? existingPrefs,
  ]) async {
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    final targetId = await _resolveInitialPlaylistId(prefs);
    await updateCurrentPlaylist(targetId);
  }

  /// 初始化应用数据（用于启动屏）
  Future<void> initializeApp() async {
    try {
      _isInitializing = true;

      // 并行读取 SharedPreferences 与三张本地数据库表（播放列表 / 收藏 / 最近播放）
      late SharedPreferences prefs;
      late List<Playlist> storePlaylists;
      late List<Channel> storeFavorites;
      late List<Channel> storeRecent;
      await Future.wait([
        SharedPreferences.getInstance().then((v) => prefs = v),
        _playlistRepository.getAllPlaylists().then((v) => storePlaylists = v),
        _favoritesRepository.getAllFavorites().then((v) => storeFavorites = v),
        _recentRepository.getRecent().then((v) => storeRecent = v),
      ]);

      _playlists = [...storePlaylists];
      _applyStartupPrefsSync(prefs);
      _setFavoriteChannels(storeFavorites);
      _recentChannels = storeRecent;

      // 首启无任何源时,自动添加并选中默认预置源(iptv-org 中国;运行时拉取)
      await _maybeSeedDefaultPreset(prefs);

      // 定位上次选中的播放列表并从本地缓存快速加载频道（后台 Isolate 反序列化，不阻塞联网）
      final targetId = await _resolveInitialPlaylistId(prefs);
      _resetFilters();
      _currentPlaylistId = targetId;
      _currentPlaylistFavoritesCache = null;
      await fetchChannels(notify: false);
    } catch (e) {
      debugPrint('[MediaProvider] 初始化失败: $e');
    } finally {
      _isInitializing = false;
      _notify();
    }

    // 立即从本地磁盘缓存异步恢复上次的 EPG 节目单，无需等待全量 XMLTV 联网下载
    unawaited(_hydrateCachedProgrammesInBackground());

    // 进入首页后,若开启「启动时自动更新」,后台静默刷新频道 + 节目单,
    // 不阻塞进入(修复每次启动都卡在联网更新导致很慢的问题)。
    if (_autoRefreshChannels || _autoRefreshProgrammes) {
      unawaited(_refreshOnLaunchInBackground());
    }
  }

  Future<void> _hydrateCachedProgrammesInBackground() async {
    if (_programmes.isNotEmpty) return;
    final cached = await _playlistRepository.loadCachedProgrammes();
    if (_disposed || _programmes.isNotEmpty || cached.isEmpty) return;
    _programmes = cached;
    _notify();
  }

  /// 启动后台静默刷新:按各自开关执行;失败不打扰(已有本地缓存兜底)。
  /// 频道与节目单**并行**刷新——否则节目单会被("强制重下整个 m3u"的)频道刷新
  /// 串行拖住甚至卡死,导致启动后迟迟没有节目单(用户得手动再刷一次)。
  Future<void> _refreshOnLaunchInBackground() async {
    final tasks = <Future<void>>[];
    if (_autoRefreshChannels) {
      tasks.add(
        fetchChannels(forceRefresh: true, silent: true).catchError((_) {}),
      );
    }
    if (_autoRefreshProgrammes) {
      tasks.add(refreshProgrammes().catchError((_) {}));
    }
    await Future.wait(tasks);
  }

  /// 首启无源时,自动添加并选中默认预置源(运行时拉取,不打包快照)。
  /// 用 shared_preferences 标记,用户删光源后不会被重新种入。
  Future<void> _maybeSeedDefaultPreset([
    SharedPreferences? existingPrefs,
  ]) async {
    if (kStoreBuild) return; // 商店包(App Store / Play)不内置默认源
    if (_playlists.isNotEmpty) return;
    final prefs = existingPrefs ?? await SharedPreferences.getInstance();
    if (prefs.getBool('seeded_default_preset') ?? false) return;
    try {
      final created = await _playlistRepository.insertPlaylist(
        Playlist(name: kDefaultPreset.fallbackName, url: kDefaultPreset.url),
      );
      _playlists = [..._playlists, created];
      await prefs.setBool('seeded_default_preset', true);
      final id = created.id;
      if (id != null) {
        await prefs.setString('lastSelectedPlaylistId', id.toString());
        _currentPlaylistId = id;
      }
    } catch (e) {
      debugPrint('[MediaProvider] 预置源种入失败: $e');
    }
  }

  List<Channel> _mergeChannels(List<Channel> inputChannels) {
    if (inputChannels.isEmpty) return const [];
    final mergedChannels = <String, Channel>{};
    final seenLinksByChannel = <String, Set<String>>{};

    for (final channel in inputChannels) {
      final lowerCaseId = channel.id.toLowerCase();
      final existing = mergedChannels[lowerCaseId];

      if (existing == null) {
        final dedupSources = <Source>[];
        final seenLinks = <String>{};
        for (final s in channel.source) {
          if (seenLinks.add(s.link)) {
            dedupSources.add(s);
          }
        }
        mergedChannels[lowerCaseId] = Channel(
          id: channel.id,
          name: channel.name,
          source: dedupSources,
          logo: channel.logo,
          createdAt: channel.createdAt,
        );
        seenLinksByChannel[lowerCaseId] = seenLinks;
      } else {
        final seenLinks = seenLinksByChannel[lowerCaseId]!;
        for (final s in channel.source) {
          if (seenLinks.add(s.link)) {
            existing.source.add(s);
          }
        }
        if ((existing.logo == null || existing.logo!.isEmpty) &&
            channel.logo != null &&
            channel.logo!.isNotEmpty) {
          mergedChannels[lowerCaseId] = Channel(
            id: existing.id,
            name: existing.name,
            source: existing.source,
            logo: channel.logo,
            createdAt: existing.createdAt,
          );
        }
      }
    }

    return mergedChannels.values.toList();
  }

  void _setFavoriteChannels(List<Channel> next) {
    _favoriteChannels = next;
    _favoriteIdSetCache = null;
    _currentPlaylistFavoritesCache = null;
    if (_currentPlaylistId == -1) {
      _channels = _favoriteChannels;
    }
  }

  Future<void> fetchFavoriteChannels() async {
    final favoriteChannels = await _favoritesRepository.getAllFavorites();
    _setFavoriteChannels(favoriteChannels);
    _notify();
  }

  /// 当前播放列表内的收藏频道(用于首页「收藏」行)。
  /// 在收藏列表(id=-1)本身时返回空(列表即收藏,无需重复展示)。
  List<Channel> get currentPlaylistFavorites {
    if (_currentPlaylistId == -1) return const [];
    if (identical(_channels, _currentPlaylistFavSource) &&
        _currentPlaylistFavoritesCache != null) {
      return _currentPlaylistFavoritesCache!;
    }
    final ids = _channels.map((c) => c.id.toLowerCase()).toSet();
    final favs = _favoriteChannels
        .where((f) => ids.contains(f.id.toLowerCase()))
        .toList();
    _currentPlaylistFavSource = _channels;
    _currentPlaylistFavoritesCache = favs;
    return favs;
  }

  // ---- 最近播放 ----
  List<Channel> get recentChannels => _recentChannels;

  Future<void> loadRecent() async {
    _recentChannels = await _recentRepository.getRecent();
    _notify();
  }

  Future<void> addRecent(Channel channel) async {
    _recentChannels = mergeRecent(_recentChannels, channel);
    _notify();
    await _recentRepository.addRecent(channel);
  }

  Future<void> removeRecent(String id) async {
    _recentChannels = _recentChannels.where((c) => c.id != id).toList();
    _notify();
    await _recentRepository.removeRecent(id);
  }

  Future<void> clearRecent() async {
    _recentChannels = [];
    _notify();
    await _recentRepository.clearRecent();
  }

  Future<void> refreshPlaylistWithM3uById(int id, String url) async {
    final previousEpg = _playlists
        .where((p) => p.id == id)
        .map((p) => p.epgUrl)
        .firstOrNull;
    final updatedM3u = await _playlistRepository.updatePlaylistWithM3uById(
      id,
      url,
    );
    final parsedChannels = updatedM3u.toChannels();
    _putPlaylistChannelsCache(id, parsedChannels);
    final latestPlaylists = await _playlistRepository.getAllPlaylists();
    _playlists = [...latestPlaylists];
    final latestEpg = _playlists
        .where((p) => p.id == id)
        .map((p) => p.epgUrl)
        .firstOrNull;
    if (previousEpg != latestEpg) {
      _bumpConfigRevision();
    }
    if (id == _currentPlaylistId) {
      _channels = parsedChannels;
    }
    _notify();
  }

  Future<void> refreshProgrammes() async {
    final all = await _playlistRepository.fetchAllPlaylistsProgrammes();
    final hasConfiguredEpg = _playlists.any(
      (p) => (p.epgUrl ?? '').trim().isNotEmpty,
    );
    if (all.isEmpty && hasConfiguredEpg && _programmes.isNotEmpty) {
      return;
    }
    // 去重:多个播放列表共用同一 EPG、或 EPG 内重复条目,会让同一节目出现多次
    // (频道列表弹窗/节目单里看到内容重复两遍)。按 频道+起止+标题 去重。
    final seen = <String>{};
    _programmes = all.where((p) {
      final key =
          '${p.channel}|${p.start.millisecondsSinceEpoch}'
          '|${p.stop.millisecondsSinceEpoch}|${p.title}';
      return seen.add(key);
    }).toList();
    _notify();
    if (_programmes.isNotEmpty) {
      unawaited(_playlistRepository.saveCachedProgrammes(_programmes));
    }
  }

  /// 加载当前播放列表的频道。
  /// - 默认「内存 LRU → 本地文件缓存」优先:不联网(启动/切换都极快);
  /// - [forceRefresh]=true 才联网重拉并写回缓存(手动刷新 / 后台自动更新);
  /// - [silent]=true 时联网失败不弹 toast(后台刷新用);
  /// - [rethrowOnError]=true 时在回退本地缓存后向上抛出异常,便于调用方准确提示失败。
  Future<void> fetchChannels({
    bool forceRefresh = false,
    bool silent = false,
    bool rethrowOnError = false,
    bool notify = true,
  }) async {
    final token = ++_channelsLoadToken;
    final targetPlaylistId = _currentPlaylistId;

    if (targetPlaylistId == -1) {
      _channels = _favoriteChannels;
      if (notify) _notify();
      return;
    }

    // 1. 内存 LRU 命中:0ms 同步秒切播放列表
    if (!forceRefresh) {
      final memCached = _getPlaylistChannelsCache(targetPlaylistId);
      if (memCached != null && memCached.isNotEmpty) {
        _channels = memCached;
        if (notify) _notify();
        return;
      }
    }

    // 优先复用内存中已加载的播放列表元数据,避免冗余 SQLite 查询
    Playlist? playlist = _playlists
        .where((p) => p.id == targetPlaylistId)
        .firstOrNull;
    playlist ??= await _playlistRepository.getPlaylistById(targetPlaylistId);
    if (token != _channelsLoadToken) return;
    if (playlist == null) {
      _channels = [];
      if (notify) _notify();
      return;
    }

    // 2. 磁盘缓存命中:后台 Isolate 直接流式解码 UTF-8 JSON 文件,避免主线程大字符串拷贝
    if (!forceRefresh) {
      final diskParsed = await _playlistRepository.getPlaylistParsedChannels(
        targetPlaylistId,
      );
      if (token != _channelsLoadToken) return;
      if (diskParsed != null && diskParsed.isNotEmpty) {
        _putPlaylistChannelsCache(targetPlaylistId, diskParsed);
        _channels = diskParsed;
        if (notify) _notify();
        return;
      }
    }

    // 3. 强制刷新,或本地无缓存:联网拉取并写回缓存
    try {
      final updatedChannels = await _playlistRepository
          .updatePlaylistWithM3uById(targetPlaylistId, playlist.url);
      if (token != _channelsLoadToken) return;
      final parsed = updatedChannels.toChannels();
      _putPlaylistChannelsCache(targetPlaylistId, parsed);
      _channels = parsed;
      // 同步内存中的 epgUrl(若 M3U 头自动解析出 x-tvg-url)
      final refreshed = await _playlistRepository.getPlaylistById(
        targetPlaylistId,
      );
      if (token == _channelsLoadToken && refreshed != null) {
        final idx = _playlists.indexWhere((p) => p.id == targetPlaylistId);
        if (idx >= 0 && _playlists[idx].epgUrl != refreshed.epgUrl) {
          final nextPlaylists = [..._playlists];
          nextPlaylists[idx] = refreshed;
          _playlists = nextPlaylists;
          _bumpConfigRevision();
        }
      }
    } catch (error) {
      if (token != _channelsLoadToken) return;
      if (!silent) showToast(error.toString());
      // Fallback: 优先复用内存缓存,否则从磁盘缓存恢复
      final fallback =
          _getPlaylistChannelsCache(targetPlaylistId) ??
          await _playlistRepository.getPlaylistParsedChannels(targetPlaylistId);
      if (token != _channelsLoadToken) return;
      if (fallback != null && fallback.isNotEmpty) {
        _putPlaylistChannelsCache(targetPlaylistId, fallback);
        _channels = fallback;
      } else {
        _channels = [];
      }
      if (notify) _notify();
      if (rethrowOnError) rethrow;
      return;
    }
    if (notify) _notify();
  }

  Future<void> refreshChannels() async {
    await fetchChannels(forceRefresh: true, silent: true, rethrowOnError: true);
  }

  Future<bool> isFavorite(Channel channel) async {
    return _favoritesRepository.isFavorite(channel.id);
  }

  Future<void> addFavorite(Channel channel) async {
    await _favoritesRepository.addFavorite(channel);
    if (!_favoriteChannels.any((f) => f.id == channel.id)) {
      _setFavoriteChannels([..._favoriteChannels, channel]);
    }
    _bumpConfigRevision();
    _notify();
  }

  Future<void> removeFavorite(Channel channel) async {
    await _favoritesRepository.removeFavorite(channel.id);
    _setFavoriteChannels(
      _favoriteChannels.where((element) => element.id != channel.id).toList(),
    );
    _bumpConfigRevision();
    _notify();
  }

  void _scheduleThrottledTestNotify() {
    final now = DateTime.now();
    if (now.difference(_lastTestNotify) >= const Duration(milliseconds: 100)) {
      _testNotifyTimer?.cancel();
      _testNotifyTimer = null;
      _lastTestNotify = now;
      _notify();
      return;
    }
    _testNotifyTimer ??= Timer(const Duration(milliseconds: 100), () {
      _testNotifyTimer = null;
      _lastTestNotify = DateTime.now();
      _notify();
    });
  }

  /// 测试所有频道(针对合并去重后的频道列表,并节流 UI 刷新频率避免千次重建卡顿)。
  Future<void> testAllChannels() async {
    if (_isTesting) return;

    final targets = channels;
    _isTesting = true;
    _testProgress = 0;
    _testTotal = targets.length;
    _channelTestResults.clear();
    _testResultsVersion++;
    _notify();

    try {
      await _testService.testChannelsBatch(
        targets,
        onProgress: (current, total, channelId, result) {
          _testProgress = current;
          _channelTestResults[channelId] = result;
          _testResultsVersion++;
          _scheduleThrottledTestNotify();
        },
      );
    } finally {
      _testNotifyTimer?.cancel();
      _testNotifyTimer = null;
      _isTesting = false;
      _testResultsVersion++;
      _notify();
    }
  }

  /// 取消测试
  void cancelTest() {
    if (_isTesting) {
      _testService.cancelTest();
      _testNotifyTimer?.cancel();
      _testNotifyTimer = null;
      _isTesting = false;
      _testResultsVersion++;
      _notify();
    }
  }

  /// 获取频道的测试结果
  ChannelTestResult? getChannelTestResult(String channelId) {
    return _channelTestResults[channelId];
  }

  @override
  void dispose() {
    _disposed = true;
    _testNotifyTimer?.cancel();
    _testNotifyTimer = null;
    if (_isTesting) {
      _testService.cancelTest();
      _isTesting = false;
    }
    configRevision.dispose();
    super.dispose();
  }
}
