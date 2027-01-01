import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../models/channel.dart';
import '../models/epg_program.dart';

class EpgService with ChangeNotifier {
  static final EpgService instance = EpgService._internal();
  factory EpgService() => instance;
  EpgService._internal();

  static const List<String> _epgSources = [
    'https://raw.githubusercontent.com/mitthu786/tvepg/main/tataplay/epg.xml.gz',
    'https://iptv-org.github.io/epg/guides/in.xml.gz',
    'https://iptv-org.github.io/epg/guides/us.xml.gz',
  ];

  final Map<String, List<EpgProgram>> _channelPrograms = {};
  bool _isLoading = false;
  bool _isInitialized = false;

  bool get isLoading => _isLoading;
  bool get isInitialized => _isInitialized;

  Future<void> initialize() async {
    if (_isInitialized) return;
    _isInitialized = true;
    _generateDefaultSchedules();
    notifyListeners();

    // Fetch live XMLTV data across multiple sources in background
    _fetchLiveEpgInBackground();
  }

  String _normalizeKey(String input) {
    return input.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  }

  void _fetchLiveEpgInBackground() async {
    _isLoading = true;

    for (final url in _epgSources) {
      try {
        final response = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 15));

        if (response.statusCode == 200) {
          String xmlContent;
          if (url.endsWith('.gz')) {
            final decompressedBytes = gzip.decode(response.bodyBytes);
            xmlContent = utf8.decode(decompressedBytes, allowMalformed: true);
          } else {
            xmlContent = utf8.decode(response.bodyBytes, allowMalformed: true);
          }
          _parseXmltvContent(xmlContent);
          notifyListeners();
        }
      } catch (e) {
        if (kDebugMode) {
          print('EpgService source note ($url): $e');
        }
      }
    }

    _isLoading = false;
    notifyListeners();
  }

  String _decodeXmlEntities(String input) {
    return input
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&#X27;', "'")
        .replaceAll('&amp;', '&');
  }

  String? _extractXmlAttribute(String attrs, String name) {
    final match = RegExp(
      '\\b$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')',
      caseSensitive: false,
    ).firstMatch(attrs);
    return (match?.group(1) ?? match?.group(2))?.trim();
  }

  void _parseXmltvContent(String xml) {
    final programmeRegExp = RegExp(
      r'<programme\b([^>]*)>([\s\S]*?)<\/programme>',
      caseSensitive: false,
    );
    final titleRegExp = RegExp(
      r'<title\b[^>]*>([\s\S]*?)<\/title>',
      caseSensitive: false,
    );
    final descRegExp = RegExp(
      r'<desc\b[^>]*>([\s\S]*?)<\/desc>',
      caseSensitive: false,
    );

    final pruneCutoff = DateTime.now().subtract(const Duration(hours: 6));
    final touchedKeys = <String>{};

    for (final m in programmeRegExp.allMatches(xml)) {
      final attrs = m.group(1) ?? '';
      final body = m.group(2) ?? '';

      final startRaw = _extractXmlAttribute(attrs, 'start');
      final stopRaw = _extractXmlAttribute(attrs, 'stop');
      final channelId = _extractXmlAttribute(attrs, 'channel');
      final titleMatch = titleRegExp.firstMatch(body);
      final titleRaw = titleMatch?.group(1)?.trim();

      if (startRaw == null ||
          stopRaw == null ||
          channelId == null ||
          channelId.isEmpty ||
          titleRaw == null ||
          titleRaw.isEmpty) {
        continue;
      }

      final start = _parseXmltvDate(startRaw);
      final stop = _parseXmltvDate(stopRaw);
      if (start == null || stop == null || !stop.isAfter(start)) continue;
      if (stop.isBefore(pruneCutoff)) continue;

      final descMatch = descRegExp.firstMatch(body);
      final descRaw = descMatch?.group(1)?.trim() ?? '';

      final title = _decodeXmlEntities(titleRaw);
      final desc = _decodeXmlEntities(descRaw);

      final prog = EpgProgram(
        channelId: channelId,
        title: title,
        description: desc,
        start: start,
        stop: stop,
      );
      final key = _normalizeKey(channelId);
      _channelPrograms.putIfAbsent(key, () => []).add(prog);
      touchedKeys.add(key);
    }

    // Prune stale entries (>6h ended), sort by start, and deduplicate (start, title)
    for (final key in touchedKeys) {
      final list = _channelPrograms[key];
      if (list == null) continue;
      list.removeWhere((p) => p.stop.isBefore(pruneCutoff));
      list.sort((a, b) => a.start.compareTo(b.start));

      final seen = <String>{};
      final deduped = <EpgProgram>[];
      for (final p in list) {
        final sig = '${p.start.millisecondsSinceEpoch}|${p.title}';
        if (seen.add(sig)) {
          deduped.add(p);
        }
      }
      _channelPrograms[key] = deduped;
    }
  }

  DateTime? _parseXmltvDate(String raw) {
    // Format: YYYYMMDDHHMMSS +0000, YYYYMMDDHHMMSS +0530, YYYYMMDDHHMMSS-0500, or YYYYMMDDHHMMSS Z
    try {
      final trimmed = raw.trim();
      final match = RegExp(
        r'^(\d{14})\s*([+-]\d{4}|Z)?',
        caseSensitive: false,
      ).firstMatch(trimmed);
      if (match == null) return null;

      final datePart = match.group(1)!;
      final offsetPart = match.group(2);

      final y = int.parse(datePart.substring(0, 4));
      final m = int.parse(datePart.substring(4, 6));
      final d = int.parse(datePart.substring(6, 8));
      final h = int.parse(datePart.substring(8, 10));
      final min = int.parse(datePart.substring(10, 12));
      final s = int.parse(datePart.substring(12, 14));

      if (offsetPart == null || offsetPart.isEmpty) {
        return DateTime(y, m, d, h, min, s);
      }

      final baseUtc = DateTime.utc(y, m, d, h, min, s);
      if (offsetPart.toUpperCase() == 'Z') {
        return baseUtc.toLocal();
      }

      final sign = offsetPart[0] == '-' ? -1 : 1;
      final offsetHours = int.parse(offsetPart.substring(1, 3));
      final offsetMins = int.parse(offsetPart.substring(3, 5));
      final offsetDuration = Duration(hours: offsetHours, minutes: offsetMins);
      final utc = sign > 0
          ? baseUtc.subtract(offsetDuration)
          : baseUtc.add(offsetDuration);
      return utc.toLocal();
    } catch (_) {}
    return null;
  }

  EpgProgram? getCurrentProgram(Channel channel) {
    final baseId = channel.id.contains('.') ? channel.id.split('.').first : channel.id;
    final keys = [
      _normalizeKey(channel.id),
      _normalizeKey(channel.name),
      _normalizeKey(baseId),
    ];

    for (final k in keys) {
      final list = _channelPrograms[k];
      if (list != null && list.isNotEmpty) {
        for (final p in list) {
          if (p.isLive) return p;
        }
      }
    }

    // Dynamic slot matching based on channel type and hour
    return _getFallbackProgram(channel, isCurrent: true);
  }

  EpgProgram? getNextProgram(Channel channel) {
    final baseId = channel.id.contains('.') ? channel.id.split('.').first : channel.id;
    final keys = [
      _normalizeKey(channel.id),
      _normalizeKey(channel.name),
      _normalizeKey(baseId),
    ];

    final now = DateTime.now();
    for (final k in keys) {
      final list = _channelPrograms[k];
      if (list != null && list.isNotEmpty) {
        for (final p in list) {
          if (p.start.isAfter(now)) return p;
        }
      }
    }

    return _getFallbackProgram(channel, isCurrent: false);
  }

  EpgProgram _getFallbackProgram(Channel channel, {required bool isCurrent}) {
    final now = DateTime.now();
    final currentSlotStart = DateTime(now.year, now.month, now.day, now.hour, 0);
    final start = isCurrent
        ? currentSlotStart
        : currentSlotStart.add(const Duration(hours: 1));
    final hour = start.hour;
    final stop = start.add(const Duration(hours: 1));

    String title;
    String desc = 'Live television broadcast on ASP TV.';

    switch (channel.category) {
      case 'entertainment':
        if (hour >= 19 && hour <= 22) {
          title = 'Prime Time Special Drama';
          desc = 'Top rated family drama series and special evening telecast.';
        } else if (hour >= 12 && hour <= 15) {
          title = 'Afternoon Delight Series';
        } else {
          title = 'Popular Entertainment Showcase';
        }
        break;

      case 'movies':
        if (hour >= 20 && hour <= 23) {
          title = 'Blockbuster Movie of the Day';
          desc = 'Mega premiere movie with high definition audio and visual.';
        } else if (hour >= 13 && hour <= 17) {
          title = 'Matinee Superhit Feature';
        } else {
          title = 'Classic Cinema';
        }
        break;

      case 'music':
        if (hour >= 6 && hour <= 10) {
          title = 'Morning Melodies & Hits';
        } else if (hour >= 21) {
          title = 'Non-Stop Night Grooves';
        } else {
          title = 'Top Chartbusters & Hits';
        }
        break;

      case 'kids':
        if (hour >= 16 && hour <= 19) {
          title = 'After-School Toon Adventures';
        } else {
          title = 'Animated Super Cartoons';
        }
        break;

      case 'infotainment':
        if (hour >= 20) {
          title = 'Expedition Frontiers & Wonders';
        } else {
          title = 'Planet & Nature Mysteries';
        }
        break;

      case 'news':
      default:
        if (hour >= 20 && hour <= 22) {
          title = 'The Prime Debate & Analysis';
          desc = 'In-depth national and international news coverage and debate.';
        } else if (hour >= 7 && hour <= 10) {
          title = 'Morning Superfast 100 Headlines';
        } else if (hour >= 18 && hour <= 20) {
          title = 'Evening Bulletin & Top 50';
        } else {
          title = 'Live Breaking News';
        }
        break;
    }

    return EpgProgram(
      channelId: channel.id,
      title: title,
      description: desc,
      start: start,
      stop: stop,
      category: channel.category,
    );
  }

  void _generateDefaultSchedules() {
    // Seed initial schedule slots so cards never show blank
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, now.hour, 0);
    final stop = start.add(const Duration(hours: 1));

    final Map<String, String> popularShows = {
      'aajtak': 'Special Report: Desh Ka Mudda',
      'abpmajha': 'Majha Vishesh with Live Debate',
      'zeetv': 'Kundali Bhagya Live Broadcast',
      'starplus': 'Anupamaa Prime Series',
      'sethd': 'The Kapil Sharma Show - Best Moments',
      'sonypixhd': 'Hollywood Mega Premiere',
      'starmovieshd': 'Action Blockbuster Night',
      'colorsinfinityhd': 'Top International Sitcoms',
      'comedycentralhd': 'Friends & The Big Bang Theory',
      'vh1hd': 'Top 10 Global Pop Countdown',
      '9xomusic': 'Fresh Pop Anthems',
      'tlchd': 'Cake Boss & World Cuisine',
      'discoveryscience': 'How It\'s Made & Space Secrets',
      'themovieclub': 'Bollywood Superhit Premiere',
      'aashirwadtv': 'Sampoorna Aarti & Bhakti Sangrah',
      'theq': 'The Q Trending Comedy & Web Series',
      'mastiii': 'Mastiii Non-Stop Bollywood Hits',
      'tastemade': 'Tastemade Food & Travel Chronicles',
      'docubay': 'DocuBay International Expeditions',
      'lovenature': 'Love Nature: Predators of the Deep',
      'plutocomedy': 'Pluto Comedy Club: Best of Standup',
      'plutoaction': 'Adrenaline Rush Action Blockbuster',
      'plutodrama': 'Classic Hollywood Drama Spotlight',
      'plutokids': 'All-Day Animated Superstars',
      'mst3k': 'Mystery Science Theater 3000 Showcase',
      'realstories': 'Real Stories: Human Life Documentaries',
      'timeline': 'Timeline: Ancient History & Civilizations',
      'bloombergus': 'Bloomberg Markets: The Close',
      'bloombergasia': 'Bloomberg Markets: Asia Daybreak',
      'redbulltv': 'Red Bull Signature Series: Action Sports',
      'euronewsenglish': 'Euronews World Dispatch & Business',
      'aljazeeraenglish': 'NewsGrid & World Report Live',
      'weathernation': 'WeatherNation Live Radar & Severe Updates',
      'cheddarnews': 'Cheddar Opening Bell: Tech & Markets',
      'toongoggles': 'Toon Goggles Cartoon Adventures',
      'ducktv': 'DuckTV Morning Play & Learning',
      '48hours': '48 Hours: True Crime Investigations',
      'ign': 'IGN Daily Fix & Game Previews',
      'filmstream': 'Filmstream International Cinema',
      'rakutenactionmovies': 'Rakuten Action Movie Premiere',
      'failarmy': 'FailArmy Top Viral Clips of the Week',
      'peopleareawesome': 'People Are Awesome: Extreme Feats',
      'nasatv': 'NASA Space Station Live & Earth Views',
    };

    for (final entry in popularShows.entries) {
      _channelPrograms[entry.key] = [
        EpgProgram(
          channelId: entry.key,
          title: entry.value,
          start: start,
          stop: stop,
        ),
      ];
    }
  }
}
