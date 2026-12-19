/// Live TV playback screen.
///
/// Reuses the `PlayerSurface` from `core/media/player_surface.dart` — the same
/// libmpv surface the debrid "Auto" source uses — rather than the WebView player.
/// Live channels are HLS (`hls.js`-style playlists or raw MPEG-TS), and this
/// removes the last place where the two playback paths could drift apart.
///
/// Note what is *absent* compared to the movie player: no ad shield, no injected
/// progress script, no `ProgressBridge`. Those exist because an embed page is
/// hostile and needs defending. A stream URL is not. Resume does not apply either
/// — live TV has no position to resume to.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../app/theme.dart';
import '../../core/media/player_surface.dart';
import '../../core/providers.dart';
import '../../core/screen_orientation.dart';
import '../../core/settings_service.dart';
import '../../models/iptv/iptv_models.dart';
import '../../shared/logger.dart';
import '../../services/iptv/iptv_network.dart';

class LivePlayerScreen extends ConsumerStatefulWidget {
  const LivePlayerScreen({
    super.key,
    required this.title,
    required this.streamUrl,
    this.logo = '',
    this.epg = const [],
    this.headers,
  });

  final String title;
  final String streamUrl;
  final String logo;
  final List<EpgEntry> epg;
  final Map<String, String>? headers;

  /// The URL to try first, then the same stream under the other container
  /// extensions Xtream panels use. A channel that 404s as `.ts` is frequently
  /// alive as `.m3u8` on the very same panel, so trying the variants is the
  /// difference between "dead channel" and "plays".
  static List<String> candidatesFor(String url) {
    final m = RegExp(r'^(.*)\.([A-Za-z0-9]{1,5})(\?.*)?$').firstMatch(url);
    if (m == null) return [url];
    final stem = m.group(1)!;
    final query = m.group(3) ?? '';
    final current = m.group(2)!.toLowerCase();
    final seen = <String>{};
    return [current, 'm3u8', 'ts', 'mp4', 'mpg', 'mpeg']
        .where((e) => seen.add(e))
        .map((e) => '$stem.$e$query')
        .toList();
  }

  @override
  ConsumerState<LivePlayerScreen> createState() => _LivePlayerScreenState();
}

class _LivePlayerScreenState extends ConsumerState<LivePlayerScreen> {
  final PlayerSurface _surface = PlayerSurface();
  StreamSubscription<PlayerSnapshot>? _sub;

  PlayerSnapshot _snap = const PlayerSnapshot();
  bool _uiVisible = true;
  Timer? _hideTimer;
  int _reconnectAttempts = 0;

  /// True once the playhead has actually moved.
  ///
  /// Not the same as `PlayerSnapshot.playing`: libmpv reports `playing == true`
  /// while it is still trying to open a URL, so treating that as success both
  /// reset the retry budget (an unopenable stream retried forever) and painted a
  /// pause button over a black screen. Progress is the only honest signal.
  bool _everPlayed = false;
  String? _lastError;
  bool _isTv = false;

  /// Fit / Fill / Zoom, mirrored from Settings so the player honours the
  /// stored choice and the in-player button can change it without a trip back
  /// to Settings.
  String _resizeMode = 'Fit';

  /// Extension variants of [LivePlayerScreen.streamUrl], tried in order. Each
  /// failed attempt advances [_urlIndex] instead of retrying the same URL — a
  /// retry loop on a wrong extension never converges.
  late final List<String> _urls =
      LivePlayerScreen.candidatesFor(widget.streamUrl);
  int _urlIndex = 0;
  Timer? _stallTimer;

  @override
  void initState() {
    super.initState();
    _isTv = ref.read(isTvProvider);
    _resizeMode = ref.read(playbackSettingsProvider).videoResizeMode;
    _sub = _surface.snapshots.listen((s) => _onSnapshot(s));
    unawaited(ScreenOrientation.instance.acquire(tv: _isTv));
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _stallTimer?.cancel();
    unawaited(_sub?.cancel());
    unawaited(_surface.dispose());
    unawaited(ScreenOrientation.instance.release());
    super.dispose();
  }

  // Orientation + system bars: `core/screen_orientation.dart` (refcounted).

  Future<void> _start() async {
    final url = _urls[_urlIndex];
    log('live player start: ${widget.title} -> $url');
    _stallTimer?.cancel();
    // A `.ts` endpoint that answers 200 with no bytes never raises an error, so
    // waiting for one hangs forever. Progress is the only honest signal.
    _stallTimer = Timer(const Duration(seconds: 15), () {
      if (!_everPlayed && mounted) _advanceUrl('no first frame after 15s');
    });
    await _surface.open(
      url,
      headers: {...?widget.headers, 'User-Agent': kIptvUserAgent},
    );
    _resetHideTimer();
  }

