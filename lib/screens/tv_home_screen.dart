import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/channel.dart';
import '../models/epg_program.dart';
import '../models/language.dart';
import '../services/channel_service.dart';
import '../services/epg_service.dart';
import '../theme/tv_theme.dart';
import '../widgets/tv_channel_card.dart';
import '../widgets/tv_sidebar.dart';
import 'tv_player_screen.dart';

class TVHomeScreen extends StatefulWidget {
  final ChannelService channelService;

  const TVHomeScreen({Key? key, required this.channelService}) : super(key: key);

  @override
  State<TVHomeScreen> createState() => _TVHomeScreenState();
}

class _TVHomeScreenState extends State<TVHomeScreen> {
  final GlobalKey<TVSidebarState> _sidebarKey = GlobalKey<TVSidebarState>();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(skipTraversal: true, debugLabel: 'SearchInput');
  final FocusNode _searchBarContainerFocusNode = FocusNode(skipTraversal: true, debugLabel: 'SearchBarContainer');
  final FocusNode _autoResumeFocusNode = FocusNode(skipTraversal: true, debugLabel: 'AutoResumeToggle');
  final FocusNode _firstCardFocusNode = FocusNode(debugLabel: 'FirstCardFocusNode');
  final FocusNode _gridFirstCardFocusNode = FocusNode(debugLabel: 'GridFirstCardFocusNode');
  final ScrollController _scrollController = ScrollController();
  bool _isSearchEditing = false;
  bool _isSearchContainerFocused = false;
  bool _isAutoResumeFocused = false;
  bool _didAutoResume = false;
  DateTime? _lastBackPressTime;
  String _currentTime = '';
  Timer? _clockTimer;

