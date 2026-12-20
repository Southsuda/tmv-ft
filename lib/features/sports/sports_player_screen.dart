import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../app/theme.dart';
import '../../core/ad_shield.dart';
import '../../core/media/player_surface.dart';
import '../../core/media/stream_proxy_server.dart';
import '../../core/providers.dart';
import '../../core/screen_orientation.dart';
import '../../models/sports/sports_models.dart';
import '../../services/cast/cast_service.dart';
import '../../services/display_channel.dart';
import '../../services/sports/rb_web_player.dart';
import '../../services/sports/rblive_proxy.dart';
import '../../services/sports/streamed_proxy.dart';
import '../../services/tv_channel.dart';
import '../../shared/logger.dart';
import '../player/streamed_embed.dart';
import '../player/widgets/cast_sheet.dart';
import '../player/widgets/player_brightness_slider.dart';
import 'sports_embed_autoplay.dart';

bool _isSportsBiteHls(String url) {
  final lower = url.toLowerCase();
  return lower.contains('sportsbite.org/k/') ||
      lower.contains('sportsbite.org/v/');
}

enum _FitMode {
  fit('Fit', BoxFit.contain),
  fill('Fill', BoxFit.cover),
  stretch('Stretch', BoxFit.fill);

  const _FitMode(this.label, this.boxFit);
  final String label;
  final BoxFit boxFit;
}

class SportsPlayerScreen extends ConsumerStatefulWidget {
  const SportsPlayerScreen({
    super.key,
    required this.title,
    required this.streamUrl,
    this.streams = const [],
    this.initialStreamIndex = 0,
    this.headers,
    this.unifiedEvent,
    this.resolveProvider,
  });

  final String title;
  final String streamUrl;
  final List<SportStreamSource> streams;
  final int initialStreamIndex;

  /// Playback headers for providers that need them (RB Live: UA + referer +
  /// rb-session). Null for plain embed feeds.
  final Map<String, String>? headers;

  /// Unified match with ordered backing providers (`SportsBite -> RB Live -> ...`).
  final UnifiedSportEvent? unifiedEvent;
  final Future<List<SportStreamSource>> Function(UnifiedProviderEntry)?
  resolveProvider;

  @override
  ConsumerState<SportsPlayerScreen> createState() => _SportsPlayerScreenState();
}

/// Same mobile Chrome UA the movie player uses. The Android WebView's own UA
/// carries `; wv` and `Version/4.0`, which streamed.pk's lock treats as a
/// non-browser client.
const String _kEmbedUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/137.0.0.0 Mobile Safari/537.36';

class _SportsPlayerScreenState extends ConsumerState<SportsPlayerScreen> {
  late String _currentUrl;
  late int _currentIndex;
  late List<SportStreamSource> _activeStreams;
  UnifiedProviderEntry? _activeProvider;
  bool _resolvingUnified = false;
  String? _resolvingStatus;
  bool _isDirect = false;

  /// Actual URL handed to `_surface.open(...)` (e.g. local proxy URL).
  String _currentPlayableUrl = '';

  // Direct player
  final PlayerSurface _surface = PlayerSurface();
  StreamSubscription<PlayerSnapshot>? _snapSub;
  PlayerSnapshot _snap = const PlayerSnapshot();
  bool _directOpening = false;
  String? _error;

  // WebView player
  WebViewController? _webController;
  bool _webLoading = true;

  // HUD & controls state
  bool _uiVisible = true;
  bool _locked = false;
  bool _muted = false;
  double _brightness = 0.5;
  _FitMode _fitMode = _FitMode.fit;
  Timer? _hideTimer;
  Timer? _streamedRetryTimer;
  Timer? _directWatchdogTimer;

  /// Local HLS proxy for `/super/` feeds (token signing + CSL segments).
  RbLiveProxy? _proxy;

  /// Native playback of a streamed.pk embed: the WebView only mints the
  /// playlist, this proxy unwraps the disguised segments for mpv.
  StreamedProxy? _streamed;
  bool _streamedMode = false;
  bool _streamedStarted = false;
  bool _isTv = false;
  bool _highRefreshUi = false;

  final CastService _castService = CastService();