  /// Move to the next container extension. Called on a player error or on a
  /// stall; when the variants are exhausted the channel is genuinely dead.
  void _advanceUrl(String reason) {
    if (!mounted) return;
    _stallTimer?.cancel();
    if (_urlIndex + 1 >= _urls.length) {
      log('live player: giving up, no variant plays ($reason)');
      setState(() => _lastError ??= reason);
      return;
    }
    _urlIndex++;
    _reconnectAttempts = 0;
    _lastError = null;
    log('live player: $reason -> trying ${_urls[_urlIndex]}');
    unawaited(_start());
  }

  void _onSnapshot(PlayerSnapshot s) {
    if (!mounted) return;
    setState(() => _snap = s);

    if (s.position > Duration.zero) {
      if (!_everPlayed) {
        _everPlayed = true;
        _stallTimer?.cancel();
        log('live player: first frame at ${s.position.inMilliseconds}ms');
      }
      return;
    }

    if (s.error != null) {
      _lastError = s.error;
      log('live player error: ${s.error}');
      _advanceUrl(s.error!);
    }
  }

  /// Whether to show the "not playing" panel. Suppressed until the first error
  /// so a brief buffering window does not flash a failure at the user.
  bool get _showFailure => _lastError != null && !_everPlayed;

  void _resetHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _snap.playing) setState(() => _uiVisible = false);
    });
  }

  void _onPointerDown() {
    if (mounted && !_uiVisible) setState(() => _uiVisible = true);
    _resetHideTimer();
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.epg.where((e) => e.isNow).toList();

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => _onPointerDown(),
              child: _videoSurface(),
            ),

            if (_showFailure)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.signal_wifi_connected_no_internet_4,
                        color: Colors.white54,
                        size: 40,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'This channel is not playing.',
                        style: TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Portal catalogues list plenty of streams that no longer '
                        'serve video. Use "Check which work" on the channel list.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                      const SizedBox(height: 16),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: kPrimaryAccent,
                        ),
                        onPressed: () {
                          _reconnectAttempts = 0;
                          _lastError = null;
                          unawaited(_start());
                        },
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              ),

            if (_uiVisible) _topBar(now),

            if (_snap.buffering && !_showFailure)
              const Center(child: CircularProgressIndicator()),
          ],
        ),
      ),
    );
  }

  /// The surface as the user's scale choice draws it.
  ///
  /// `Fit` keeps the picture whole inside the screen; `Fill` covers it and
  /// crops the overflow; `Zoom` stretches. media_kit's `Video.fit` does the
  /// cropping, so only the frame around it changes here.
  Widget _videoSurface() {
    final fit = switch (_resizeMode) {
      'Fill' => BoxFit.cover,
      'Zoom' => BoxFit.fill,
      _ => BoxFit.contain,
    };
    final video = Video(
      controller: _surface.videoController,
      fit: fit,
      fill: Colors.black,
    );
    if (_resizeMode != 'Fit') return SizedBox.expand(child: video);
    return Center(
      child: AspectRatio(
        aspectRatio: _snap.hasVideo
            ? _snap.videoWidth! / _snap.videoHeight!
            : 16 / 9,
        child: video,
      ),
    );
  }

  void _cycleResizeMode() {
    const order = ['Fit', 'Fill', 'Zoom'];
    final next = order[(order.indexOf(_resizeMode) + 1) % order.length];
    setState(() => _resizeMode = next);
    log('live player: video scale -> $next');
    unawaited(ref.read(settingsServiceProvider).setVideoResizeMode(next));
  }

  Widget _topBar(List<EpgEntry> now) => Positioned(
    top: 8,
    left: 8,
    right: 8,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _circleButton(Icons.arrow_back, () => Navigator.of(context).maybePop()),
        const SizedBox(width: 10),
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
                  fontWeight: FontWeight.w600,
                  fontSize: 14,
                ),
              ),
              if (now.isNotEmpty)
                Text(
                  now.first.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
            ],
          ),
        ),
        _circleButton(
          switch (_resizeMode) {
            'Fill' => Icons.crop_free,
            'Zoom' => Icons.zoom_out_map,
            _ => Icons.fit_screen,
          },
          _cycleResizeMode,
        ),
        const SizedBox(width: 10),
        _circleButton(
          _snap.playing ? Icons.pause : Icons.play_arrow,
          () => unawaited(_snap.playing ? _surface.pause() : _surface.play()),
        ),
      ],
    ),
  );

  Widget _circleButton(IconData icon, VoidCallback onTap) => Material(
    color: Colors.black45,
    shape: const CircleBorder(),
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    ),
  );
}
