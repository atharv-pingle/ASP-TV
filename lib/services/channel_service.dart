import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/channel.dart';
import '../models/language.dart';
import 'epg_service.dart';

class ChannelService with ChangeNotifier {
  static const String _favoritesKey = 'tv_favorite_channel_ids';
  static const String _recentChannelsKey = 'tv_recent_channel_ids';
  static const String _remoteCatalogUrl =
      'https://raw.githubusercontent.com/iptv-org/iptv/master/streams/in.m3u';

  List<Channel> _allChannels = [];
  Set<String> _favoriteIds = {};
  List<String> _recentChannelIds = [];
  String _selectedLanguage = 'all';
  String _selectedCategory = 'all';
  String _searchQuery = '';
  bool _isLoading = true;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  List<Channel> get allChannels => _allChannels;
  String get selectedLanguage => _selectedLanguage;
  String get selectedCategory => _selectedCategory;
  String get searchQuery => _searchQuery;
  bool get isLoading => _isLoading;

  List<Channel> get recentChannels {
    final Map<String, Channel> channelMap = {for (var c in _allChannels) c.id: c};
    final List<Channel> recents = [];
    for (final id in _recentChannelIds) {
      if (channelMap.containsKey(id)) {
        recents.add(channelMap[id]!);
      }
    }
    return recents;
  }

  List<Channel> get favoriteChannels => _allChannels.where((c) => c.isFavorite).toList();

  List<Channel> get discoverOnNowChannels {
    final List<Channel> result = [];
    final Set<String> seen = {};
    for (final ch in recentChannels) {
      if (seen.add(ch.id)) result.add(ch);
      if (result.length >= 10) return result;
    }
    for (final ch in _allChannels) {
      if (!seen.contains(ch.id) && EpgService.instance.getCurrentProgram(ch) != null) {
        seen.add(ch.id);
        result.add(ch);
        if (result.length >= 10) break;
      }
    }
    return result;
  }

  Future<void> initialize() async {
    _isLoading = true;
    notifyListeners();

    try {
      // 1. Load favorites and recent channels from storage
      final prefs = await SharedPreferences.getInstance();
      final favList = prefs.getStringList(_favoritesKey) ?? [];
      _favoriteIds = favList.toSet();
      _recentChannelIds = prefs.getStringList(_recentChannelsKey) ?? [];

      // 2. Load bundled channels cache
      final jsonString =
          await rootBundle.loadString('assets/data/news_channels.json');
      final List<dynamic> jsonList = json.decode(jsonString);

      _allChannels = jsonList.map((e) {
        final ch = Channel.fromJson(e);
        ch.isFavorite = _favoriteIds.contains(ch.id);
        return ch;
      }).toList();

      // Prune stale favorite and recent IDs no longer in the catalog
      final validIds = _allChannels.map((c) => c.id).toSet();
      final prevFavCount = _favoriteIds.length;
      _favoriteIds.removeWhere((id) => !validIds.contains(id));
      final prevRecentCount = _recentChannelIds.length;
      _recentChannelIds.removeWhere((id) => !validIds.contains(id));
      if (_favoriteIds.length != prevFavCount) {
        await prefs.setStringList(_favoritesKey, _favoriteIds.toList());
      }
      if (_recentChannelIds.length != prevRecentCount) {
        await prefs.setStringList(_recentChannelsKey, _recentChannelIds);
      }

      _isLoading = false;
      notifyListeners();

      // 3. Trigger background update check
      _fetchRemoteUpdatesInBackground();
    } catch (e) {
      if (kDebugMode) print('Error initializing channels: $e');
      _isLoading = false;
      notifyListeners();
    }
  }

  String _normalizeStreamUrl(String url) {
    final trimmed = url.trim();
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  bool _isValidHttpUrl(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  void _fetchRemoteUpdatesInBackground() async {
    try {
      final res = await http
          .get(Uri.parse(_remoteCatalogUrl))
          .timeout(const Duration(seconds: 8));
      if (_disposed) return;
      if (res.statusCode == 200) {
        // Parse updated stream URLs for matching channels
        final lines = res.body.split('\n');
        final Map<String, List<String>> freshStreams = {};
        final Map<String, Set<String>> freshNormalized = {};
        String? curTvgId;

        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.startsWith('#EXTINF:')) {
            curTvgId = null;
            final match = RegExp(r'tvg-id="([^"]+)"').firstMatch(trimmed);
            if (match != null) {
              final rawId = match.group(1)!;
              curTvgId = rawId.split('@')[0];
            }
          } else if (trimmed.isNotEmpty &&
              !trimmed.startsWith('#') &&
              curTvgId != null) {
            if (_isValidHttpUrl(trimmed)) {
              final norm = _normalizeStreamUrl(trimmed);
              final seenSet = freshNormalized.putIfAbsent(curTvgId, () => {});
              if (seenSet.add(norm)) {
                freshStreams.putIfAbsent(curTvgId, () => []).add(trimmed);
              }
            }
            curTvgId = null;
          }
        }

        // Append any fresh streams as fallbacks to active channels without overwriting curated primary
        bool hasUpdates = false;
        for (var ch in _allChannels) {
          if (freshStreams.containsKey(ch.id)) {
            final existingNorm =
                ch.streams.map(_normalizeStreamUrl).toSet();
            final fresh = freshStreams[ch.id]!;
            for (final s in fresh) {
              final norm = _normalizeStreamUrl(s);
              if (existingNorm.add(norm)) {
                ch.streams.add(s);
                hasUpdates = true;
              }
            }
          }
        }

        if (hasUpdates) {
          notifyListeners();
        }
      }
    } catch (_) {
      // Remote fetch failed, existing bundled channels remain active
    }
  }