  @override
  void initState() {
    super.initState();
    _updateClock();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) => _updateClock());
    widget.channelService.addListener(_onServiceUpdate);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _didAutoResume) return;
      _didAutoResume = true;
      if (widget.channelService.autoResumeLastChannel &&
          widget.channelService.recentChannels.isNotEmpty) {
        _openPlayer(
          widget.channelService.recentChannels.first,
          widget.channelService.allChannels,
        );
      }
    });
  }

  void _onServiceUpdate() {
    if (mounted) setState(() {});
  }

  void _updateClock() {
    final now = DateTime.now();
    final hour = now.hour % 12 == 0 ? 12 : now.hour % 12;
    final minute = now.minute.toString().padLeft(2, '0');
    final ampm = now.hour >= 12 ? 'PM' : 'AM';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final month = months[now.month - 1];
    if (mounted) {
      setState(() {
        _currentTime = '$month ${now.day} • $hour:$minute $ampm';
      });
    }
  }

  void _scrollToTop() {
    if (_scrollController.hasClients && _scrollController.offset > 0) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _searchBarContainerFocusNode.dispose();
    _autoResumeFocusNode.dispose();
    _firstCardFocusNode.dispose();
    _gridFirstCardFocusNode.dispose();
    widget.channelService.removeListener(_onServiceUpdate);
    super.dispose();
  }

  void _openPlayer(Channel channel, List<Channel> currentList) async {
    // Preserve the exact language and subcategory state
    final savedLang = widget.channelService.selectedLanguage;
    final savedCat = widget.channelService.selectedCategory;
    widget.channelService.recordWatchedChannel(channel);

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => TVPlayerScreen(
          initialChannel: channel,
          playlist: currentList,
          channelService: widget.channelService,
        ),
      ),
    );

    // Guaranteed State & Menu Preservation:
    // When returning from stream playback, maintain the exact language and category
    // the user was browsing, and request focus on the channel grid!
    if (mounted) {
      if (widget.channelService.selectedLanguage != savedLang ||
          widget.channelService.selectedCategory != savedCat) {
        widget.channelService.preserveSelection(savedLang, savedCat);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _firstCardFocusNode.canRequestFocus) {
          _firstCardFocusNode.requestFocus();
        }
      });
    }
  }

  void _enterSearchEditing() {
    setState(() {
      _isSearchEditing = true;
    });
    _searchFocusNode.requestFocus();
    SystemChannels.textInput.invokeMethod('TextInput.show');
  }

  void _exitSearchEditing() {
    setState(() {
      _isSearchEditing = false;
    });
    _searchFocusNode.unfocus();
    SystemChannels.textInput.invokeMethod('TextInput.hide');
    _searchBarContainerFocusNode.requestFocus();
  }

  Widget _buildHeader(
    BuildContext context,
    LanguageCategory activeCat,
    List<Channel> channels,
    List<Channel> recents,
    ChannelService service,
  ) {
    return Container(
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      decoration: BoxDecoration(
        color: TVTheme.background,
        border: Border(
          bottom: BorderSide(
            color: Colors.white.withOpacity(0.08),
            width: 1.0,
          ),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.85),
            blurRadius: 18,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          // Active category title & badge (Protected against overflow)
          Expanded(
            child: Row(
              children: [
                Text(
                  activeCat.icon,
                  style: const TextStyle(fontSize: 20),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    activeCat.code == 'fav'
                        ? 'Favorites & Recents'
                        : activeCat.code == 'all'
                            ? 'All Channels'
                            : service.selectedCategory == 'all'
                                ? '${activeCat.name} Channels'
                                : '${activeCat.name} ${service.selectedCategory == 'news' ? 'News' : service.selectedCategory == 'movies' ? 'Movies' : service.selectedCategory == 'music' ? 'Music' : 'Entertainment'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: TVTheme.textPrimary,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.05),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: TVTheme.focusColor.withOpacity(0.4), width: 1.0),
                  ),
                  child: Text(
                    activeCat.code == 'fav'
                        ? '${service.favoriteChannels.length} Fav • ${recents.length} Recent'
                        : '${channels.length} Channels',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: TVTheme.focusColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),

          // Fixed Right Controls: Auto-Resume Toggle + Search Bar + Clock
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Auto-Resume Last Channel Toggle Pill
              Focus(
                focusNode: _autoResumeFocusNode,
                onFocusChange: (focused) {
                  setState(() {
                    _isAutoResumeFocused = focused;
                  });
                },
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  final key = event.logicalKey;
                  if (key == LogicalKeyboardKey.select ||
                      key == LogicalKeyboardKey.enter ||
                      key == LogicalKeyboardKey.numpadEnter ||
                      key == LogicalKeyboardKey.space ||
                      key == LogicalKeyboardKey.gameButtonA ||
                      key.keyId == 0x00100000017 ||
                      key.keyId == 0x00100000042) {
                    service.toggleAutoResume();
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowRight) {
                    _searchBarContainerFocusNode.requestFocus();
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowLeft) {
                    _sidebarKey.currentState?.focusActive();
                    return KeyEventResult.handled;
                  }
                  if (key == LogicalKeyboardKey.arrowDown) {
                    _scrollToTop();
                    _firstCardFocusNode.requestFocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: GestureDetector(
                  onTap: () => service.toggleAutoResume(),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _isAutoResumeFocused
                          ? const Color(0xFF262832)
                          : (service.autoResumeLastChannel
                              ? TVTheme.liveGreen.withOpacity(0.14)
                              : Colors.white.withOpacity(0.04)),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: _isAutoResumeFocused
                            ? Colors.white
                            : (service.autoResumeLastChannel
                                ? TVTheme.liveGreen.withOpacity(0.55)
                                : Colors.white12),
                        width: _isAutoResumeFocused ? 2 : 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          service.autoResumeLastChannel
                              ? Icons.play_circle_filled_rounded
                              : Icons.play_circle_outline_rounded,
                          size: 16,
                          color: service.autoResumeLastChannel
                              ? TVTheme.liveGreen
                              : TVTheme.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          service.autoResumeLastChannel ? 'Auto-Resume: ON' : 'Auto-Resume: OFF',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _isAutoResumeFocused
                                ? Colors.white
                                : (service.autoResumeLastChannel
                                    ? TVTheme.liveGreen
                                    : TVTheme.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),

              // Search Bar with Remote-Aware Focus & Escaping (TV Focus Button Pattern)
              Focus(
                focusNode: _searchBarContainerFocusNode,
                onFocusChange: (focused) {
                  setState(() {
                    _isSearchContainerFocused = focused;
                  });
                },
                onKeyEvent: (node, event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  final key = event.logicalKey;

                  if (_isSearchEditing) {
                    if (key == LogicalKeyboardKey.escape ||
                        key == LogicalKeyboardKey.goBack ||
                        key.keyId == 0x00100000004) {
                      _exitSearchEditing();
                      return KeyEventResult.handled;
                    }
                    if (key == LogicalKeyboardKey.arrowDown) {
                      _exitSearchEditing();
                      _firstCardFocusNode.requestFocus();
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  }

                  // Navigation Mode (not editing)
                  if (key == LogicalKeyboardKey.select ||
                      key == LogicalKeyboardKey.enter ||
                      key == LogicalKeyboardKey.numpadEnter ||
                      key == LogicalKeyboardKey.space ||
                      key == LogicalKeyboardKey.gameButtonA ||
                      key.keyId == 0x00100000017 ||
                      key.keyId == 0x00100000042) {
                    _enterSearchEditing();
                    return KeyEventResult.handled;
                  }

                  if (key == LogicalKeyboardKey.arrowDown) {
                    _scrollToTop();
                    _firstCardFocusNode.requestFocus();
                    return KeyEventResult.handled;
                  }

                  if (key == LogicalKeyboardKey.arrowLeft) {
                    _autoResumeFocusNode.requestFocus();
                    return KeyEventResult.handled;
                  }

                  return KeyEventResult.ignored;
                },
                child: GestureDetector(
                  onTap: _enterSearchEditing,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    width: 210,
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _isSearchContainerFocused
                          ? const Color(0xFF262832)
                          : Colors.white.withOpacity(0.04),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: _isSearchContainerFocused
                            ? Colors.white
                            : (_isSearchEditing ? TVTheme.focusColor : Colors.white12),
                        width: _isSearchContainerFocused ? 2 : 1,
                      ),
                      boxShadow: _isSearchContainerFocused
                          ? [
                              BoxShadow(
                                color: TVTheme.focusColor.withOpacity(0.35),
                                blurRadius: 14,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.search_rounded,
                          size: 18,
                          color: _isSearchContainerFocused ? Colors.white : TVTheme.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _isSearchEditing
                              ? TextField(
                                  controller: _searchController,
                                  focusNode: _searchFocusNode,
                                  textInputAction: TextInputAction.search,
                                  onSubmitted: (_) {
                                    _exitSearchEditing();
                                    FocusScope.of(context).nextFocus();
                                  },
                                  onChanged: (val) => service.setSearchQuery(val),
                                  style: const TextStyle(fontSize: 14, color: Colors.white),
                                  decoration: const InputDecoration(
                                    hintText: 'Type channel name...',
                                    hintStyle: TextStyle(fontSize: 13, color: TVTheme.textMuted),
                                    border: InputBorder.none,
                                    isDense: true,
                                    contentPadding: EdgeInsets.zero,
                                  ),
                                )
                              : Text(
                                  _searchController.text.isNotEmpty
                                      ? _searchController.text
                                      : 'Search channels...',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: _searchController.text.isNotEmpty
                                        ? Colors.white
                                        : TVTheme.textMuted,
                                    fontWeight: _searchController.text.isNotEmpty
                                        ? FontWeight.w600
                                        : FontWeight.normal,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                        ),
                        if (_searchController.text.isNotEmpty)
                          GestureDetector(
                            onTap: () {
                              _searchController.clear();
                              service.setSearchQuery('');
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4),
                              child: Icon(Icons.clear_rounded, size: 16, color: TVTheme.textMuted),
                            ),
                          )
                        else if (_isSearchContainerFocused && !_isSearchEditing)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'OK',
                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),

              // Clock (Free-My-TV Launcher style)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.04),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white.withOpacity(0.08)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.schedule_rounded, size: 14, color: TVTheme.focusColor.withOpacity(0.9)),
                    const SizedBox(width: 6),
                    Text(
                      _currentTime,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: TVTheme.textPrimary,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.channelService;

    if (service.isLoading) {
      return const Scaffold(
        backgroundColor: TVTheme.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: TVTheme.focusColor),
              SizedBox(height: 16),
              Text(
                'Loading Indian News Channels...',
                style: TextStyle(color: TVTheme.textSecondary, fontSize: 16),
              ),
            ],
          ),
        ),
      );
    }

    final channels = service.filteredChannels;
    final categories = service.categoriesWithCounts;
    final activeCat = categories.firstWhere(
      (c) => c.code == service.selectedLanguage,
      orElse: () => categories.first,
    );
    final recents = service.recentChannels;
    final discoverChannels = service.discoverOnNowChannels;
    final showDiscoverRow = service.selectedLanguage == 'all' &&
        service.selectedCategory == 'all' &&
        service.searchQuery.trim().isEmpty &&
        discoverChannels.isNotEmpty;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_isSearchEditing) {
          _exitSearchEditing();
          return;
        }
        if (_searchController.text.isNotEmpty) {
          _searchController.clear();
          service.setSearchQuery('');
          return;
        }

        // If focus is in content grid or search bar, navigate back to sidebar
        // without resetting the active menu or category!
        if (_sidebarKey.currentState != null && !_sidebarKey.currentState!.hasSidebarFocus()) {
          _sidebarKey.currentState?.focusActive();
          return;
        }

        // Hierarchical Back Navigation within sidebar:
        // 1. Step back from subcategory to parent language
        if (service.selectedCategory != 'all') {
          service.selectCategory('all');
          _sidebarKey.currentState?.focusActive();
          return;
        }

        // 2. Step back from specific language to 'all'
        if (service.selectedLanguage != 'all') {
          service.selectLanguage('all');
          _sidebarKey.currentState?.focusActive();
          return;
        }

        // Double-press Back to exit app (protects against accidental TV remote exit)
        final now = DateTime.now();
        if (_lastBackPressTime == null || now.difference(_lastBackPressTime!) > const Duration(seconds: 2)) {
          _lastBackPressTime = now;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                children: [
                  Icon(Icons.exit_to_app_rounded, color: Colors.white, size: 20),
                  SizedBox(width: 10),
                  Text(
                    'Press Back again to exit ASP TV',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                ],
              ),
              backgroundColor: const Color(0xFF1B1C22),
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 2),
              margin: const EdgeInsets.only(bottom: 24, left: 100, right: 100),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: TVTheme.focusColor.withOpacity(0.6), width: 1.5),
              ),
            ),
          );
          return;
        }
        SystemNavigator.pop();
      },
      child: Scaffold(
        backgroundColor: TVTheme.background,
        body: Row(
          children: [
            // Left Navigation Rail for Remote Control (Free-My-TV Dark Theme)
            TVSidebar(
              key: _sidebarKey,
              categories: categories,
              selectedCategory: service.selectedLanguage,
              selectedGenre: service.selectedCategory,
              onCategorySelected: (catCode) {
                service.selectLanguage(catCode);
              },
              onGenreSelected: (genreCode) {
                service.selectCategory(genreCode);
              },
              onNavigateToContent: () {
                _firstCardFocusNode.requestFocus();
              },
            ),

            // Main TV Screen Area
            Expanded(
              child: Stack(
                children: [
                  // 1. Content Area (Rendered first, positioned strictly below the fixed header)
                  Positioned(
                    top: 82,
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: CustomScrollView(
                      controller: _scrollController,
                      cacheExtent: 1500,
                      clipBehavior: Clip.hardEdge,
                      slivers: [
                        if (service.selectedLanguage == 'fav' && service.searchQuery.isEmpty) ...[
                          // SECTION 1: Favorite Channels Header
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(24, 18, 24, 12),
                              child: Row(
                                children: [
                                  const Icon(Icons.star_rounded, size: 20, color: Color(0xFFF59E0B)),
                                  const SizedBox(width: 8),
                                  const Text(
                                    'Favorite Channels',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: TVTheme.textPrimary,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withOpacity(0.08),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '${service.favoriteChannels.length}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: TVTheme.focusColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          if (service.favoriteChannels.isEmpty)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.04),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: Colors.white10),
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.star_border_rounded, size: 28, color: TVTheme.textMuted),
                                      SizedBox(width: 14),
                                      Expanded(
                                        child: Text(
                                          'No favorite channels yet. Long-press OK on any channel to add it to your Favorites.',
                                          style: TextStyle(fontSize: 13, color: TVTheme.textSecondary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                              sliver: SliverGrid(
                                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 4,
                                  childAspectRatio: 1.08,
                                  crossAxisSpacing: 18,
                                  mainAxisSpacing: 18,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final channel = service.favoriteChannels[index];
                                    return TVChannelCard(
                                      channel: channel,
                                      autoFocus: index == 0,
                                      focusNode: index == 0 ? _firstCardFocusNode : null,
                                      onLeftToSidebar: index % 4 == 0 ? () => _sidebarKey.currentState?.focusActive() : null,
                                      onUpToSearch: index < 4 ? () => _searchBarContainerFocusNode.requestFocus() : null,
                                      onFocused: index < 4 ? _scrollToTop : null,
                                      onSelect: () => _openPlayer(channel, service.favoriteChannels),
                                      onToggleFavorite: () => service.toggleFavorite(channel),
                                    );
                                  },
                                  childCount: service.favoriteChannels.length,
                                ),
                              ),
                            ),

                          // SECTION 2: Recently Watched Header
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(24, 6, 24, 12),
                              child: Row(
                                children: [
                                  const Icon(Icons.history_rounded, size: 20, color: TVTheme.focusColor),
                                  const SizedBox(width: 8),
                                  const Text(
                                    'Recently Watched',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      color: TVTheme.textPrimary,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withOpacity(0.08),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    child: Text(
                                      '${recents.length}',
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                        color: TVTheme.focusColor,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),

                          if (recents.isEmpty)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.04),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: Colors.white10),
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(Icons.history_toggle_off_rounded, size: 28, color: TVTheme.textMuted),
                                      SizedBox(width: 14),
                                      Expanded(
                                        child: Text(
                                          'No recently watched channels yet. Watch any channel and it will appear here for fast access.',
                                          style: TextStyle(fontSize: 13, color: TVTheme.textSecondary),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
                              sliver: SliverGrid(
                                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 4,
                                  childAspectRatio: 1.08,
                                  crossAxisSpacing: 18,
                                  mainAxisSpacing: 18,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final channel = recents[index];
                                    return TVChannelCard(
                                      channel: channel,
                                      focusNode: (service.favoriteChannels.isEmpty && index == 0)
                                          ? _firstCardFocusNode
                                          : null,
                                      onLeftToSidebar: index % 4 == 0 ? () => _sidebarKey.currentState?.focusActive() : null,
                                      onUpToSearch: (service.favoriteChannels.isEmpty && index < 4)
                                          ? () => _searchBarContainerFocusNode.requestFocus()
                                          : null,
                                      onFocused: (service.favoriteChannels.isEmpty && index < 4) ? _scrollToTop : null,
                                      onSelect: () => _openPlayer(channel, recents),
                                      onToggleFavorite: () => service.toggleFavorite(channel),
                                    );
                                  },
                                  childCount: recents.length,
                                ),
                              ),
                            ),
                        ] else ...[
                          if (showDiscoverRow) ...[
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(24, 10, 24, 8),
                                child: Row(
                                  children: [
                                    const Icon(Icons.play_arrow_rounded, size: 20, color: TVTheme.focusColor),
                                    const SizedBox(width: 6),
                                    const Text(
                                      'Continue Watching / On Now',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                        color: TVTheme.textPrimary,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: TVTheme.focusColor.withOpacity(0.14),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: const Text(
                                        'LIVE EPG',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w800,
                                          color: TVTheme.focusColor,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            SliverToBoxAdapter(
                              child: SizedBox(
                                height: 132,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  padding: const EdgeInsets.fromLTRB(24, 2, 24, 12),
                                  itemCount: discoverChannels.length,
                                  separatorBuilder: (_, __) => const SizedBox(width: 14),
                                  itemBuilder: (context, index) {
                                    final ch = discoverChannels[index];
                                    final prog = EpgService.instance.getCurrentProgram(ch);
                                    final isRecent = recents.any((r) => r.id == ch.id);
                                    return _DiscoverOnNowCard(
                                      channel: ch,
                                      program: prog,
                                      isRecent: isRecent,
                                      autoFocus: index == 0,
                                      focusNode: index == 0 ? _firstCardFocusNode : null,
                                      onLeftToSidebar: index == 0
                                          ? () => _sidebarKey.currentState?.focusActive()
                                          : null,
                                      onUpToSearch: () => _searchBarContainerFocusNode.requestFocus(),
                                      onDownToGrid: () => _gridFirstCardFocusNode.requestFocus(),
                                      onFocused: _scrollToTop,
                                      onSelect: () => _openPlayer(ch, discoverChannels),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ],

                          // Clean channel grid
                          if (channels.isEmpty)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.tv_off_rounded, size: 64, color: TVTheme.textMuted),
                                    const SizedBox(height: 16),
                                    Text(
                                      'No channels match "${service.searchQuery}"',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 16,
                                        color: TVTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(24, 6, 24, 32),
                              sliver: SliverGrid(
                                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 4, // 4-column TV grid
                                  childAspectRatio: 1.08,
                                  crossAxisSpacing: 18,
                                  mainAxisSpacing: 18,
                                ),
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final channel = channels[index];
                                    return TVChannelCard(
                                      channel: channel,
                                      autoFocus: !showDiscoverRow && index == 0,
                                      focusNode: index == 0
                                          ? (showDiscoverRow ? _gridFirstCardFocusNode : _firstCardFocusNode)
                                          : null,
                                      onLeftToSidebar: index % 4 == 0 ? () => _sidebarKey.currentState?.focusActive() : null,
                                      onUpToSearch: index < 4
                                          ? () {
                                              if (showDiscoverRow) {
                                                _firstCardFocusNode.requestFocus();
                                              } else {
                                                _searchBarContainerFocusNode.requestFocus();
                                              }
                                            }
                                          : null,
                                      onFocused: (!showDiscoverRow && index < 4) ? _scrollToTop : null,
                                      onSelect: () => _openPlayer(channel, channels),
                                      onToggleFavorite: () => service.toggleFavorite(channel),
                                    );
                                  },
                                  childCount: channels.length,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),

                  // 2. Fixed Header (Rendered on top of the Stack)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: _buildHeader(context, activeCat, channels, recents, service),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiscoverOnNowCard extends StatefulWidget {
  final Channel channel;
  final EpgProgram? program;
  final bool isRecent;
  final bool autoFocus;
  final FocusNode? focusNode;
  final VoidCallback? onLeftToSidebar;
  final VoidCallback? onUpToSearch;
  final VoidCallback? onDownToGrid;
  final VoidCallback? onFocused;
  final VoidCallback onSelect;

  const _DiscoverOnNowCard({
    required this.channel,
    required this.program,
    required this.isRecent,
    required this.autoFocus,
    this.focusNode,
    this.onLeftToSidebar,
    this.onUpToSearch,
    this.onDownToGrid,
    this.onFocused,
    required this.onSelect,
  });

  @override
  State<_DiscoverOnNowCard> createState() => _DiscoverOnNowCardState();
}

class _DiscoverOnNowCardState extends State<_DiscoverOnNowCard> {
  late final FocusNode _node;
  bool _isFocused = false;

  @override
  void initState() {
    super.initState();
    _node = widget.focusNode ?? FocusNode(debugLabel: 'Discover_${widget.channel.id}');
    _node.addListener(_onFocusChanged);
  }

  void _onFocusChanged() {
    if (mounted && _isFocused != _node.hasFocus) {
      setState(() => _isFocused = _node.hasFocus);
      if (_node.hasFocus) widget.onFocused?.call();
    }
  }

  @override
  void dispose() {
    _node.removeListener(_onFocusChanged);
    if (widget.focusNode == null) _node.dispose();
    super.dispose();
  }

  bool _isSelectKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA ||
        key.keyId == 0x00100000017 ||
        key.keyId == 0x00100000042;
  }

  @override
  Widget build(BuildContext context) {
    final prog = widget.program;
    final progress = prog?.progress ?? 0.0;

    return Focus(
      focusNode: _node,
      autofocus: widget.autoFocus,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowLeft && widget.onLeftToSidebar != null) {
          widget.onLeftToSidebar!();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp && widget.onUpToSearch != null) {
          widget.onUpToSearch!();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown && widget.onDownToGrid != null) {
          widget.onDownToGrid!();
          return KeyEventResult.handled;
        }
        if (_isSelectKey(key)) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedScale(
          scale: _isFocused ? 1.03 : 1.0,
          duration: const Duration(milliseconds: 150),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            width: 268,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: _isFocused
                    ? [const Color(0xFF2E303A), const Color(0xFF22242D)]
                    : [const Color(0xFF1E2027), const Color(0xFF14151B)],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: _isFocused ? Colors.white : Colors.white.withOpacity(0.08),
                width: _isFocused ? 2.2 : 1.0,
              ),
              boxShadow: _isFocused
                  ? [
                      BoxShadow(
                        color: TVTheme.focusColor.withOpacity(0.35),
                        blurRadius: 14,
                      ),
                    ]
                  : null,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 32,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacity(0.35),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.white.withOpacity(0.06)),
                      ),
                      child: widget.channel.logo.isEmpty
                          ? const Icon(Icons.live_tv_rounded, size: 18, color: TVTheme.focusColor)
                          : widget.channel.logo.startsWith('assets/')
                              ? Image.asset(widget.channel.logo, fit: BoxFit.contain)
                              : CachedNetworkImage(
                                  imageUrl: widget.channel.logo,
                                  fit: BoxFit.contain,
                                  memCacheWidth: 200,
                                  errorWidget: (_, __, ___) => const Icon(
                                    Icons.live_tv_rounded,
                                    size: 18,
                                    color: TVTheme.focusColor,
                                  ),
                                ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.channel.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          Text(
                            widget.isRecent ? 'Recently Watched' : widget.channel.languageName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 10,
                              color: TVTheme.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: TVTheme.liveGreen.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: const BoxDecoration(
                              color: TVTheme.liveGreen,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Text(
                            'LIVE',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: TVTheme.liveGreen,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Text(
                  prog != null ? prog.title : 'Live Broadcast',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _isFocused ? Colors.white : TVTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    minHeight: 3.5,
                    value: prog != null ? progress : 1.0,
                    backgroundColor: Colors.white12,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      prog != null ? TVTheme.focusColor : TVTheme.liveGreen.withOpacity(0.75),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  prog != null ? prog.timeFormatted : '24/7 Live Stream',
                  style: const TextStyle(
                    fontSize: 10,
                    color: TVTheme.textMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