  @override
  void initState() {
    super.initState();
    _isTv = ref.read(isTvProvider);
    _highRefreshUi = ref.read(playbackSettingsProvider).highRefreshRate;
    _castService.addListener(_onCastChanged);

    _currentUrl = widget.streamUrl;
    _currentIndex = widget.initialStreamIndex;
    _activeStreams = List<SportStreamSource>.of(widget.streams);

    unawaited(ScreenOrientation.instance.acquire(tv: _isTv));
    unawaited(DisplayChannel.holdVideoRefresh());
    if (_isTv) unawaited(TvChannel.keepScreenOn(true));
    unawaited(
      DisplayChannel.getBrightness().then((b) {
        if (mounted) setState(() => _brightness = b);
      }),
    );

    _snapSub = _surface.snapshots.listen(_onSnapshot);
    if (widget.unifiedEvent != null &&
        widget.resolveProvider != null &&
        _currentUrl.isEmpty) {
      unawaited(_openUnifiedProviders());
    } else {
      unawaited(_openFeed(_currentUrl, headers: widget.headers));
    }
    _resetHideTimer();
  }

  void _onCastChanged() {
    if (mounted) setState(() {});
  }

  void _onSnapshot(PlayerSnapshot s) {
    if (!mounted) return;
    final hadVideo = _snap.hasVideo;
    setState(() {
      _snap = s;
      if (s.hasVideo || (s.playing && !s.buffering)) {
        _directOpening = false;
        _error = null;
      }
      if (s.error != null && !s.hasVideo && !_directOpening) {
        _error = s.error;
      }
    });
    if (!hadVideo && s.hasVideo) {
      _directWatchdogTimer?.cancel();
      _resetHideTimer();
    }
  }

  Future<void> _openUnifiedProviders({
    UnifiedProviderEntry? preferredProvider,
  }) async {
    final ev = widget.unifiedEvent;
    final resolver = widget.resolveProvider;
    if (ev == null || resolver == null || ev.providers.isEmpty) return;

    final ordered = preferredProvider != null
        ? [
            preferredProvider,
            for (final p in ev.providers)
              if (p.server != preferredProvider.server) p,
          ]
        : ev.providers;

    setState(() {
      _resolvingUnified = true;
      _error = null;
      _isDirect = true;
      _directOpening = true;
    });

    for (final p in ordered) {
      if (!mounted) return;
      setState(() {
        _activeProvider = p;
        _resolvingStatus = 'Checking ${p.label}…';
      });
      final feeds = await resolver(p);
      if (!mounted) return;
      final playableIdx = feeds.indexWhere(
        (f) =>
            f.url.isNotEmpty &&
            (f.playable || isRelayFeed(f.url) || f.url.contains('/super/')),
      );
      final idx = playableIdx >= 0
          ? playableIdx
          : feeds.indexWhere((f) => f.url.isNotEmpty);
      if (idx >= 0) {
        final chosen = feeds[idx];
        setState(() {
          _resolvingUnified = false;
          _resolvingStatus = null;
          _activeStreams = feeds;
          _currentIndex = idx;
          _currentUrl = chosen.url;
        });
        await _openFeed(chosen.url, headers: chosen.headers ?? widget.headers);
        return;
      }
    }

    if (!mounted) return;
    setState(() {
      _resolvingUnified = false;
      _resolvingStatus = null;
      _directOpening = false;
      _error = 'No working feeds found across providers yet.';
    });
  }

  SportStreamSource? get _activeStream =>
      _activeStreams.isNotEmpty &&
          _currentIndex >= 0 &&
          _currentIndex < _activeStreams.length
      ? _activeStreams[_currentIndex]
      : null;

  String get _activeFeedName {
    final s = _activeStream;
    final base = (s != null && s.name.isNotEmpty)
        ? s.name
        : (_isDirect ? 'Direct HLS' : 'Web Feed');
    if (_activeProvider != null) {
      return '${_activeProvider!.label} · $base';
    }
    return base;
  }

  bool get _isBuffering {
    if (_error != null) return false;
    if (_resolvingUnified) return true;
    if (_isDirect) {
      return _directOpening || _snap.buffering || !_snap.hasVideo;
    }
    return _webLoading;
  }

  String get _loadingLabel {
    if (_resolvingStatus != null) return _resolvingStatus!;
    if (_streamedMode && !_streamedStarted) return 'Starting stream proxy…';
    if (_isDirect && _directOpening) return 'Connecting to feed…';
    if (_isDirect && _snap.buffering) return 'Buffering…';
    if (_isDirect && !_snap.hasVideo) return 'Loading video…';
    return 'Loading web feed…';
  }

