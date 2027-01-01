import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/channel.dart';
import '../services/channel_service.dart';
import '../theme/tv_theme.dart';
import '../services/epg_service.dart';
import '../widgets/tv_quick_guide.dart';

enum VideoScaleMode { stretch, fit, zoom }

class TVPlayerScreen extends StatefulWidget {
  final Channel initialChannel;
  final List<Channel> playlist;
  final ChannelService channelService;

  const TVPlayerScreen({
    Key? key,
    required this.initialChannel,
    required this.playlist,
    required this.channelService,
  }) : super(key: key);

  @override
  State<TVPlayerScreen> createState() => _TVPlayerScreenState();
}

class _TVPlayerScreenState extends State<TVPlayerScreen> {
  late Channel _currentChannel;
  int _currentStreamIndex = 0;
  int _streamAttemptId = 0;
  VideoPlayerController? _controller;
  bool _isLoading = true;
  bool _isBufferingMidPlayback = false;
  bool _hasError = false;
  String _errorMessage = '';

  static const int _initTimeoutSeconds = 25;
  int _loadingElapsedSeconds = 0;
  Timer? _loadingTicker;

  bool _showOsd = true;
  Timer? _osdTimer;
  bool _showQuickGuide = false;
  bool _showBottomBar = false;
  int _focusedControlIndex = 0;
  Timer? _bottomBarTimer;
  Channel? _previousChannel;

  VideoScaleMode _scaleMode = VideoScaleMode.stretch;
  String _hudMessage = '';
  Timer? _hudTimer;
  Timer? _initTimeoutTimer;

  final FocusNode _focusNode = FocusNode();
  final FocusNode _retryFocusNode = FocusNode(debugLabel: 'RetryStreamFocus');
  final FocusNode _nextChannelFocusNode = FocusNode(debugLabel: 'NextChannelFocus');
  final ScrollController _controlBarScrollController = ScrollController();
  final Map<int, GlobalKey> _controlItemKeys = {};
  int _errorButtonIndex = 0;

  @override
  void initState() {
    super.initState();
    _currentChannel = widget.initialChannel;
    _loadScaleModePreference();
    _playChannel(_currentChannel, isInitial: true);
  }