  void selectLanguage(String code) {
    _selectedLanguage = code;
    _selectedCategory = 'all'; // Default to all channels in selected language
    notifyListeners();
  }

  void selectCategory(String category) {
    _selectedCategory = category;
    notifyListeners();
  }

  void preserveSelection(String language, String category) {
    _selectedLanguage = language;
    _selectedCategory = category;
    notifyListeners();
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  Future<void> toggleFavorite(Channel channel) async {
    channel.isFavorite = !channel.isFavorite;
    if (channel.isFavorite) {
      _favoriteIds.add(channel.id);
    } else {
      _favoriteIds.remove(channel.id);
    }

    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_favoritesKey, _favoriteIds.toList());
    } catch (e) {
      if (kDebugMode) print('Error saving favorites: $e');
    }
  }

  Future<void> recordWatchedChannel(Channel channel) async {
    _recentChannelIds.remove(channel.id);
    _recentChannelIds.insert(0, channel.id);
    if (_recentChannelIds.length > 12) {
      _recentChannelIds = _recentChannelIds.sublist(0, 12);
    }
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_recentChannelsKey, _recentChannelIds);
    } catch (e) {
      if (kDebugMode) print('Error saving recent channels: $e');
    }
  }

  List<Channel> get filteredChannels {
    List<Channel> list = _allChannels;

    // Filter by language / section
    if (_selectedLanguage == 'fav') {
      list = list.where((c) => c.isFavorite).toList();
    } else if (_selectedLanguage == 'kids') {
      list = list.where((c) =>
          c.category.toLowerCase() == 'kids' &&
          (c.languageCode == 'hin' || c.languageCode == 'eng' || c.languageCode == 'mar')
      ).toList();
    } else if (_selectedLanguage == 'infotainment') {
      list = list.where((c) =>
          c.category.toLowerCase() == 'infotainment' &&
          (c.languageCode == 'hin' || c.languageCode == 'eng' || c.languageCode == 'mar')
      ).toList();
    } else if (_selectedLanguage != 'all' && _selectedLanguage != 'discover') {
      list = list.where((c) => c.languageCode == _selectedLanguage).toList();
    }

    // Filter by category within language
    if (_selectedCategory != 'all' &&
        _selectedLanguage != 'fav' &&
        _selectedLanguage != 'kids' &&
        _selectedLanguage != 'infotainment') {
      list = list.where((c) => c.category.toLowerCase() == _selectedCategory.toLowerCase()).toList();
    }

    // Filter by search query
    if (_searchQuery.trim().isNotEmpty) {
      final query = _searchQuery.toLowerCase().trim();
      list = list
          .where((c) =>
              c.name.toLowerCase().contains(query) ||
              c.languageName.toLowerCase().contains(query) ||
              c.category.toLowerCase().contains(query) ||
              c.network.toLowerCase().contains(query))
          .toList();
    }

    return list;
  }

  List<LanguageCategory> get categoriesWithCounts {
    final Map<String, int> counts = {};
    for (var ch in _allChannels) {
      counts[ch.languageCode] = (counts[ch.languageCode] ?? 0) + 1;
    }

    return LanguageCategory.defaultCategories.map((cat) {
      int count = 0;
      List<GenreCategory> genres = [];

      if (cat.code == 'discover') {
        final discoverIds = <String>{
          ...recentChannels.take(10).map((c) => c.id),
          ..._allChannels
              .where((c) =>
                  c.category != 'news' &&
                  EpgService.instance.getCurrentProgram(c) != null)
              .take(12)
              .map((c) => c.id),
          ..._allChannels
              .where((c) =>
                  c.category == 'news' &&
                  EpgService.instance.getCurrentProgram(c) != null)
              .take(12)
              .map((c) => c.id),
        };
        count = discoverIds.length;
      } else if (cat.code == 'all') {
        count = _allChannels.length;
      } else if (cat.code == 'fav') {
        count = _favoriteIds.length;
      } else if (cat.code == 'kids') {
        count = _allChannels.where((c) =>
            c.category == 'kids' &&
            (c.languageCode == 'hin' || c.languageCode == 'eng' || c.languageCode == 'mar')).length;
      } else if (cat.code == 'infotainment') {
        count = _allChannels.where((c) =>
            c.category == 'infotainment' &&
            (c.languageCode == 'hin' || c.languageCode == 'eng' || c.languageCode == 'mar')).length;
      } else {
        count = counts[cat.code] ?? 0;
        final langChannels = _allChannels.where((c) => c.languageCode == cat.code).toList();
        final newsCount = langChannels.where((c) => c.category == 'news').length;
        final entCount = langChannels.where((c) => c.category == 'entertainment').length;
        final moviesCount = langChannels.where((c) => c.category == 'movies').length;
        final musicCount = langChannels.where((c) => c.category == 'music').length;
        genres = [
          GenreCategory(code: 'news', name: 'News', icon: '📰', count: newsCount),
          GenreCategory(code: 'entertainment', name: 'Entertainment', icon: '🎭', count: entCount),
          GenreCategory(code: 'movies', name: 'Movies', icon: '🎬', count: moviesCount),
          GenreCategory(code: 'music', name: 'Music', icon: '🎵', count: musicCount),
        ];
      }

      return LanguageCategory(
        code: cat.code,
        name: cat.name,
        icon: cat.icon,
        count: count,
        genres: genres,
      );
    }).toList();
  }
}