  Future<void> _openFeed(
    String url, {
    Map<String, String>? headers,
  }) async {
    _streamedRetryTimer?.cancel();
    _directWatchdogTimer?.cancel();
    await _proxy?.stop();
    _proxy = null;
    await _streamed?.stop();
    _streamed = null;

    if (!mounted) return;
    setState(() {
      _error = null;
      _streamedMode = false;
      _streamedStarted = false;
      _currentPlayableUrl = url;
    });

    if (StreamedEmbed.matches(url)) {
      setState(() {
        _streamedMode = true;
        _isDirect = true;
        _directOpening = true;
      });
      await _openStreamedEmbed(url);
      return;
    }

    final direct = _checkIsDirect(url);
    setState(() {
      _isDirect = direct;
      _directOpening = direct;
      _webLoading = !direct;
    });

    if (direct) {
      _webController = null;
      _armDirectWatchdog();
      if (_isSuperFeed(url)) {
        await _openViaProxy(url, headers: headers);
      } else if (_isRbFeed(url)) {
        await _openViaWebEmbed(url, headers: headers);
      } else {
        await _openNative(url, headers: headers);
      }
    } else {
      await _surface.pause();
      _initWebView(url);
    }
  }

  Future<void> _openNative(String url, {Map<String, String>? headers}) async {
    var openUrl = url;
    var openHeaders = headers;
    final lower = url.toLowerCase();
    final isRemoteHttp =
        (lower.startsWith('http://') || lower.startsWith('https://')) &&
        !lower.contains('127.0.0.1') &&
        !lower.contains('localhost');
    final shouldProxy =
        _isSportsBiteHls(url) ||
        (Platform.isIOS && isRemoteHttp && lower.contains('.m3u8'));
    if (shouldProxy && isRemoteHttp) {
      try {
        openUrl = await StreamProxyServer.instance.getProxiedUrl(
          url,
          headers: headers,
          forceHls: true,
        );
        openHeaders = const {};
        log('sports: proxied HLS feed via StreamProxyServer');
      } catch (e) {
        log('sports: StreamProxyServer failed, falling back to raw url: $e');
      }
    }
    _currentPlayableUrl = openUrl;
    await _surface.open(openUrl, headers: openHeaders);
    if (_muted) unawaited(_surface.setVolume(0));
  }

  void _armDirectWatchdog() {
    _directWatchdogTimer?.cancel();
    _directWatchdogTimer = Timer(const Duration(seconds: 22), () {
      if (!mounted || !_isDirect || _snap.hasVideo || _error != null) return;
      log('sports: no video after 22s for $_currentUrl');
      setState(() {
        _directOpening = false;
        _error = 'This feed is not responding right now.';
      });
    });
  }

  /// streamed.pk: the page mints the playlist (only a browser can), the proxy
  /// unwraps each `image/webp` segment back to MPEG-TS for mpv.
  Future<void> _openStreamedEmbed(String url) async {
    final proxy = StreamedProxy();
    _streamed = proxy;
    await proxy.start();
    if (!mounted) return;
    _initWebView(url);
    _streamedRetryTimer?.cancel();
    _streamedRetryTimer = Timer(const Duration(seconds: 18), () {
      if (!mounted || _streamedStarted || !_streamedMode) return;
      log('sports: streamed embed produced no playlist in 18s — retrying');
      _initWebView(url);
      _streamedRetryTimer = Timer(const Duration(seconds: 18), () {
        if (!mounted || _streamedStarted || !_streamedMode) return;
        setState(() {
          _directOpening = false;
          _error = 'Streamed feed is offline or took too long to start.';
        });
      });
    });
  }

  void _onVariant(String detail) {
    final proxy = _streamed;
    if (proxy == null) return;
    try {
      final m = jsonDecode(detail) as Map<String, dynamic>;
      proxy.onVariant(m['base']?.toString() ?? '', m['body']?.toString() ?? '');
    } catch (e) {
      log('sports: variant parse failed: $e');
      return;
    }
    if (!_streamedStarted) {
      final local = proxy.localUri;
      if (local == null) return;
      _streamedStarted = true;
      _streamedRetryTimer?.cancel();
      _armDirectWatchdog();
      log('sports: streamed embed playing natively via ${local.toString()}');
      unawaited(_openNative(local.toString()));
    }
  }

  static bool _isSuperFeed(String url) =>
      !isRelayFeed(url) && url.contains('/super/');

  static bool _isRbFeed(String url) => needsRbWebPlayer(url);