  void _loadScaleModePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final modeIdx = prefs.getInt('asp_tv_scale_mode') ?? 0; // Default: stretch
      if (mounted) {
        setState(() {
          _scaleMode = VideoScaleMode.values[modeIdx.clamp(0, VideoScaleMode.values.length - 1)];
        });
      }
    } catch (_) {}
  }

  void _saveScaleModePreference() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt('asp_tv_scale_mode', _scaleMode.index);
    } catch (_) {}
  }

  void _playChannel(Channel channel, {bool isInitial = false}) {
    _initTimeoutTimer?.cancel();
    _stopLoadingTicker();
    if (!isInitial && _currentChannel.id != channel.id) {
      _previousChannel = _currentChannel;
    }
    _currentChannel = channel;
    _currentStreamIndex = 0;
    _currentAudioIndex = 0;
    widget.channelService.recordWatchedChannel(channel);
    _startStream();
  }

  void _recallPreviousChannel() {
    if (_previousChannel != null) {
      final prev = _previousChannel!;
      _triggerHud('Recalled ${prev.name}');
      _playChannel(prev);
    } else {
      _triggerHud('No previous channel to recall');
    }
  }

  void _scheduleBottomBarHide() {
    _bottomBarTimer?.cancel();
    _bottomBarTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && _showBottomBar) {
        setState(() {
          _showBottomBar = false;
        });
        _scheduleOsdHide();
      }
    });
  }

  bool _isPrivateHost(String host) {
    final lower = host.toLowerCase();
    if (lower == 'localhost' ||
        lower == '127.0.0.1' ||
        lower == '::1' ||
        lower.endsWith('.local')) {
      return true;
    }
    final parts = lower.split('.');
    if (parts.length == 4) {
      final octets = parts.map(int.tryParse).toList();
      if (octets.every((o) => o != null && o >= 0 && o <= 255)) {
        final a = octets[0]!;
        final b = octets[1]!;
        if (a == 10) return true; // 10.0.0.0/8
        if (a == 127) return true; // 127.0.0.0/8
        if (a == 192 && b == 168) return true; // 192.168.0.0/16
        if (a == 172 && b >= 16 && b <= 31) return true; // 172.16.0.0/12
        if (a == 100 && b >= 64 && b <= 127) return true; // 100.64.0.0/10
      }
    }
    return false;
  }

  Future<bool> _canReachLocalHost(Uri uri) async {
    try {
      final port = uri.hasPort ? uri.port : (uri.scheme == 'https' ? 443 : 80);
      final socket = await Socket.connect(
        uri.host,
        port,
        timeout: const Duration(milliseconds: 1200),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  void _startLoadingTicker() {
    _loadingTicker?.cancel();
    _loadingElapsedSeconds = 0;
    _loadingTicker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_isLoading) {
        timer.cancel();
        return;
      }
      setState(() {
        _loadingElapsedSeconds++;
      });
    });
  }

  void _stopLoadingTicker() {
    _loadingTicker?.cancel();
    _loadingTicker = null;
  }

  void _startStream() async {
    final attemptId = ++_streamAttemptId;
    _initTimeoutTimer?.cancel();
    _stopLoadingTicker();
    _controller?.removeListener(_checkStreamHealth);
    _controller?.dispose();
    _controller = null;

    if (_currentChannel.streams.isEmpty) {
      setState(() {
        _isLoading = false;
        _isBufferingMidPlayback = false;
        _hasError = true;
        _errorButtonIndex = 0;
        _errorMessage = 'No stream URL available for this channel';
      });
      _scheduleOsdHide();
      return;
    }

    if (_currentStreamIndex >= _currentChannel.streams.length) {
      _currentStreamIndex = 0;
    }

    final streamUrl = _currentChannel.streams[_currentStreamIndex].trim();
    late final Uri uri;
    try {
      uri = Uri.parse(streamUrl);
      if (!uri.hasScheme || uri.host.isEmpty) {
        throw const FormatException('Invalid stream URL');
      }
    } catch (e) {
      _handleStreamFailure('Invalid URL: $e');
      return;
    }
    final isLocal = _isPrivateHost(uri.host);

    setState(() {
      _isLoading = true;
      _isBufferingMidPlayback = false;
      _hasError = false;
      _errorMessage = '';
      _loadingElapsedSeconds = 0;
      _showOsd = true;
    });

    _startLoadingTicker();
    _scheduleOsdHide();

    // Fast pre-check for local/Tailscale hosts when fallback mirrors exist
    if (isLocal && _currentChannel.streams.length > 1) {
      final reachable = await _canReachLocalHost(uri);
      if (!mounted || attemptId != _streamAttemptId) return;
      if (!reachable) {
        _handleStreamFailure('Local host unreachable');
        return;
      }
    }

    // Configure VideoPlayerController with HLS format hint & TV User-Agent
    final isHls = streamUrl.toLowerCase().contains('.m3u8');
    final controller = VideoPlayerController.networkUrl(
      uri,
      formatHint: isHls ? VideoFormat.hls : null,
      httpHeaders: isLocal
          ? const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 12; Android TV; Build/STT2.220920.015) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
              'Accept': '*/*',
            }
          : const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 12; Android TV; Build/STT2.220920.015) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
              'Accept': '*/*',
              'Origin': 'https://www.google.com',
              'Referer': 'https://www.google.com/',
            },
    );

    _controller = controller;

    // Timeout guard: failover automatically if connection hangs (> 25 seconds)
    _initTimeoutTimer = Timer(const Duration(seconds: _initTimeoutSeconds), () {
      if (mounted && _controller == controller && _isLoading) {
        _handleStreamFailure('Connection timed out');
      }
    });

    controller.initialize().then((_) {
      if (!mounted || _controller != controller) return;
      _initTimeoutTimer?.cancel();
      _stopLoadingTicker();
      setState(() {
        _isLoading = false;
        _isBufferingMidPlayback = false;
        _hasError = false;
        // Smart promotion: promote working fallback stream to primary (index 0)
        if (_currentStreamIndex > 0 && _currentStreamIndex < _currentChannel.streams.length) {
          final workingStream = _currentChannel.streams.removeAt(_currentStreamIndex);
          _currentChannel.streams.insert(0, workingStream);
          _currentStreamIndex = 0;
        }
      });
      controller.play();
      controller.addListener(_checkStreamHealth);
    }).catchError((error) {
      if (!mounted || _controller != controller) return;
      _initTimeoutTimer?.cancel();
      _stopLoadingTicker();
      _handleStreamFailure('Connection error: $error');
    });
  }

  void _checkStreamHealth() {
    final c = _controller;
    if (c == null || !mounted) return;
    if (c.value.hasError && !_hasError) {
      _handleStreamFailure(c.value.errorDescription ?? 'Playback error');
      return;
    }
    final buffering = c.value.isBuffering && !_isLoading && !_hasError;
    if (buffering != _isBufferingMidPlayback) {
      setState(() {
        _isBufferingMidPlayback = buffering;
      });
    }
  }

  void _handleStreamFailure(String errorDetail) {
    _initTimeoutTimer?.cancel();
    _stopLoadingTicker();

    // Attempt next stream mirror automatically
    if (_currentStreamIndex + 1 < _currentChannel.streams.length) {
      final nextIdx = _currentStreamIndex + 1;
      final total = _currentChannel.streams.length;
      _triggerHud('Stream failed • Auto-switching to mirror ${nextIdx + 1}/$total...');
      setState(() {
        _currentStreamIndex = nextIdx;
      });
      _startStream();
    } else {
      setState(() {
        _isLoading = false;
        _isBufferingMidPlayback = false;
        _hasError = true;
        _errorButtonIndex = 0;
        _errorMessage = 'Stream unavailable (${_currentChannel.streams.length} mirror${_currentChannel.streams.length > 1 ? 's' : ''} tried).';
        _showOsd = true;
      });
    }
  }

  void _retryStream() {
    setState(() {
      _currentStreamIndex = 0;
    });
    _focusNode.requestFocus();
    _startStream();
  }

  void _scrollControlIntoView(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_showBottomBar) return;
      final ctx = _controlItemKeys[index]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          alignment: 0.5,
        );
      }
    });
  }

  void _cycleStreamMirror() {
    if (_currentChannel.streams.length > 1) {
      setState(() {
        _currentStreamIndex = (_currentStreamIndex + 1) % _currentChannel.streams.length;
      });
      _startStream();
    }
  }

  void _cycleScaleMode() {
    setState(() {
      switch (_scaleMode) {
        case VideoScaleMode.stretch:
          _scaleMode = VideoScaleMode.fit;
          break;
        case VideoScaleMode.fit:
          _scaleMode = VideoScaleMode.zoom;
          break;
        case VideoScaleMode.zoom:
          _scaleMode = VideoScaleMode.stretch;
          break;
      }
      _showOsd = true;
    });
    _triggerHud('Display: ${_getScaleModeLabel()}');
    _scheduleOsdHide();
    _saveScaleModePreference();
  }

  void _triggerHud(String message) {
    _hudTimer?.cancel();
    setState(() {
      _hudMessage = message;
    });
    _hudTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() {
          _hudMessage = '';
        });
      }
    });
  }

  String _getScaleModeLabel() {
    switch (_scaleMode) {
      case VideoScaleMode.stretch:
        return 'Stretch (Full Screen)';
      case VideoScaleMode.fit:
        return 'Fit (Original 16:9)';
      case VideoScaleMode.zoom:
        return 'Zoom (Crop)';
    }
  }

  IconData _getScaleModeIcon() {
    switch (_scaleMode) {
      case VideoScaleMode.stretch:
        return Icons.aspect_ratio_rounded;
      case VideoScaleMode.fit:
        return Icons.fit_screen_rounded;
      case VideoScaleMode.zoom:
        return Icons.zoom_out_map_rounded;
    }
  }

  void _scheduleOsdHide() {
    _osdTimer?.cancel();
    _osdTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_hasError && !_showQuickGuide && !_showBottomBar) {
        setState(() {
          _showOsd = false;
        });
      }
    });
  }

  void _nextChannel() {
    final idx = widget.playlist.indexWhere((c) => c.id == _currentChannel.id);
    if (idx != -1 && widget.playlist.isNotEmpty) {
      final nextIdx = (idx + 1) % widget.playlist.length;
      _playChannel(widget.playlist[nextIdx]);
    }
  }

  void _prevChannel() {
    final idx = widget.playlist.indexWhere((c) => c.id == _currentChannel.id);
    if (idx != -1 && widget.playlist.isNotEmpty) {
      final prevIdx = (idx - 1 + widget.playlist.length) % widget.playlist.length;
      _playChannel(widget.playlist[prevIdx]);
    }
  }

  bool _isSelectKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.gameButtonA ||
        key.keyId == 0x00100000017 || // KEYCODE_DPAD_CENTER
        key.keyId == 0x00100000042 || // KEYCODE_ENTER
        key.keyLabel.toLowerCase() == 'select' ||
        key.keyLabel.toLowerCase() == 'enter';
  }

  bool _isBackKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key.keyId == 0x00100000004; // KEYCODE_BACK
  }

  int _currentAudioIndex = 0;

  void _cycleAudioLanguage() {
    final audios = _currentChannel.audioLanguages;
    if (audios.isEmpty) return;
    setState(() {
      _currentAudioIndex = (_currentAudioIndex + 1) % audios.length;
    });
    final selectedAudio = audios[_currentAudioIndex];
    _triggerHud('Audio: $selectedAudio');
    _scheduleOsdHide();
  }

  List<_PlayerControlItem> _getControlItems() {
    final audios = _currentChannel.audioLanguages;
    final currentAudio = audios.isNotEmpty
        ? audios[_currentAudioIndex % audios.length]
        : 'Default';

    return [
      _PlayerControlItem(
        icon: Icons.format_list_bulleted_rounded,
        label: 'Guide',
        onTap: () {
          setState(() {
            _showBottomBar = false;
            _showQuickGuide = true;
            _showOsd = true;
          });
        },
      ),
      _PlayerControlItem(
        icon: Icons.history_rounded,
        label: _previousChannel != null ? 'Recall CH' : 'Recall',
        onTap: _recallPreviousChannel,
      ),
      _PlayerControlItem(
        icon: Icons.audiotrack_rounded,
        label: 'Audio: $currentAudio',
        isHighlighted: audios.length > 1,
        onTap: _cycleAudioLanguage,
      ),
      _PlayerControlItem(
        icon: _getScaleModeIcon(),
        label: _getScaleModeLabel(),
        isHighlighted: _scaleMode == VideoScaleMode.stretch,
        onTap: _cycleScaleMode,
      ),
      if (_currentChannel.streams.length > 1)
        _PlayerControlItem(
          icon: Icons.alt_route_rounded,
          label: 'Stream ${_currentStreamIndex + 1}/${_currentChannel.streams.length}',
          onTap: _cycleStreamMirror,
        ),
      _PlayerControlItem(
        icon: _currentChannel.isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
        label: _currentChannel.isFavorite ? 'Favorited' : 'Favorite',
        isHighlighted: _currentChannel.isFavorite,
        onTap: () {
          widget.channelService.toggleFavorite(_currentChannel);
          setState(() {});
        },
      ),
      _PlayerControlItem(
        icon: Icons.refresh_rounded,
        label: 'Reload',
        onTap: () {
          _startStream();
          _triggerHud('Reloading stream...');
        },
      ),
      _PlayerControlItem(
        icon: Icons.arrow_back_rounded,
        label: 'Exit',
        onTap: () {
          Navigator.of(context).pop();
        },
      ),
    ];
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final key = event.logicalKey;

    // Detect Channel Up (CH+ / PageUp / ArrowUp / keycode 166)
    final isChannelUp = key == LogicalKeyboardKey.channelUp ||
        key == LogicalKeyboardKey.pageUp ||
        key.keyId == 0x001000000a6 || // KEYCODE_CHANNEL_UP
        key.keyLabel.toLowerCase().contains('channel up');

    // Detect Channel Down (CH- / PageDown / ArrowDown / keycode 167)
    final isChannelDown = key == LogicalKeyboardKey.channelDown ||
        key == LogicalKeyboardKey.pageDown ||
        key.keyId == 0x001000000a7 || // KEYCODE_CHANNEL_DOWN
        key.keyLabel.toLowerCase().contains('channel down');

    // 1. When Quick Guide Side Drawer is Open
    if (_showQuickGuide) {
      if (_isBackKey(key) || key == LogicalKeyboardKey.arrowLeft) {
        setState(() {
          _showQuickGuide = false;
        });
        _focusNode.requestFocus();
        _scheduleOsdHide();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // 1b. When Stream Error Screen is Shown
    if (_hasError) {
      if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight) {
        setState(() {
          _errorButtonIndex = _errorButtonIndex == 0 ? 1 : 0;
        });
        if (_errorButtonIndex == 0) {
          _retryFocusNode.requestFocus();
        } else {
          _nextChannelFocusNode.requestFocus();
        }
        return KeyEventResult.handled;
      }

      if (_isSelectKey(key)) {
        if (_errorButtonIndex == 0) {
          _retryStream();
        } else {
          _focusNode.requestFocus();
          _nextChannel();
        }
        return KeyEventResult.handled;
      }

      if (isChannelUp) {
        _focusNode.requestFocus();
        _nextChannel();
        return KeyEventResult.handled;
      }

      if (isChannelDown) {
        _focusNode.requestFocus();
        _prevChannel();
        return KeyEventResult.handled;
      }

      if (_isBackKey(key)) {
        Navigator.of(context).pop();
        return KeyEventResult.handled;
      }

      return KeyEventResult.handled;
    }

    // 2. When Bottom Controls Bar is Open
    if (_showBottomBar) {
      final items = _getControlItems();

      if (key == LogicalKeyboardKey.arrowLeft) {
        setState(() {
          _focusedControlIndex = (_focusedControlIndex - 1 + items.length) % items.length;
        });
        _scrollControlIntoView(_focusedControlIndex);
        _scheduleBottomBarHide();
        return KeyEventResult.handled;
      }

      if (key == LogicalKeyboardKey.arrowRight) {
        setState(() {
          _focusedControlIndex = (_focusedControlIndex + 1) % items.length;
        });
        _scrollControlIntoView(_focusedControlIndex);
        _scheduleBottomBarHide();
        return KeyEventResult.handled;
      }

      if (_isSelectKey(key)) {
        if (_focusedControlIndex >= 0 && _focusedControlIndex < items.length) {
          items[_focusedControlIndex].onTap();
          if (_showBottomBar) {
            _scheduleBottomBarHide();
          }
        }
        return KeyEventResult.handled;
      }

      if (key == LogicalKeyboardKey.arrowUp || _isBackKey(key)) {
        setState(() {
          _showBottomBar = false;
        });
        _scheduleOsdHide();
        return KeyEventResult.handled;
      }

      return KeyEventResult.handled;
    }

    // 3. Normal Clean Video Watching Mode
    if (isChannelUp) {
      _nextChannel();
      return KeyEventResult.handled;
    }

    if (isChannelDown) {
      _prevChannel();
      return KeyEventResult.handled;
    }

    // D-pad Down: Open Bottom Control Bar
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _showBottomBar = true;
        _showOsd = true;
        _focusedControlIndex = 0;
      });
      _scrollControlIntoView(0);
      _scheduleBottomBarHide();
      return KeyEventResult.handled;
    }

    // Select / OK: Open Side Quick Channel Guide
    if (_isSelectKey(key)) {
      setState(() {
        _showQuickGuide = true;
        _showOsd = true;
      });
      return KeyEventResult.handled;
    }

    // Back: Return to Channel Guide Home Screen
    if (_isBackKey(key)) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _initTimeoutTimer?.cancel();
    _stopLoadingTicker();
    _osdTimer?.cancel();
    _hudTimer?.cancel();
    _bottomBarTimer?.cancel();
    _controller?.removeListener(_checkStreamHealth);
    _controller?.dispose();
    _focusNode.dispose();
    _retryFocusNode.dispose();
    _nextChannelFocusNode.dispose();
    _controlBarScrollController.dispose();
    super.dispose();
  }

  Widget _buildVideo() {
    final c = _controller;
    if (c == null || !c.value.isInitialized) {
      return const SizedBox.shrink();
    }

    final videoWidth = c.value.size.width > 0 ? c.value.size.width : 16.0;
    final videoHeight = c.value.size.height > 0 ? c.value.size.height : 9.0;
    final aspectRatio = c.value.aspectRatio > 0 ? c.value.aspectRatio : 16 / 9;

    switch (_scaleMode) {
      case VideoScaleMode.stretch:
        // Stretch video to fit full 16:9 screen edge-to-edge
        return SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(
              width: videoWidth,
              height: videoHeight,
              child: VideoPlayer(c),
            ),
          ),
        );
      case VideoScaleMode.zoom:
        // Fill screen preserving aspect ratio (crop edges)
        return SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(
              width: videoWidth,
              height: videoHeight,
              child: VideoPlayer(c),
            ),
          ),
        );
      case VideoScaleMode.fit:
      default:
        // Preserve native broadcast aspect ratio
        return Center(
          child: AspectRatio(
            aspectRatio: aspectRatio,
            child: VideoPlayer(c),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final rawChannelIndex = widget.playlist.indexWhere((c) => c.id == _currentChannel.id);
    final channelLabel = rawChannelIndex == -1
        ? 'CH --'
        : 'CH ${(rawChannelIndex + 1).toString().padLeft(2, '0')}';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_showQuickGuide) {
          setState(() {
            _showQuickGuide = false;
          });
          _focusNode.requestFocus();
          _scheduleOsdHide();
          return;
        }
        if (_showBottomBar) {
          setState(() {
            _showBottomBar = false;
          });
          _scheduleOsdHide();
          return;
        }
        Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
      body: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: GestureDetector(
          onTap: () {
            if (_showBottomBar) {
              _bottomBarTimer?.cancel();
              setState(() {
                _showOsd = false;
                _showBottomBar = false;
              });
              return;
            }
            setState(() {
              _showOsd = !_showOsd;
            });
            if (_showOsd) _scheduleOsdHide();
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. Fullscreen Video with Stretch & Fit support
              _buildVideo(),

              // 2. Netflix / Prime Video Style Loading Overlay
              if (_isLoading)
                Container(
                  color: Colors.black87,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_currentChannel.logo.isNotEmpty)
                          Container(
                            width: 150,
                            height: 92,
                            padding: const EdgeInsets.all(12),
                            margin: const EdgeInsets.only(bottom: 18),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.08),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: Colors.white.withOpacity(0.14),
                              ),
                            ),
                            child: _currentChannel.logo.startsWith('assets/')
                                ? Image.asset(
                                    _currentChannel.logo,
                                    fit: BoxFit.contain,
                                    errorBuilder: (context, error, stackTrace) =>
                                        const Icon(
                                      Icons.live_tv_rounded,
                                      size: 42,
                                      color: Colors.white70,
                                    ),
                                  )
                                : CachedNetworkImage(
                                    imageUrl: _currentChannel.logo,
                                    fit: BoxFit.contain,
                                    httpHeaders: const {
                                      'User-Agent':
                                          'Mozilla/5.0 (Linux; Android 12; Android TV; Build/STT2.220920.015) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
                                    },
                                    errorWidget: (context, url, error) =>
                                        const Icon(
                                      Icons.live_tv_rounded,
                                      size: 42,
                                      color: Colors.white70,
                                    ),
                                  ),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(
                            _currentChannel.name,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 22,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        const SizedBox(
                          width: 30,
                          height: 30,
                          child: CircularProgressIndicator(
                            strokeWidth: 3,
                            color: TVTheme.focusColor,
                          ),
                        ),
                        const SizedBox(height: 18),
                        SizedBox(
                          width: 240,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              minHeight: 4,
                              value: (_loadingElapsedSeconds / _initTimeoutSeconds)
                                  .clamp(0.06, 0.95),
                              backgroundColor: Colors.white12,
                              valueColor: const AlwaysStoppedAnimation<Color>(
                                TVTheme.focusColor,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          _loadingElapsedSeconds < 4
                              ? 'Connecting to stream...'
                              : _loadingElapsedSeconds < 12
                                  ? 'Please wait... Buffering live stream (${_loadingElapsedSeconds}s)'
                                  : 'Please wait... Taking a little longer than usual (${_loadingElapsedSeconds}s)',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.85),
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // 2b. Subtle Mid-Playback Re-buffering Indicator
              if (!_isLoading && !_hasError && _isBufferingMidPlayback)
                Center(
                  child: Container(
                    width: 68,
                    height: 68,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacity(0.55),
                      shape: BoxShape.circle,
                    ),
                    child: const CircularProgressIndicator(
                      strokeWidth: 3.2,
                      color: TVTheme.focusColor,
                    ),
                  ),
                ),

              // 3. Stream Error State
              if (_hasError)
                Container(
                  color: Colors.black87,
                  padding: const EdgeInsets.all(32),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.signal_wifi_connected_no_internet_4,
                            size: 64, color: TVTheme.accentRed),
                        const SizedBox(height: 16),
                        Text(
                          _currentChannel.name,
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _errorMessage,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 16,
                            color: TVTheme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ElevatedButton.icon(
                              focusNode: _retryFocusNode,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: TVTheme.focusColor,
                                foregroundColor: Colors.black,
                                side: _errorButtonIndex == 0
                                    ? const BorderSide(color: Colors.white, width: 2.5)
                                    : BorderSide.none,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 20, vertical: 12),
                              ),
                              icon: const Icon(Icons.refresh),
                              label: const Text('Retry Stream'),
                              onPressed: _retryStream,
                            ),
                            const SizedBox(width: 16),
                            OutlinedButton.icon(
                              focusNode: _nextChannelFocusNode,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: _errorButtonIndex == 1
                                    ? Colors.black
                                    : Colors.white,
                                backgroundColor: _errorButtonIndex == 1
                                    ? TVTheme.focusColor
                                    : Colors.transparent,
                                side: _errorButtonIndex == 1
                                    ? const BorderSide(color: Colors.white, width: 2.5)
                                    : const BorderSide(color: Colors.white24),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 20, vertical: 12),
                              ),
                              icon: const Icon(Icons.skip_next),
                              label: const Text('Next Channel'),
                              onPressed: () {
                                _focusNode.requestFocus();
                                _nextChannel();
                              },
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),

              // 4. Leanback TV Player OSD & Bottom Controls Menu
              if (!_isLoading && !_hasError && (_showOsd || _showBottomBar))
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(28, 18, 28, 22),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Colors.transparent, Colors.black87, Colors.black],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black87,
                          blurRadius: 20,
                          offset: Offset(0, 8),
                        )
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Top Info Row: Channel Details & TV Remote Hints
                        Row(
                          children: [
                            // Channel Number
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                color: TVTheme.focusColor.withOpacity(0.2),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(color: TVTheme.focusColor),
                              ),
                              child: Text(
                                channelLabel,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: TVTheme.focusColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 16),

                            // Channel Logo
                            if (_currentChannel.logo.isNotEmpty)
                              SizedBox(
                                width: 44,
                                height: 44,
                                child: _currentChannel.logo.startsWith('assets/')
                                    ? Image.asset(
                                        _currentChannel.logo,
                                        fit: BoxFit.contain,
                                        errorBuilder: (context, error, stackTrace) => Container(
                                          decoration: BoxDecoration(
                                            color: Colors.white.withOpacity(0.08),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: const Icon(Icons.live_tv_rounded, size: 26, color: TVTheme.focusColor),
                                        ),
                                      )
                                    : CachedNetworkImage(
                                        imageUrl: _currentChannel.logo,
                                        fit: BoxFit.contain,
                                        httpHeaders: const {
                                          'User-Agent':
                                              'Mozilla/5.0 (Linux; Android 12; Android TV; Build/STT2.220920.015) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
                                        },
                                        errorWidget: (context, url, error) => Container(
                                          decoration: BoxDecoration(
                                            color: Colors.white.withOpacity(0.08),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: const Icon(Icons.live_tv_rounded, size: 26, color: TVTheme.focusColor),
                                        ),
                                      ),
                              ),
                            const SizedBox(width: 14),

                            // Channel Title & Metadata
                            Expanded(
                              child: Builder(
                                builder: (context) {
                                  final liveProgram =
                                      EpgService.instance.getCurrentProgram(_currentChannel);
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _currentChannel.name,
                                        style: const TextStyle(
                                          fontSize: 19,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFC62828),
                                              borderRadius: BorderRadius.circular(4),
                                            ),
                                            child: const Text(
                                              'LIVE',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            _currentChannel.languageName,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: TVTheme.textSecondary,
                                            ),
                                          ),
                                          if (_currentChannel.streams.length > 1) ...[
                                            const SizedBox(width: 8),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 5, vertical: 1.5),
                                              decoration: BoxDecoration(
                                                color: Colors.white12,
                                                borderRadius: BorderRadius.circular(4),
                                                border: Border.all(
                                                    color: Colors.white24, width: 0.8),
                                              ),
                                              child: Text(
                                                'SRC ${_currentStreamIndex + 1}/${_currentChannel.streams.length}',
                                                style: const TextStyle(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                  color: Colors.white70,
                                                ),
                                              ),
                                            ),
                                          ],
                                          if (liveProgram != null) ...[
                                            const SizedBox(width: 10),
                                            Flexible(
                                              child: Text(
                                                '•  ${liveProgram.title}',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                  color: TVTheme.focusColor,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              '(${liveProgram.timeFormatted})',
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: TVTheme.textMuted,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ],
                        ),

                        // Internal Menu: Focusable & Clickable Player Controls
                        if (_showBottomBar) ...[
                          const SizedBox(height: 14),
                          SingleChildScrollView(
                            controller: _controlBarScrollController,
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                for (int i = 0; i < _getControlItems().length; i++)
                                  KeyedSubtree(
                                    key: _controlItemKeys.putIfAbsent(i, () => GlobalKey()),
                                    child: _buildControlButton(
                                      _getControlItems()[i],
                                      isFocused: _focusedControlIndex == i,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

              // 5. Top-Left Touch Back Button (on top of loading/error overlays)
              if (_showOsd || _hasError)
                Positioned(
                  top: 28,
                  left: 28,
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(24),
                      onTap: () => Navigator.of(context).pop(),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.65),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(color: Colors.white24, width: 1.2),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.4),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.arrow_back_rounded, color: Colors.white, size: 22),
                            SizedBox(width: 8),
                            Text(
                              'Guide',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),

              // 5b. HUD Banner for Aspect Ratio / Mode changes (on top of loading/error overlays)
              if (_hudMessage.isNotEmpty)
                Positioned(
                  top: 36,
                  right: 36,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black87,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: TVTheme.focusColor, width: 1.5),
                      boxShadow: [
                        BoxShadow(
                          color: TVTheme.focusColor.withOpacity(0.3),
                          blurRadius: 12,
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(_getScaleModeIcon(), color: TVTheme.focusColor, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          _hudMessage,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // 6. Quick Channel Guide Drawer Overlay (Side Sheet)
              if (_showQuickGuide)
                Positioned(
                  top: 0,
                  bottom: 0,
                  right: 0,
                  child: TVQuickGuide(
                    playlist: widget.playlist,
                    currentChannel: _currentChannel,
                    onChannelSelected: (ch) {
                      setState(() {
                        _showQuickGuide = false;
                      });
                      _focusNode.requestFocus();
                      _playChannel(ch);
                    },
                    onClose: () {
                      setState(() {
                        _showQuickGuide = false;
                      });
                      _focusNode.requestFocus();
                      _scheduleOsdHide();
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

  Widget _buildControlButton(_PlayerControlItem item, {required bool isFocused}) {
    return GestureDetector(
      onTap: item.onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.only(right: 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: isFocused
              ? TVTheme.focusColor
              : (item.isHighlighted
                  ? TVTheme.focusColor.withOpacity(0.2)
                  : Colors.white.withOpacity(0.1)),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isFocused
                ? Colors.white
                : (item.isHighlighted
                    ? TVTheme.focusColor.withOpacity(0.5)
                    : Colors.white.withOpacity(0.15)),
            width: isFocused ? 2 : 1,
          ),
          boxShadow: isFocused
              ? [
                  BoxShadow(
                    color: TVTheme.focusColor.withOpacity(0.4),
                    blurRadius: 10,
                    offset: const Offset(0, 2),
                  )
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              item.icon,
              size: 16,
              color: isFocused ? Colors.black87 : Colors.white,
            ),
            const SizedBox(width: 8),
            Text(
              item.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: isFocused ? FontWeight.bold : FontWeight.w600,
                color: isFocused ? Colors.black87 : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlayerControlItem {
  final IconData icon;
  final String label;
  final bool isHighlighted;
  final VoidCallback onTap;

  _PlayerControlItem({
    required this.icon,
    required this.label,
    this.isHighlighted = false,
    required this.onTap,
  });
}
