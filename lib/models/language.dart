import 'package:flutter/material.dart';

class LanguageCategory {
  final String code;
  final String name;
  final String icon;
  final int count;
  final List<GenreCategory> genres;

  const LanguageCategory({
    required this.code,
    required this.name,
    this.icon = '📺',
    this.count = 0,
    this.genres = const [],
  });

  static IconData iconFor(String code) {
    switch (code) {
      case 'discover':
        return Icons.auto_awesome_rounded;
      case 'fav':
        return Icons.star_rounded;
      case 'all':
        return Icons.bolt_rounded;
      case 'mar':
        return Icons.flag_rounded;
      case 'hin':
        return Icons.translate_rounded;
      case 'eng':
        return Icons.public_rounded;
      case 'kids':
        return Icons.child_care_rounded;
      case 'infotainment':
        return Icons.explore_rounded;
      default:
        return Icons.live_tv_rounded;
    }
  }

  static Color colorFor(String code) {
    switch (code) {
      case 'discover':
        return const Color(0xFF38BDF8);
      case 'fav':
        return const Color(0xFFFFD60A);
      case 'all':
        return const Color(0xFF38BDF8);
      case 'mar':
        return const Color(0xFFFB7185);
      case 'hin':
        return const Color(0xFFFB923C);
      case 'eng':
        return const Color(0xFF34D399);
      case 'kids':
        return const Color(0xFFC084FC);
      case 'infotainment':
        return const Color(0xFF60A5FA);
      default:
        return const Color(0xFF38BDF8);
    }
  }

  static const List<LanguageCategory> defaultCategories = [
    LanguageCategory(code: 'discover', name: 'Discover', icon: '✨'),
    LanguageCategory(code: 'fav', name: 'Favorites & Recents', icon: '⭐'),
    LanguageCategory(code: 'all', name: 'All Channels', icon: '⚡'),
    LanguageCategory(code: 'mar', name: 'Marathi', icon: '🚩'),
    LanguageCategory(code: 'hin', name: 'Hindi', icon: '🇮🇳'),
    LanguageCategory(code: 'eng', name: 'English', icon: '🌐'),
    LanguageCategory(code: 'kids', name: 'Kids', icon: '🧸'),
    LanguageCategory(code: 'infotainment', name: 'Infotainment', icon: '🌍'),
  ];
}

class GenreCategory {
  final String code;
  final String name;
  final String icon;
  final int count;

  const GenreCategory({
    required this.code,
    required this.name,
    required this.icon,
    this.count = 0,
  });

  static IconData iconFor(String code) {
    switch (code) {
      case 'news':
        return Icons.newspaper_rounded;
      case 'entertainment':
        return Icons.theater_comedy_rounded;
      case 'movies':
        return Icons.movie_rounded;
      case 'music':
        return Icons.music_note_rounded;
      default:
        return Icons.tv_rounded;
    }
  }

  static const List<GenreCategory> defaultGenres = [
    GenreCategory(code: 'news', name: 'News', icon: '📰'),
    GenreCategory(code: 'entertainment', name: 'Entertainment', icon: '🎭'),
    GenreCategory(code: 'movies', name: 'Movies', icon: '🎬'),
    GenreCategory(code: 'music', name: 'Music', icon: '🎵'),
  ];
}