  Future<void> _openViaProxy(
    String url, {
    Map<String, String>? headers,
  }) async {
    final effectiveHeaders = headers ?? widget.headers;
    final session = (effectiveHeaders ?? const {})['rb-session'] ?? '';
    if (session.isEmpty) {
      log('sports: /super/ feed without rb-session, playing direct');
      await _openNative(url, headers: effectiveHeaders);
      return;
    }
    final proxy = RbLiveProxy(
      session: session,
      userAgent:
          effectiveHeaders?['User-Agent'] ?? RbLiveProxy.rbLiveUserAgent,
    );
    _proxy = proxy;
    final local = await proxy.open(url);
    if (!mounted) {
      unawaited(proxy.stop());
      return;
    }
    if (local == null) {
      log('sports: super feed proxy failed, playing direct');
      await _openNative(url, headers: effectiveHeaders);
      return;
    }
    log('sports: playing /super/ via proxy ${local.toString()}');
    await _openNative(local.toString());
  }

  Future<void> _openViaWebEmbed(
    String url, {
    Map<String, String>? headers,
  }) async {
    if (mounted) {
      setState(() {
        _isDirect = false;
        _directOpening = false;
        _webLoading = true;
      });
    }
    String? playerUrl;
    try {
      final player = RbWebPlayer();
      final src = _activeStream;
      if (src?.matchId != null && src?.sportType != null) {
        playerUrl = await player.resolveMatch(
          matchId: src!.matchId!,
          sportType: src.sportType!,
          feedUrl: url,
        );
      }
      playerUrl ??= await player.resolve(url);
    } catch (e) {
      log('sports: web player resolve failed: $e');
    }
    if (!mounted) return;
    if (playerUrl == null) {
      log('sports: web player not found for $url, playing direct');
      setState(() {
        _isDirect = true;
        _directOpening = true;
      });
      await _openNative(url, headers: headers ?? widget.headers);
      return;
    }
    log('sports: playing via web player $playerUrl');
    _initWebView(playerUrl);
  }

  bool _checkIsDirect(String url) {
    final lower = url.toLowerCase();
    return lower.contains('.m3u8') ||
        lower.contains('.ts') ||
        lower.contains('.mp4') ||
        _isSportsBiteHls(url);
  }

  static const String _kInlineVideoShimJs = r'''
(function() {
  function patch(v) {
    if (!v || v.tagName !== 'VIDEO') return;
    try {
      v.setAttribute('playsinline', '');
      v.setAttribute('webkit-playsinline', '');
      v.playsInline = true;
      v.webkitEnterFullscreen = function() {};
      v.webkitEnterFullScreen = function() {};
    } catch (_) {}
  }
  try {
    if (window.HTMLVideoElement && HTMLVideoElement.prototype) {
      HTMLVideoElement.prototype.webkitEnterFullscreen = function() {};
      HTMLVideoElement.prototype.webkitEnterFullScreen = function() {};
    }
  } catch (_) {}
  document.querySelectorAll('video').forEach(patch);
  try {
    new MutationObserver(function(muts) {
      for (var i = 0; i < muts.length; i++) {
        var added = muts[i].addedNodes || [];
        for (var j = 0; j < added.length; j++) {
          var n = added[j];
          if (n.tagName === 'VIDEO') patch(n);
          else if (n.querySelectorAll) n.querySelectorAll('video').forEach(patch);
        }
      }
    }).observe(document.documentElement || document, { childList: true, subtree: true });
  } catch (_) {}
})();
''';

  void _initWebView(String url) {
    _webLoading = true;
    PlatformWebViewControllerCreationParams params =
        const PlatformWebViewControllerCreationParams();
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    }
    final controller = WebViewController.fromPlatformCreationParams(params);
    _webController = controller;
    controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.black)
      ..setUserAgent(_kEmbedUserAgent)
      ..addJavaScriptChannel(
        'TMoviesBridge',
        onMessageReceived: _onBridgeMessage,
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (pageUrl) async {
            log('sports webview: page started $pageUrl');
            if (mounted) setState(() => _webLoading = true);
            if (Platform.isIOS) {
              try {
                await controller.runJavaScript(_kInlineVideoShimJs);
              } catch (_) {}
            }
            try {
              await controller.runJavaScript(AdShield.script());
            } catch (e) {
              log('sports webview: adshield skipped: $e');
            }
            if (StreamedEmbed.matches(pageUrl)) {
              try {
                await controller.runJavaScript(StreamedEmbed.script());
              } catch (e) {
                log('sports webview: streamed takeover skipped: $e');
              }
            }
          },
          onPageFinished: (pageUrl) async {
            log('sports webview: page finished $pageUrl');
            if (mounted) {
              setState(() => _webLoading = false);
              _resetHideTimer();
            }
            if (Platform.isIOS) {
              try {
                await controller.runJavaScript(_kInlineVideoShimJs);
              } catch (_) {}
            }
            try {
              await controller.runJavaScript(AdShield.script());
            } catch (_) {}
            try {
              await controller.runJavaScript(SportsEmbedAutoplay.script());
            } catch (e) {
              log('sports webview: autoplay script failed: $e');
            }
            for (final delay in const [
              Duration(seconds: 3),
              Duration(seconds: 8),
            ]) {
              Future.delayed(delay, () async {
                if (!mounted || _webController != controller) return;
                try {
                  await controller.runJavaScript(AdShield.script());
                } catch (_) {}
              });
            }
          },
          onNavigationRequest: (req) {
            final uri = Uri.tryParse(req.url);
            if (uri == null) return NavigationDecision.prevent;
            if (req.isMainFrame) {
              final targetHost = uri.host.toLowerCase();
              final currentHost =
                  Uri.tryParse(_currentUrl)?.host.toLowerCase() ?? '';
              if (targetHost == currentHost ||
                  targetHost.contains('embed') ||
                  targetHost.contains('stream') ||
                  targetHost.contains('ppv') ||
                  targetHost.contains('watchfooty')) {
                return NavigationDecision.navigate;
              }
              log('sports player blocked navigation to ${req.url}');
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
        ),
      )
      ..loadRequest(Uri.parse(url));
    if (controller.platform is AndroidWebViewController) {
      unawaited(
        (controller.platform as AndroidWebViewController)
            .setMediaPlaybackRequiresUserGesture(false),
      );
    }
  }

  void _onBridgeMessage(JavaScriptMessage message) {
    final raw = message.message;
    log('sports bridge: $raw');
    if (raw.contains('"event":"variant"')) {
      try {
        final msg = jsonDecode(raw) as Map<String, dynamic>;
        _onVariant(msg['detail']?.toString() ?? '');
      } catch (e) {
        log('sports bridge: variant decode failed: $e');
      }
    }
    if (raw.contains('"event":"playing"') && mounted) {
      setState(() => _webLoading = false);
    }
  }

  Future<void> _switchStream(int index) async {
    if (index < 0 || index >= _activeStreams.length) return;
    final target = _activeStreams[index];
    setState(() {
      _currentIndex = index;
      _currentUrl = target.url;
    });
    await _openFeed(target.url, headers: target.headers ?? widget.headers);
    _resetHideTimer();
  }

  Future<void> _reloadCurrentStream() async {
    if (_currentUrl.isEmpty && widget.unifiedEvent != null) {
      await _openUnifiedProviders(preferredProvider: _activeProvider);
      _resetHideTimer();
      return;
    }
    final target = _activeStream;
    await _openFeed(
      _currentUrl,
      headers: target?.headers ?? widget.headers,
    );
    _resetHideTimer();
  }

  Future<void> _openCastSheet() async {
    if (!_isDirect || !_currentPlayableUrl.startsWith('http')) return;
    _hideTimer?.cancel();
    final target = _activeStream;
    await CastSheet.show(
      context,
      castService: _castService,
      sourceUrl: _currentPlayableUrl,
      title: widget.title,
      subtitle: _activeFeedName,
      headers: target?.headers ?? widget.headers ?? const <String, String>{},
      onCastStarted: () => unawaited(_surface.pause()),
      onCastStopped: (_) => unawaited(_surface.play()),
    );
    if (mounted) _resetHideTimer();
  }

  List<UnifiedProviderEntry> get _otherProviders {
    final ev = widget.unifiedEvent;
    if (ev == null) return const [];
    return [
      for (final p in ev.providers)
        if (_activeProvider == null || p.server != _activeProvider!.server) p,
    ];
  }

  bool get _hasFeedChoices =>
      _activeStreams.length > 1 || _otherProviders.isNotEmpty;

  Future<void> _showFeedSheet() async {
    if (!_hasFeedChoices) return;
    _hideTimer?.cancel();
    final picked = await showModalBottomSheet<_FeedSheetPick>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SportsFeedSheet(
        title: widget.title,
        streams: _activeStreams,
        currentIndex: _currentIndex,
        activeProviderLabel: _activeProvider?.label,
        otherProviders: _otherProviders,
      ),
    );
    if (!mounted) return;
    switch (picked) {
      case _FeedIndexPick(:final index) when index != _currentIndex:
        await _switchStream(index);
      case _ProviderSwitchPick(:final provider):
        await _openUnifiedProviders(preferredProvider: provider);
        _resetHideTimer();
      default:
        _resetHideTimer();
    }
  }

  void _toggleLock() {
    setState(() => _locked = !_locked);
    if (_locked) {
      _hideTimer?.cancel();
    } else {
      setState(() => _uiVisible = true);
      _resetHideTimer();
    }
  }

  void _toggleMute() {
    if (!_isDirect) return;
    setState(() => _muted = !_muted);
    unawaited(_surface.setVolume(_muted ? 0 : 100));
    _resetHideTimer();
  }

  void _cycleFitMode() {
    if (!_isDirect) return;
    const modes = _FitMode.values;
    setState(() => _fitMode = modes[(_fitMode.index + 1) % modes.length]);
    _resetHideTimer();
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _uiVisible = false);
    });
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _streamedRetryTimer?.cancel();
    _directWatchdogTimer?.cancel();
    _snapSub?.cancel();
    _castService.removeListener(_onCastChanged);
    unawaited(_castService.stopAndDisconnect());
    _castService.dispose();
    unawaited(_proxy?.stop());
    unawaited(_streamed?.stop());
    unawaited(_surface.dispose());
    unawaited(ScreenOrientation.instance.release());
    if (_isTv) unawaited(TvChannel.keepScreenOn(false));
    unawaited(
      DisplayChannel.releaseVideoRefresh(highRefreshUi: _highRefreshUi),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final showHud = _uiVisible && !_locked;
    final canCast = _isDirect && _currentPlayableUrl.startsWith('http');

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.select): () {
          if (_isDirect) {
            unawaited(_snap.playing ? _surface.pause() : _surface.play());
          }
          setState(() => _uiVisible = true);
          _resetHideTimer();
        },
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (_isDirect) {
            unawaited(_snap.playing ? _surface.pause() : _surface.play());
          }
          setState(() => _uiVisible = true);
          _resetHideTimer();
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp): () {
          setState(() => _uiVisible = true);
          _resetHideTimer();
        },
        const SingleActivator(LogicalKeyboardKey.arrowDown): () {
          setState(() => _uiVisible = true);
          _resetHideTimer();
        },
      },
      child: PopScope(
        canPop: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              // 1. Video Surface or visible WebView
              if (_isDirect)
                Positioned.fill(
                  child: Center(
                    child: _fitMode == _FitMode.fit
                        ? AspectRatio(
                            aspectRatio: _snap.hasVideo
                                ? _snap.videoWidth! / _snap.videoHeight!
                                : 16 / 9,
                            child: Video(
                              controller: _surface.videoController,
                              controls: NoVideoControls,
                              fit: BoxFit.contain,
                            ),
                          )
                        : SizedBox.expand(
                            child: Video(
                              controller: _surface.videoController,
                              controls: NoVideoControls,
                              fit: _fitMode.boxFit,
                            ),
                          ),
                  ),
                )
              else if (_webController != null)
                Positioned.fill(
                  child: WebViewWidget(controller: _webController!),
                ),

              // Hidden minting WebView for streamed.pk feeds (sibling to Video)
              if (_streamedMode && _webController != null)
                Positioned(
                  left: 0,
                  top: 0,
                  width: 2,
                  height: 2,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: 0.01,
                      child: WebViewWidget(controller: _webController!),
                    ),
                  ),
                ),

              // 2. Tap layer for direct streams (WebView owns its own taps unless locked)
              if (_isDirect || _locked)
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () {
                      setState(() => _uiVisible = !_uiVisible);
                      if (_uiVisible) _resetHideTimer();
                    },
                  ),
                ),

              // 3. Top & Bottom Gradient Scrims
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 110,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: showHud ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.80),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: 110,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: showHud ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment.topCenter,
                          colors: [
                            Colors.black.withValues(alpha: 0.82),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),

              // 4. Left-edge brightness slider (phone only)
              if (showHud && !_isTv)
                PlayerBrightnessSlider(
                  brightness: _brightness,
                  onChanged: (b) {
                    setState(() => _brightness = b);
                    unawaited(DisplayChannel.setBrightness(b));
                    _resetHideTimer();
                  },
                ),

              // 5. Buffering / Error / Center Transport
              if (_error != null)
                Center(
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 340),
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: const Color(0xE614151A),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.wifi_off_rounded,
                          color: kPrimaryAccent,
                          size: 30,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FilledButton.icon(
                              onPressed: () => unawaited(_reloadCurrentStream()),
                              style: FilledButton.styleFrom(
                                backgroundColor: kPrimaryAccent,
                                foregroundColor: Colors.black,
                              ),
                              icon: const Icon(Icons.refresh, size: 17),
                              label: const Text('Reconnect'),
                            ),
                            if (_hasFeedChoices) ...[
                              const SizedBox(width: 10),
                              OutlinedButton(
                                onPressed: () => unawaited(_showFeedSheet()),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: const BorderSide(color: Colors.white24),
                                ),
                                child: const Text('Switch Feed'),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              else if (_isBuffering)
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.70),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white10),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 32,
                          height: 32,
                          child: CircularProgressIndicator(
                            strokeWidth: 3.0,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              kPrimaryAccent,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          _loadingLabel,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _activeFeedName,
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else if (showHud && _isDirect)
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _circleControl(
                        icon: _snap.playing ? Icons.pause : Icons.play_arrow,
                        size: 62,
                        iconSize: 34,
                        tooltip: _snap.playing ? 'Pause' : 'Play',
                        onTap: () {
                          unawaited(
                            _snap.playing ? _surface.pause() : _surface.play(),
                          );
                          _resetHideTimer();
                        },
                      ),
                      const SizedBox(width: 24),
                      _circleControl(
                        icon: Icons.refresh,
                        size: 46,
                        iconSize: 22,
                        tooltip: 'Reconnect',
                        onTap: () => unawaited(_reloadCurrentStream()),
                      ),
                    ],
                  ),
                ),

              // 6. Top Bar
              if (showHud)
                Positioned(
                  top: mq.padding.top + 8,
                  left: mq.padding.left + 12,
                  right: mq.padding.right + 12,
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back, color: Colors.white),
                        tooltip: 'Back',
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: kPrimaryAccent,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text(
                                    'LIVE',
                                    style: TextStyle(
                                      color: Colors.black,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.6,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    _activeFeedName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                if (_snap.hasVideo &&
                                    (_snap.videoHeight ?? 0) > 0) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white12,
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      '${_snap.videoHeight}p',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (canCast)
                        IconButton(
                          icon: Icon(
                            _castService.isConnected
                                ? Icons.cast_connected
                                : Icons.cast,
                            color: _castService.isConnected
                                ? kPrimaryAccent
                                : Colors.white,
                          ),
                          tooltip: 'Cast',
                          onPressed: () => unawaited(_openCastSheet()),
                        ),
                      IconButton(
                        icon: const Icon(
                          Icons.lock_outline,
                          color: Colors.white,
                        ),
                        tooltip: 'Lock screen',
                        onPressed: _toggleLock,
                      ),
                    ],
                  ),
                ),

              // 7. Bottom Bar
              if (showHud)
                Positioned(
                  bottom: mq.padding.bottom + 10,
                  left: mq.padding.left + 16,
                  right: mq.padding.right + 16,
                  child: Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xFF4ADE80),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        _isDirect ? 'HLS' : 'Web Embed',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_isDirect && _fitMode != _FitMode.fit) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white12,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            _fitMode.label,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (_isDirect) ...[
                        IconButton(
                          icon: Icon(
                            _muted ? Icons.volume_off : Icons.volume_up,
                            color: Colors.white,
                            size: 21,
                          ),
                          tooltip: _muted ? 'Unmute' : 'Mute',
                          onPressed: _toggleMute,
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.aspect_ratio,
                            color: Colors.white,
                            size: 21,
                          ),
                          tooltip: 'Aspect: ${_fitMode.label}',
                          onPressed: _cycleFitMode,
                        ),
                      ],
                      IconButton(
                        icon: const Icon(
                          Icons.refresh,
                          color: Colors.white,
                          size: 21,
                        ),
                        tooltip: 'Reconnect',
                        onPressed: () => unawaited(_reloadCurrentStream()),
                      ),
                      if (_hasFeedChoices) ...[
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: () => unawaited(_showFeedSheet()),
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.dns_outlined,
                                  color: Colors.white,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Feeds (${_activeStreams.length})',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

              // 8. Unlock pill when screen is locked
              if (_locked && _uiVisible)
                Positioned(
                  top: mq.padding.top + 14,
                  right: mq.padding.right + 16,
                  child: InkWell(
                    onTap: _toggleLock,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xCC14151A),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.lock_open,
                            color: kPrimaryAccent,
                            size: 16,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Unlock',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _circleControl({
    required IconData icon,
    required double size,
    required double iconSize,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: const CircleBorder(side: BorderSide(color: Colors.white24)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: size,
          height: size,
          child: Tooltip(
            message: tooltip,
            child: Icon(icon, color: Colors.white, size: iconSize),
          ),
        ),
      ),
    );
  }
}

sealed class _FeedSheetPick {
  const _FeedSheetPick();
}

class _FeedIndexPick extends _FeedSheetPick {
  const _FeedIndexPick(this.index);
  final int index;
}

class _ProviderSwitchPick extends _FeedSheetPick {
  const _ProviderSwitchPick(this.provider);
  final UnifiedProviderEntry provider;
}

class _SportsFeedSheet extends StatelessWidget {
  const _SportsFeedSheet({
    required this.title,
    required this.streams,
    required this.currentIndex,
    this.activeProviderLabel,
    this.otherProviders = const [],
  });

  final String title;
  final List<SportStreamSource> streams;
  final int currentIndex;
  final String? activeProviderLabel;
  final List<UnifiedProviderEntry> otherProviders;

  static const _panelColor = Color(0xF214151A);
  static const _lineColor = Color(0x1AFFFFFF);

  @override
  Widget build(BuildContext context) {
    final totalRows = streams.length + otherProviders.length;
    final wanted = (0.28 + totalRows * 0.085).clamp(0.36, 0.88).toDouble();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: wanted,
      minChildSize: 0.25,
      maxChildSize: 0.92,
      builder: (context, controller) => Material(
        color: _panelColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          side: BorderSide(color: _lineColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: _lineColor)),
              ),
              child: Row(
                children: [
                  Text(
                    activeProviderLabel ?? 'Live Feeds',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${streams.length} available',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    color: Colors.white54,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
                children: [
                  for (var i = 0; i < streams.length; i++)
                    _feedRow(context, streams[i], i),
                  if (otherProviders.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(10, 14, 10, 4),
                      child: Text(
                        'OTHER PROVIDERS',
                        style: TextStyle(
                          color: Colors.white54,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    for (final p in otherProviders)
                      InkWell(
                        onTap: () =>
                            Navigator.of(context).pop(_ProviderSwitchPick(p)),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              const SizedBox(
                                width: 16,
                                height: 16,
                                child: Center(
                                  child: Icon(
                                    Icons.swap_horiz,
                                    size: 15,
                                    color: Colors.white54,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      p.label,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const Text(
                                      'Switch provider',
                                      style: TextStyle(
                                        color: Colors.white54,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(
                                Icons.chevron_right,
                                size: 18,
                                color: Colors.white38,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _feedRow(BuildContext context, SportStreamSource s, int i) {
    final isCurrent = i == currentIndex;
    final lower = s.url.toLowerCase();
    final isHls =
        lower.contains('.m3u8') ||
        lower.contains('.ts') ||
        lower.contains('.mp4') ||
        _isSportsBiteHls(s.url) ||
        StreamedEmbed.matches(s.url);
    final sub = [
      if (s.language != null && s.language!.isNotEmpty) s.language!,
      if (s.note != null && s.note!.isNotEmpty) s.note!,
    ].join(' · ');

    return InkWell(
      onTap: () => Navigator.of(context).pop(_FeedIndexPick(i)),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: isCurrent
              ? kPrimaryAccent.withValues(alpha: 0.14)
              : Colors.transparent,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: Center(
                child: isCurrent
                    ? const Icon(Icons.check, size: 15, color: kPrimaryAccent)
                    : Container(
                        width: 6,
                        height: 6,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0xFF7FD39A),
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    s.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isCurrent ? kPrimaryAccent : Colors.white,
                      fontSize: 13,
                      fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: isHls
                    ? const Color(0x1A78C88C)
                    : Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                isHls ? 'HLS' : 'Web',
                style: TextStyle(
                  color: isHls ? const Color(0xFF9FD6A8) : Colors.white60,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
