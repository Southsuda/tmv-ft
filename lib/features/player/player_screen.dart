/// Player — the core of P0, hardened in P2.
///
/// Port of `ui/screens/player/PlayerScreen.kt` + `PlayerViewModel`:
///   • builds the embed URL from the pure [PlayerUrlBuilder]
///   • loads it in a WebView with autoplay allowed
///   • injects the progress/resume script when the page finishes loading
///   • receives `ProgressBridge` messages and persists them as continue-watching
///   • on open: writes a continue-watching row and removes the title from the watchlist
///   • offers the resume prompt when `resumeBehavior == 'Ask'` and progress > 30 s
///
/// P2 adds: source / server / subtitle switching without leaving the player,
/// the 3 s (5 s on Vidsuper) UI hide timer with tap-to-reveal, failure fallback
/// to the next enabled source, auto-advance into the next episode, and a
/// per-season episode-title cache.
///
/// NOTE on the WebView plugin: `flutter_inappwebview` (the package this plan
/// originally named) cannot be built here — its Android implementation 1.1.3
/// calls `getDefaultProguardFile('proguard-android.txt')`, which the current AGP
/// rejects outright; only its 1.2.0 betas are fixed. The official
/// `webview_flutter` covers everything the movie player needs (JS channel,
/// evaluateJavascript, page-finished hook, mediaPlaybackRequiresUserGesture).
/// It does *not* expose request interception, so anything needing that (the
/// out-of-scope sports iframes) would still have to revisit this choice.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/ad_shield.dart';
import '../../data/scrapers/vidzee_scraper.dart';
import '../../data/scrapers/hexa_scraper.dart';
import '../../data/scrapers/vidapi_scraper.dart';
import 'source_gate.dart';
import 'streamed_embed.dart';
import '../../core/play_sources.dart';
import '../../core/player_url_builder.dart';
import '../../core/progress_script.dart';
import '../../core/providers.dart';
import '../../core/resume_guard.dart';
import '../../core/screen_orientation.dart';
import '../../core/settings_service.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../services/display_channel.dart';
import '../../services/introdb/introdb_models.dart';
import '../../services/introdb/skip_controller.dart';
import '../../services/tv_channel.dart';
import '../../shared/logger.dart';
import 'direct_player_screen.dart';
import 'next_episode.dart';
import 'skip_segment_button.dart';
import 'tv_player_osd.dart';
import 'widgets/player_audio_subtitles_dialog.dart';
import 'widgets/player_bottom_actions.dart';
import 'widgets/player_brightness_slider.dart';
import 'widgets/player_center_transport.dart';
import 'widgets/player_episodes_sheet.dart';
import 'widgets/player_speed_dialog.dart';
import 'widgets/player_top_bar.dart';
import '../../shared/tv_widgets.dart';
import '../details/details_screen.dart' show seasonDetailsProvider;

/// Set with --dart-define=BRIDGE_SELFTEST=true to fire a synthetic bridge
/// message once the page loads. Proves the JS → Dart → SQLite path without
/// depending on the third-party player rendering anything.
const bool kBridgeSelfTest = bool.fromEnvironment('BRIDGE_SELFTEST');

/// Debug override for the resume behaviour, e.g.
///   --dart-define=RESUME_OVERRIDE=Always
/// Lets the resume path be verified without tapping a dialog button by hand.
const String kResumeOverride = String.fromEnvironment('RESUME_OVERRIDE');

/// P2 debug hooks (same idea as `RESUME_OVERRIDE`): start on a given source /
/// server, and drive the switch, fallback and auto-advance paths from the
/// command line so logcat shows them without pixel-tapping a popup menu.
const String kPlayerSourceOverride = String.fromEnvironment('PLAYER_SOURCE');
const String kPlayerServerOverride = String.fromEnvironment('PLAYER_SERVER');
const bool kSwitchDemo = bool.fromEnvironment('PLAYER_SWITCH_DEMO');
const bool kFallbackDemo = bool.fromEnvironment('PLAYER_FALLBACK_DEMO');
const bool kAutoNextDemo = bool.fromEnvironment('PLAYER_AUTONEXT_DEMO');

/// --dart-define=ADSHIELD_DEMO=true : after the embed loads, deliberately try to
/// navigate the main frame to a known ad URL from inside the page. Proves the
/// shield's interception path works (positive control) instead of inferring it
/// from "no ad happened to appear".
const bool kAdShieldDemo = bool.fromEnvironment('ADSHIELD_DEMO');

/// The Android WebView's default UA is not a browser UA; embeds behave more
/// predictably when it looks like Chrome on Android.
const String _kUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

/// How long a source gets to start rendering before it is considered failed
/// (the Kotlin app has no timeout; this is the one behaviour added on purpose so
/// "switching source mid-playback recovers" also covers a dead host).
const Duration kSourceLoadTimeout = Duration(seconds: 25);

class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({
    super.key,
    required this.itemId,
    required this.itemType,
    this.season = 1,
    this.episode = 1,
    this.source,
    this.resumeAtMs,
  });

  final int itemId;
  final String itemType;
  final int season;
  final int episode;
  final PlaySource? source;

  /// Resume position handed over by another player (the native path hands off
  /// when a stream cannot seek). When set, playback starts there without
  /// asking again — the user already answered the prompt once.
  final int? resumeAtMs;

  /// Dispatch to the right player for [source]'s [SourceKind].
  ///
  /// `direct` sources (the `Auto` debrid resolver) hand back a range-served
  /// `application/octet-stream` MKV, which Chromium cannot demux in a `<video>`
  /// tag — so they need libmpv via `DirectPlayerScreen`. Everything else is an
  /// embed page and stays here.
  ///
  /// Returning a widget rather than pushing a route keeps the transition
  /// identical and means a source change never has to pop/push.
  static Widget route({
    required int itemId,
    required String itemType,
    required PlaybackSettings settings,
    int season = 1,
    int episode = 1,
    PlaySource? source,
  }) {
    // The PLAYER_SOURCE demo hook must win here too, otherwise a build that
    // pins an embed source still routes to the native player because the saved
    // setting says `Auto`.
    final resolved =
        source ??
        (kPlayerSourceOverride.isNotEmpty
            ? PlaySource.values.firstWhere(
                (s) =>
                    s.label.toLowerCase() ==
                    kPlayerSourceOverride.toLowerCase(),
                orElse: () => settings.source,
              )
            : settings.source);
    // Both of these embeds are only shells around a plain HTTP API: resolve
    // them and play natively, falling back to the WebView if the API changed.
    if (resolved == PlaySource.vidzee) {
      return NativeSourceGate(
        itemId: itemId,
        itemType: itemType,
        season: season,
        episode: episode,
        scraper: VidzeeScraper(),
        fallbackSource: PlaySource.vidzee,
      );
    }
    if (resolved == PlaySource.vidapi) {
      return NativeSourceGate(
        itemId: itemId,
        itemType: itemType,
        season: season,
        episode: episode,
        scraper: VidApiScraper(),
        fallbackSource: PlaySource.vidapi,
      );
    }
    if (resolved == PlaySource.hexa) {
      return NativeSourceGate(
        itemId: itemId,
        itemType: itemType,
        season: season,
        episode: episode,
        scraper: HexaScraper(),
        fallbackSource: PlaySource.hexa,
      );
    }
    if (resolved.kind == SourceKind.direct) {
      return DirectPlayerScreen(
        itemId: itemId,
        itemType: itemType,
        season: season,
        episode: episode,
      );
    }
    return PlayerScreen(
      itemId: itemId,
      itemType: itemType,
      season: season,
      episode: episode,
      source: resolved,
    );
  }

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> {
  WebViewController? _controller;

  bool _loading = true;
  String? _error;
  int _startAtSeconds = 0;

  /// When the current URL was loaded. The resume guard needs it to tell "the
  /// seek has not landed yet" from "the user rewound".
  DateTime? _openedAt;

  /// The user answered "Start over", which makes a low position intentional.
  bool _userStartedOver = false;
  bool _showResumePrompt = false;
  int _historyProgressMs = 0;

  /// Stored duration for this title, so embed progress writes can be held
  /// to the same strictness as the native player: an embed reporting a
  /// 30 s "duration" must not shrink a 2 h film's row.
  int _historyDurationMs = 0;

  /// Immutable progress floor (position stored at open) — writes below it
  /// are refused unless [_resetAllowed].
  int _storedProgressFloorMs = 0;

  /// True only when resume behaviour is "Always Start Over" ('Never'):
  /// the single sanctioned progress reset. See core/resume_guard.dart.
  bool _resetAllowed = false;
  String _title = '';
  String? _posterPath;
  String? _imdbId;
  int? _tvdbId;

  // ── TheIntroDB segments & per-session skip state ──────────────────────────
  MediaSegments _introSegments = MediaSegments.empty;
  final Set<SkipSegment> _dismissedSegments = {};
  final Set<SkipSegment> _autoSkippedSegments = {};
  SkipDecision? _activeSkipDecision;

  int _dynSeason = 1;
  int _dynEpisode = 1;
  String? _episodeTitle;

  PlaySource _source = PlaySource.vidfast;
  String?
  _serverOverride; // this session's picker value; null = use the setting

  int _bridgeMessages = 0;
  bool _uiVisible = true;
  Timer? _hideTimer;
  Timer? _loadTimer;
  bool _pageFinished = false;
  bool _demosStarted = false;

  /// `PLAYER_DEMO=rate` sets 1.5x 12 s after the page loads, so the JS control
  /// path can be proven without hunting tap coordinates on a device.
  static const String _playerDemo = String.fromEnvironment('PLAYER_DEMO');
  bool _playerDemoDone = false;

  // ── embedded <video> state, pushed by the JS control surface ────────────
  double _posSec = 0;
  double _durSec = 0;
  bool _paused = true;
  double _rate = 1;
  double _brightness = 0.5;

  /// Screen lock: the overlay stops auto-hiding and swallows taps so a stray
  /// touch cannot pause or scrub mid-film.
  bool _locked = false;

  /// Where the WebView currently is — the ad shield allows navigation inside
  /// this host (and the source's host family) and blocks everything else.
  String? _pageHost;

  /// The URL this controller was created for, used to decide whether the
  /// streamed.pk takeover script applies.
  String? _loadedUrl;
  int _blockedNavigations = 0;
  bool _adShieldDemoDone = false;

  /// `${season}:${episode}` of the episode we already auto-advanced past, so a
  /// repeated 10 s report does not advance twice.
  String? _advancedFor;

  /// season number → season details (`tv/{id}/season/{n}`), the episode-title cache.
  final Map<int, SeasonDetails> _seasonCache = {};
  List<Season> _seasons = const [];
  bool _isTv = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(playbackSettingsProvider);
    final initial = widget.source ?? settings.source;
    final resolved = initial.kind == SourceKind.embed
        ? initial
        : PlaySource.values.firstWhere(
            (s) => s.enabled && s.kind == SourceKind.embed,
            orElse: () => PlaySource.vidfast,
          );
    _source = kPlayerSourceOverride.isNotEmpty
        ? PlaySource.values.firstWhere(
            (s) => s.label.toLowerCase() == kPlayerSourceOverride.toLowerCase(),
            orElse: () => resolved,
          )
        : resolved;
    if (kPlayerServerOverride.isNotEmpty)
      _serverOverride = kPlayerServerOverride;
    _isTv = ref.read(isTvProvider);
    unawaited(
      DisplayChannel.getBrightness().then((b) {
        if (mounted) setState(() => _brightness = b);
      }),
    );
    // Refcounted: a handoff between players keeps landscape (see
    // core/screen_orientation.dart).
    unawaited(ScreenOrientation.instance.acquire(tv: _isTv));
    // A TV dims and starts its screensaver on its own idle timer, which would
    // blank a paused title. The flag lives in MainActivity (tmovies/tv channel).
    if (_isTv) unawaited(TvChannel.keepScreenOn(true));
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    if (_isTv) unawaited(TvChannel.keepScreenOn(false));
    _hideTimer?.cancel();
    _loadTimer?.cancel();
    unawaited(ScreenOrientation.instance.release());
    super.dispose();
  }

  // ── fullscreen ────────────────────────────────────────────────────────────
  // Landscape + immersive bars (Kotlin parity: SENSOR_LANDSCAPE +
  // `hide(systemBars())` with BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE) is owned by
  // `core/screen_orientation.dart`. Refcounted because a handoff — gate →
  // native, native → embed, source switch — is a `pushReplacement`, so the
  // incoming screen's `initState` runs *before* the outgoing screen's
  // `dispose`; two independent writers interleave as landscape-then-portrait.

  // ── TV build path ──────────────────────────────────────────────────────────

  /// The 10-foot player: video, a D-pad OSD, and no gestures.
  ///
  /// Everything the phone does by touch maps to a key here (see
  /// `core/tv_osd_keys.dart`): LEFT/RIGHT seek ±10 s, OK plays/pauses, UP opens
  /// the episode list, media keys 85/126/127/89/90 work with the OSD closed.
  /// The resume prompt, ad shield and progress bridge are all untouched — they
  /// live below this layer.
  Widget _buildTv(BuildContext context, PlaybackSettings settings) {
    final position = Duration(milliseconds: (_posSec * 1000).round());
    final duration = Duration(milliseconds: (_durSec * 1000).round());
    final hasSkipPrompt =
        _activeSkipDecision != null &&
        _activeSkipDecision!.kind == SkipActionKind.showPrompt;

    final nextEp = widget.itemType == 'tv'
        ? nextEpisode(
            season: _dynSeason,
            episode: _dynEpisode,
            seasons: _seasons,
          )
        : null;
    final hasNextEpisode = nextEp != null;

    String? seasonEpisodeLabel;
    if (widget.itemType == 'tv') {
      seasonEpisodeLabel = 'S$_dynSeason: E$_dynEpisode';
      if (_episodeTitle != null && _episodeTitle!.isNotEmpty) {
        seasonEpisodeLabel = '$seasonEpisodeLabel "$_episodeTitle"';
      }
    }

    final actions = TvPlayerOsdActions(
      onPlayPause: () => unawaited(_control('toggle')),
      onSeekBy: (s) => unawaited(_control('seekBy', s)),
      onPlayFromBeginning: () => unawaited(_control('seek:0')),
      onNextEpisode: hasNextEpisode ? _goNextEpisode : null,
      onSources: () => unawaited(_showTvSourceDialog()),
      onEpisodes: widget.itemType == 'tv' ? _showEpisodesSheet : null,
      onSkipSegment: hasSkipPrompt ? _executeSkipSegment : null,
      onClose: () => Navigator.of(context).maybePop(),
    );

    return PopScope(
      // The player owns its own BACK step: OSD open → close it, otherwise let
      // the route pop. Registered on TV only; the phone keeps the system default.
      canPop: !_uiVisible,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          // The route popped because the OSD was closed: still worth a line, so
          // an evidence run can see both halves of the ladder.
          log('tv back: pop-route (player, system pop)');
          return;
        }
        await _tvBack();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: TvPlayerKeyLayer(
          osdVisible: _uiVisible,
          onPlayPause: () => unawaited(_control('toggle')),
          onSeekBy: (s) => unawaited(_control('seekBy', s)),
          onShowOsd: () {
            if (!_uiVisible) setState(() => _uiVisible = true);
            _resetHideTimer();
          },
          onEpisodes: widget.itemType == 'tv' ? _showEpisodesSheet : null,
          onSkipSegment: hasSkipPrompt ? _executeSkipSegment : null,
          child: Stack(
            children: [
              if (_error != null)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                )
              else ...[
                if (_controller != null)
                  // No GestureDetector on TV: a WebView that keeps focus would eat
                  // the D-pad, so the only thing above it is the OSD.
                  IgnorePointer(child: WebViewWidget(controller: _controller!)),
                if (_loading || _controller == null)
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 24,
                        vertical: 16,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 36,
                            height: 36,
                            child: CircularProgressIndicator(
                              strokeWidth: 3.0,
                              valueColor: AlwaysStoppedAnimation<Color>(
                                kPrimaryAccent,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            _source.label.isEmpty
                                ? 'Loading video…'
                                : 'Loading ${_source.label}…',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              TvSkipPromptBanner(
                decision: _activeSkipDecision,
                osdVisible: _uiVisible,
              ),
              TvPlayerOsd(
                visible: _uiVisible,
                playing: !_paused,
                position: position,
                duration: duration,
                title: _title,
                subtitle: _episodeTitle ?? _source.label,
                seasonEpisodeLabel: seasonEpisodeLabel,
                buffering: _loading,
                showNextEpisode: hasNextEpisode,
                onOsdInteraction: _resetHideTimer,
                skipLabel: hasSkipPrompt ? _activeSkipDecision!.label : null,
                actions: actions,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _tvBack() async {
    if (_uiVisible) {
      setState(() => _uiVisible = false);
      _hideTimer?.cancel();
      log('tv back: close-overlay (player OSD)');
      return;
    }
    log('tv back: pop-route (player)');
    if (mounted) Navigator.of(context).maybePop();
  }

  /// Source change: reloads with the new server, keeping the playhead.
  Future<void> _reloadForSource() async {
    _hideTimer?.cancel();
    await _bootstrap();
  }

  /// 3 s on a phone (Kotlin parity), 5 s on a TV: at 10 feet the OSD is read,
  /// not glanced at, and a remote user needs a beat between pressing DOWN and
  /// deciding what to press next.
  Duration get _uiHideDelay => ref.read(isTvProvider)
      ? const Duration(seconds: 8)
      : (_source == PlaySource.vidsuper
            ? const Duration(seconds: 5)
            : const Duration(seconds: 3));

  void _resetHideTimer() {
    _hideTimer?.cancel();
    if (_locked) return; // a locked overlay stays put until it is unlocked
    _hideTimer = Timer(_uiHideDelay, () {
      if (mounted) {
        setState(() => _uiVisible = false);
        log('player UI auto-hidden after ${_uiHideDelay.inMilliseconds}ms');
      }
    });
  }

  Future<void> _bootstrap() async {
    final repo = ref.read(movieRepoProvider);
    final settings = ref.read(playbackSettingsProvider);
    final profileId = ref.read(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);

    try {
      final details = await repo.getDetails(widget.itemId, widget.itemType);
      _title = details.displayTitle;
      _posterPath = details.posterPath;
      _seasons = details.seasons ?? const [];
      final extIds = await repo.getExternalIds(widget.itemId, widget.itemType);
      _imdbId = extIds.imdbId;
      _tvdbId = extIds.tvdbId;

      // ── resume decision (Android: only if progress > 30_000 ms) ──────────
      final history = await repo.getContinueWatchingItem(
        widget.itemId,
        profileId,
        ownerId,
      );
      final isMatchingEpisode =
          widget.itemType != 'tv' ||
          (history != null &&
              (history.season == null || history.season == widget.season) &&
              (history.episode == null || history.episode == widget.episode));

      final handedOff = widget.resumeAtMs;
      // Duration strictness on the handoff too: a native position past the
      // stored duration (or at its very end) is corrupt/finished, not a
      // resume point for the embed either.
      final handedUsable =
          handedOff != null &&
          handedOff > 0 &&
          isUsableResumePoint(
            progressMs: handedOff,
            durationMs: (history != null && isMatchingEpisode)
                ? history.durationMs
                : 0,
          );
      if (handedOff != null && handedOff > 0 && !handedUsable) {
        log(
          'resume decision: handed-off ${handedOff}ms rejected by duration '
          'check (stored ${history?.durationMs ?? 0}ms)',
        );
      }
      // Strict reset rule (shared with the native player): progress may
      // only ever move back toward 0 when the resume behaviour is
      // "Always Start Over" ('Never'). Captured now for the whole session.
      final effectiveBehavior = kResumeOverride.isNotEmpty
          ? kResumeOverride
          : settings.resumeBehavior;
      _resetAllowed = effectiveBehavior == 'Never';
      if (history != null && isMatchingEpisode) {
        _historyDurationMs = history.durationMs;
      }
      if (handedUsable) {
        // The native player handed this over because its stream could not
        // seek: start where the user asked, without a second prompt.
        _historyProgressMs = handedOff;
        _storedProgressFloorMs = handedOff;
        _startAtSeconds = handedOff ~/ 1000;
      } else if (history != null && isMatchingEpisode) {
        // Remember the stored position even below the 30 s resume threshold: the
        // row this screen writes on open must not replace a 20 s position with 0.
        // Clamp a corrupt pair (progress beyond its own duration) so the row
        // rewritten on open stays self-consistent.
        _historyProgressMs =
            history.durationMs > 0 && history.progressMs > history.durationMs
            ? history.durationMs
            : history.progressMs;
        _storedProgressFloorMs = _historyProgressMs;
        if (history.progressMs > 30000 &&
            isUsableResumePoint(
              progressMs: history.progressMs,
              durationMs: history.durationMs,
            )) {
          final behavior = kResumeOverride.isNotEmpty
              ? kResumeOverride
              : settings.resumeBehavior;
          switch (behavior) {
            case 'Always':
              _startAtSeconds = history.progressMs ~/ 1000;
            case 'Ask':
              _showResumePrompt = true;
            default:
              break;
          }
        }
      }

      _dynSeason = widget.season;
      _dynEpisode = widget.episode;

      log(
        'resume decision: history=${history?.progressMs ?? 0}ms '
        'behavior=${kResumeOverride.isNotEmpty ? kResumeOverride : settings.resumeBehavior} '
        'startAt=${_startAtSeconds}s prompt=$_showResumePrompt isMatching=$isMatchingEpisode',
      );

      // ── write continue-watching on open + drop from watchlist (parity) ────
      await repo.upsertContinueWatching(
        ContinueWatchingCompanion.insert(
          tmdbId: widget.itemId,
          profileId: profileId,
          ownerId: Value(ownerId),
          mediaType: widget.itemType,
          title: _title,
          posterPath: Value(_posterPath),
          season: Value(widget.itemType == 'tv' ? _dynSeason : null),
          episode: Value(widget.itemType == 'tv' ? _dynEpisode : null),
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          progressMs: Value(isMatchingEpisode ? _historyProgressMs : 0),
          // Keep the known duration: writing 0 here made the card show 0 % and
          // made the row impossible to resume from properly.
          durationMs: Value(isMatchingEpisode ? (history?.durationMs ?? 0) : 0),
        ),
      );
      log(
        'continue-watching row written for ${widget.itemId} (${widget.itemType})',
      );

      await repo.removeFromWatchlist(widget.itemId, profileId, ownerId);

      if (widget.itemType == 'tv') {
        final season = await _seasonDetails(_dynSeason);
        _episodeTitle = _titleOf(season, _dynEpisode);
        log(
          'player episode label: S$_dynSeason E$_dynEpisode "$_episodeTitle"',
        );
      }
      unawaited(_loadIntroSegments());
    } catch (e) {
      _error = 'Failed to load title: $e';
      log('details load failed: $e');
    }

    // Escape hatch: a demo run that cannot fetch details still has to load the
    // embed, otherwise nothing about the player can be verified offline.
    if (!mounted) return;

    // While the resume question is open, load the page paused: the embed
    // autoplays otherwise, and the user would be "watching" from 0 behind a
    // dialog that is about to move them somewhere else.
    final effective = _showResumePrompt
        ? settings.copyWith(autoplay: false)
        : settings;
    final url = PlayerUrlBuilder.build(
      itemId: widget.itemId,
      itemType: widget.itemType,
      season: _dynSeason,
      episode: _dynEpisode,
      settings: effective,
      startAt: _startAtSeconds,
      sourceOverride: _source,
      serverOverride: _serverOverride,
    );
    log('player URL built: $url');

    await _createController(url);
  }

  // ── episode-title cache ───────────────────────────────────────────────────
  Future<SeasonDetails?> _seasonDetails(int seasonNumber) async {
    final cached = _seasonCache[seasonNumber];
    if (cached != null) return cached;
    try {
      final sd = await ref
          .read(movieRepoProvider)
          .getSeasonDetails(widget.itemId, seasonNumber);
      _seasonCache[seasonNumber] = sd;
      log(
        'episode cache: season $seasonNumber -> ${sd.episodes.length} episodes',
      );
      return sd;
    } catch (e) {
      log('episode cache failed for season $seasonNumber: $e');
      return null;
    }
  }

  String? _titleOf(SeasonDetails? sd, int episode) {
    if (sd == null) return null;
    for (final e in sd.episodes) {
      if (e.episodeNumber == episode) return e.name;
    }
    return null;
  }

  String? _overviewOf(SeasonDetails? sd, int episode) {
    if (sd == null) return null;
    for (final e in sd.episodes) {
      if (e.episodeNumber == episode) return e.overview;
    }
    return null;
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

  Future<void> _createController(String url) async {
    _loadedUrl = url;
    PlatformWebViewControllerCreationParams params =
        const PlatformWebViewControllerCreationParams();
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
        mediaTypesRequiringUserAction: const <PlaybackMediaTypes>{},
      );
    }
    final controller = WebViewController.fromPlatformCreationParams(params);
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setUserAgent(_kUserAgent);
    await controller.setBackgroundColor(Colors.black);

    if (controller.platform is AndroidWebViewController) {
      // The embeds autoplay; without this Android blocks playback until a tap.
      await (controller.platform as AndroidWebViewController)
          .setMediaPlaybackRequiresUserGesture(false);
    }

    controller.addJavaScriptChannel(
      ProgressScript.channelName,
      onMessageReceived: (JavaScriptMessage message) {
        _onBridgeMessage(<dynamic>[message.message]);
      },
    );

    controller.setNavigationDelegate(
      NavigationDelegate(
        // Ad shield, part 1: the main frame may only stay inside the player's own
        // host family. Sub-frames are never blocked — players embed their own
        // iframes on third-party hosts and blocking those kills playback.
        onNavigationRequest: (request) {
          if (!request.isMainFrame) return NavigationDecision.navigate;
          final verdict = AdShield.mainFrameVerdict(
            request.url,
            sourceHost: Uri.tryParse(_source.host)?.host,
            pageHost: _pageHost,
          );
          if (verdict == ShieldVerdict.block) {
            _blockedNavigations++;
            log('adshield: blocked main-frame navigation -> ${request.url}');
            return NavigationDecision.prevent;
          }
          return NavigationDecision.navigate;
        },
        onPageStarted: (url) {
          _pageHost = Uri.tryParse(url)?.host ?? _pageHost;
          log('webview load start: $url');
          if (Platform.isIOS) {
            unawaited(
              controller.runJavaScript(_kInlineVideoShimJs).catchError((_) {}),
            );
          }
          // Inject as early as the plugin allows: window.open and click hijacks
          // must be neutralised before the embed's own scripts run.
          unawaited(_injectShield(controller, 'page started'));
        },
        onPageFinished: (url) async {
          _pageFinished = true;
          _loadTimer?.cancel();
          _pageHost = Uri.tryParse(url)?.host ?? _pageHost;
          log('webview load stop: $url');
          Timer(const Duration(seconds: 8), () {
            if (mounted && _loading) {
              setState(() => _loading = false);
            }
          });
          if (Platform.isIOS) {
            try {
              await controller.runJavaScript(_kInlineVideoShimJs);
            } catch (_) {}
          }
          await _injectShield(controller, 'page finished');
          await controller.runJavaScript(
            ProgressScript.build(expectedStartSeconds: _startAtSeconds),
          );
          log('progress script injected (expectedStart=${_startAtSeconds}s)');
          if (kBridgeSelfTest) {
            await Future<void>.delayed(const Duration(seconds: 3));
            await controller.runJavaScript(ProgressScript.selfTest);
            log('bridge self-test fired');
          }
          if (!_demosStarted) {
            // Once per run: otherwise every page-finished (including the one the
            // demo itself triggers) re-arms the sequence and the trace repeats.
            _demosStarted = true;
            if (kSwitchDemo) unawaited(_runSwitchDemo());
            if (kFallbackDemo) unawaited(_runFallbackDemo());
            if (kAutoNextDemo) unawaited(_runAutoNextDemo());
          }
          if (kAdShieldDemo && !_adShieldDemoDone) {
            _adShieldDemoDone = true;
            unawaited(_runAdShieldDemo(controller));
          }
        },
        onWebResourceError: (error) {
          log(
            'webview error: ${error.description} (${error.errorCode}) '
            'mainFrame=${error.isForMainFrame}',
          );
          if (error.isForMainFrame ?? false) {
            unawaited(
              _fallbackToNextSource('webview error ${error.errorCode}'),
            );
          }
        },
      ),
    );

    await controller.setOnConsoleMessage((message) {
      if (message.message.contains('Progress') ||
          message.message.contains('Player')) {
        log('embed console: ${message.message}');
      }
    });

    _pageFinished = false;
    _loadTimer?.cancel();
    _loadTimer = Timer(kSourceLoadTimeout, () {
      if (!_pageFinished) {
        unawaited(
          _fallbackToNextSource(
            'no page-finished within ${kSourceLoadTimeout.inSeconds}s',
          ),
        );
      }
    });

    await controller.loadRequest(Uri.parse(url));
    log(
      'ProgressBridge handler registered (channel ${ProgressScript.channelName})',
    );
    log(
      'player UI hide timer armed: ${_uiHideDelay.inMilliseconds}ms '
      '(source ${_source.label})',
    );
    _controller = controller;
    _resetHideTimer();
  }

  /// Ad shield, part 2: inject the script. Called on page-started (so the embed's
  /// early scripts cannot open a window first) and again on page-finished, since
  /// some players build their DOM late.
  Future<void> _injectShield(WebViewController controller, String when) async {
    try {
      await controller.runJavaScript(AdShield.script());
      log('adshield script injected ($when)');
    } catch (e) {
      log('adshield injection skipped ($when): $e');
    }
    // streamed.pk embeds: catch the minted manifest and take the page over.
    // Runs after the shield so the ad hooks are already in place.
    if (StreamedEmbed.matches(_loadedUrl ?? '')) {
      try {
        await controller.runJavaScript(StreamedEmbed.script());
        log('streamed takeover injected ($when)');
      } catch (e) {
        log('streamed takeover skipped ($when): $e');
      }
    }
  }

  void _rebuildUrl({
    PlaySource? source,
    String? server,
    int? startAt,
    bool? autoPlay,
  }) {
    final settings = ref.read(playbackSettingsProvider);
    final url = PlayerUrlBuilder.build(
      itemId: widget.itemId,
      itemType: widget.itemType,
      season: _dynSeason,
      episode: _dynEpisode,
      settings: autoPlay == null
          ? settings
          : settings.copyWith(autoplay: autoPlay),
      startAt: startAt ?? _startAtSeconds,
      sourceOverride: source ?? _source,
      serverOverride: server ?? _serverOverride,
    );
    setState(() {
      if (source != null) _source = source;
      if (server != null) _serverOverride = server;
      if (startAt != null) _startAtSeconds = startAt;
      _loading = true;
      _uiVisible = true;
    });
    _openedAt = DateTime.now();
    log('player URL rebuilt: $url');
    _pageFinished = false;
    _loadTimer?.cancel();
    _loadTimer = Timer(kSourceLoadTimeout, () {
      if (!_pageFinished) {
        unawaited(
          _fallbackToNextSource(
            'no page-finished within ${kSourceLoadTimeout.inSeconds}s',
          ),
        );
      }
    });
    _controller?.loadRequest(Uri.parse(url));
    _resetHideTimer();
  }

  // ── failure fallback across sources ───────────────────────────────────────
  Future<void> _fallbackToNextSource(String reason) async {
    if (!mounted) return;
    final next = nextEnabledSource(_source);
    if (next == null) {
      log(
        'source fallback exhausted: $_source is the last enabled source ($reason)',
      );
      if (mounted) setState(() => _error = 'Playback failed: $reason');
      return;
    }
    log('source fallback: ${_source.label} failed ($reason) -> ${next.label}');
    _rebuildUrl(source: next);
  }

  /// --dart-define=PLAYER_FALLBACK_DEMO=true : feed the fallback path a failure
  /// so the chain (Vidfast → Vidcore) is visible in logcat.
  Future<void> _runFallbackDemo() async {
    await Future<void>.delayed(const Duration(seconds: 5));
    log('FALLBACK DEMO: injecting a main-frame failure for ${_source.label}');
    await _fallbackToNextSource('demo: injected main-frame failure');
  }

  /// --dart-define=PLAYER_SWITCH_DEMO=true : switch source mid-playback, the way
  /// the top-bar menu does, and prove the new source's page loads.
  Future<void> _runSwitchDemo() async {
    await Future<void>.delayed(const Duration(seconds: 12));
    final next = nextEnabledSource(_source);
    if (next == null) {
      log('SWITCH DEMO: no other enabled source to switch to');
      return;
    }
    log(
      'SWITCH DEMO: switching ${_source.label} -> ${next.label} mid-playback',
    );
    _rebuildUrl(source: next);
  }

  /// --dart-define=PLAYER_AUTONEXT_DEMO=true : report the current episode as
  /// finished so the auto-advance path runs for real.
  Future<void> _runAutoNextDemo() async {
    await Future<void>.delayed(const Duration(seconds: 16));
    if (widget.itemType != 'tv') {
      log('AUTONEXT DEMO: not a TV item, nothing to advance');
      return;
    }
    log(
      'AUTONEXT DEMO: simulating "episode finished" for S$_dynSeason E$_dynEpisode',
    );
    await _persistProgress(600000, 600000, _dynSeason, _dynEpisode);
  }

  /// --dart-define=ADSHIELD_DEMO=true : positive control for the ad shield. Ask
  /// the page to navigate itself to an ad host (the same one observed on the
  /// device) and confirm the main frame stays put.
  Future<void> _runAdShieldDemo(WebViewController controller) async {
    await Future<void>.delayed(const Duration(seconds: 8));
    const adUrl = 'https://auroracode.lol/ad/adshield-demo';
    log('ADSHIELD DEMO: asking the page to navigate the main frame to $adUrl');
    try {
      await controller.runJavaScript("window.location.href = '$adUrl';");
    } catch (e) {
      log('ADSHIELD DEMO: injection failed: $e');
    }
    await Future<void>.delayed(const Duration(seconds: 6));
    log(
      'ADSHIELD DEMO: after the attempt the page is $_pageHost '
      '(blocks so far: $_blockedNavigations)',
    );
  }

  Future<void> _onBridgeMessage(List<dynamic> args) async {
    _bridgeMessages++;
    if (args.isEmpty) return;
    final raw = args.first;
    Map<String, dynamic> msg;
    try {
      msg = raw is String
          ? jsonDecode(raw) as Map<String, dynamic>
          : Map<String, dynamic>.from(raw as Map);
    } catch (e) {
      log('bridge message unparsable: $raw');
      return;
    }

    switch (msg['action']) {
      case 'progress':
        final currentMs = (msg['progressMs'] as num?)?.toInt() ?? 0;
        final durationMs = (msg['durationMs'] as num?)?.toInt() ?? 0;
        final s = (msg['season'] as num?)?.toInt() ?? 0;
        final e = (msg['episode'] as num?)?.toInt() ?? 0;
        log(
          'bridge#$_bridgeMessages progress ${currentMs}ms / ${durationMs}ms (s=$s e=$e)',
        );
        if (currentMs > 0 || durationMs > 0) {
          if (_loading && mounted) {
            setState(() => _loading = false);
          }
          if (currentMs > 0 && durationMs > 0) {
            await _persistProgress(currentMs, durationMs, s, e);
          }
        }
      case 'ui':
        // The embed tells us when its own controls appear (Kotlin: syncUiVisibility).
        final visible = msg['visible'] == true;
        if (mounted) {
          setState(() => _uiVisible = visible);
          if (visible) _resetHideTimer();
        }
      case 'streamed':
        final event = msg['event']?.toString() ?? '';
        final detail = msg['detail']?.toString() ?? '';
        log(
          'streamed#$_bridgeMessages $event${detail.isEmpty ? "" : " ($detail)"}',
        );
        if (event == 'playing') {
          _loadTimer?.cancel();
          _bridgeMessages++;
          if (_loading && mounted) {
            setState(() => _loading = false);
          }
        }
      case 'postmessage':
        log('bridge#$_bridgeMessages embed postMessage: ${msg['data']}');
      case 'state':
        final pos = (msg['currentTime'] as num?)?.toDouble() ?? 0;
        final dur = (msg['duration'] as num?)?.toDouble() ?? 0;
        final rate = (msg['rate'] as num?)?.toDouble() ?? 1;
        if (!mounted) return;
        if (rate != _rate) log('state: playbackRate now ${rate}x');
        if (_playerDemo == 'rate' && !_playerDemoDone && dur > 0) {
          _playerDemoDone = true;
          Timer(const Duration(seconds: 6), () => _control('rate', 1.5));
        }
        setState(() {
          _posSec = pos;
          if (dur > 0) _durSec = dur;
          _paused = msg['paused'] == true;
          _rate = rate;
          if ((pos > 0 || dur > 0) && _loading) {
            _loading = false;
          }
        });
        _evaluateIntroSkip((pos * 1000).round(), (_durSec * 1000).round());
      case 'adshield':
        log('adshield: ${msg['what']} ${msg['detail']}');
      default:
        log('bridge#$_bridgeMessages unknown action: $msg');
    }
  }

  Future<void> _persistProgress(
    int currentMs,
    int durationMs,
    int dynS,
    int dynE,
  ) async {
    // The embed autoplays the moment the page loads, which means it is already
    // reporting progress *underneath* the "Resume playback?" dialog. Writing
    // those readings is how a saved 2m 15s became 10s: the user had not answered
    // yet, so there was no resume target to guard against. Nothing may be
    // persisted until the question is settled.
    if (_showResumePrompt) {
      log('progress write skipped: resume prompt is open (${currentMs}ms)');
      return;
    }

    // Episode changed inside the embed: a new episode is a new progress
    // context, so the strict floor resets with it (before the guard runs,
    // or the new episode's first positions would be refused forever).
    {
      final s0 = dynS > 0 ? dynS : _dynSeason;
      final e0 = dynE > 0 ? dynE : _dynEpisode;
      if (widget.itemType == 'tv' && (s0 != _dynSeason || e0 != _dynEpisode)) {
        _storedProgressFloorMs = 0;
        _historyProgressMs = 0;
        _historyDurationMs = 0;
      }
    }

    // The embed reports its own <video> clock, and the first readings arrive
    // before its startAt seek has been applied — usually 0 s or a few seconds.
    // Writing those is what turned a saved 1m 7s into 0 s. See core/resume_guard.
    final guarded = progressToPersist(
      positionMs: currentMs,
      durationMs: durationMs,
      expectedStartMs: _startAtSeconds * 1000,
      storedMs: _storedProgressFloorMs,
      storedDurationMs: _historyDurationMs,
      elapsedSinceOpenMs: _openedAt == null
          ? 0
          : DateTime.now().difference(_openedAt!).inMilliseconds,
      allowReset: _resetAllowed,
    );
    if (guarded == null) {
      log(
        'progress write skipped: ${currentMs}ms below the '
        '${_startAtSeconds}s resume target (still settling)',
      );
      return;
    }
    currentMs = guarded;

    final repo = ref.read(movieRepoProvider);
    final profileId = ref.read(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);

    final s = dynS > 0 ? dynS : _dynSeason;
    final e = dynE > 0 ? dynE : _dynEpisode;
    if (widget.itemType == 'tv' && (s != _dynSeason || e != _dynEpisode)) {
      // The embed moved to another episode on its own (its own next button).
      _dynSeason = s;
      _dynEpisode = e;
      final sd = await _seasonDetails(s);
      _episodeTitle = _titleOf(sd, e);
      log('episode changed inside the embed -> S$s E$e "$_episodeTitle"');
      unawaited(_loadIntroSegments());
    }

    // Duration lock, same rule as the native player: adopt the embed's
    // duration only when it agrees with the stored one (same cut). The
    // embed previously wrote whatever its <video> reported, so one advert
    // report shrank a 2 h film's row to seconds.
    final trustedMs = trustedDurationMs(
      reportedMs: durationMs,
      storedMs: _historyDurationMs,
    );
    final persistMs = currentMs > trustedMs ? trustedMs : currentMs;
    await repo.upsertContinueWatching(
      ContinueWatchingCompanion.insert(
        tmdbId: widget.itemId,
        profileId: profileId,
        ownerId: Value(ownerId),
        mediaType: widget.itemType,
        title: _title,
        posterPath: Value(_posterPath),
        season: Value(widget.itemType == 'tv' ? s : null),
        episode: Value(widget.itemType == 'tv' ? e : null),
        episodeTitle: Value(_episodeTitle),
        episodeOverview: Value(_overviewOf(_seasonCache[s], e)),
        progressMs: Value(persistMs),
        durationMs: Value(trustedMs),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    _historyProgressMs = persistMs;
    _historyDurationMs = trustedMs;
    log(
      'DB continue_watching upserted: ${widget.itemId} progressMs=$persistMs durationMs=$trustedMs (reported $durationMs)',
    );

    await _maybeAutoAdvance(persistMs, trustedMs, s, e);
  }

  /// "An episode ending advances to the next with the correct URL."
  Future<void> _maybeAutoAdvance(
    int currentMs,
    int durationMs,
    int s,
    int e,
  ) async {
    final settings = ref.read(playbackSettingsProvider);
    if (widget.itemType != 'tv' || !settings.autoNext) return;
    if (!episodeFinished(currentMs, durationMs)) return;

    final key = '$s:$e';
    if (_advancedFor == key) return;

    var seasons = _seasons;
    if (seasons.isEmpty) {
      // Details never loaded (API hiccup): derive what we can from the season
      // being played, so an episode boundary inside it still advances.
      final sd = await _seasonDetails(s);
      if (sd == null) {
        log('auto-advance: no season data for S${s}E${e} — cannot advance');
        return;
      }
      seasons = [
        Season(
          id: sd.id,
          seasonNumber: sd.seasonNumber,
          episodeCount: sd.episodes.length,
        ),
      ];
      log(
        'auto-advance: details missing, using season ${sd.seasonNumber} '
        'with ${sd.episodes.length} episodes',
      );
    }
    final next = nextEpisode(season: s, episode: e, seasons: seasons);
    if (next == null) {
      log('auto-advance: S${s}E${e} finished, no next episode in this series');
      _advancedFor = key;
      return;
    }

    _advancedFor = key;
    log(
      'auto-advance: S${s}E${e} finished at ${currentMs}ms/$durationMs ms -> $next',
    );
    await _advanceTo(next.season, next.episode);
  }

  Future<void> _advanceTo(int season, int episode) async {
    final profileId = ref.read(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);
    final sd = await _seasonDetails(season);
    final title = _titleOf(sd, episode);

    setState(() {
      _dynSeason = season;
      _dynEpisode = episode;
      _episodeTitle = title;
      _startAtSeconds = 0;
    });
    unawaited(_loadIntroSegments());

    await ref
        .read(movieRepoProvider)
        .upsertContinueWatching(
          ContinueWatchingCompanion.insert(
            tmdbId: widget.itemId,
            profileId: profileId,
            ownerId: Value(ownerId),
            mediaType: widget.itemType,
            title: _title,
            posterPath: Value(_posterPath),
            season: Value(season),
            episode: Value(episode),
            episodeTitle: Value(title),
            episodeOverview: Value(_overviewOf(sd, episode)),
            progressMs: const Value(0),
            durationMs: const Value(0),
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );

    log('auto-advance: continue-watching moved to S$season E$episode "$title"');
    _rebuildUrl(startAt: 0);
  }

  // ── pickers ───────────────────────────────────────────────────────────────
  Future<void> _pickServer(String serverName) async {
    final service = ref.read(settingsServiceProvider);
    if (_source == PlaySource.vidcore) {
      await service.setPreferredVidcoreServer(serverName);
    } else {
      await service.setPreferredServer(serverName);
    }
    ref.read(playbackSettingsProvider.notifier).set(service.playback);
    log('server picked: $serverName (${_source.label})');
    _rebuildUrl(server: serverName);
  }

  Future<void> _pickSubtitle(String lang) async {
    final service = ref.read(settingsServiceProvider);
    await service.setSubtitleLang(lang);
    ref.read(playbackSettingsProvider.notifier).set(service.playback);
    log('subtitle picked: $lang (${kSubtitleCodes[lang]})');
    _rebuildUrl();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(playbackSettingsProvider);
    // TV: a separate build path with the shared D-pad OSD. The phone path below
    // is untouched — this branch returns before any of it runs.
    if (ref.watch(isTvProvider)) return _buildTv(context, settings);

    final currentServer =
        _serverOverride ?? PlayCatalog.serverFor(_source, settings);
    final servers = PlayCatalog.serversFor(_source);

    // Full-bleed video: a body SafeArea applies the display-cutout inset on
    // the punch-hole side only, which shifted the whole stack and left a black
    // strip on that edge. Inset the *controls* symmetrically instead.
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        left: false,
        right: false,
        top: false,
        bottom: false,
        child: Stack(
          children: [
            if (_error != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(_error!, textAlign: TextAlign.center),
                ),
              )
            else ...[
              if (_controller != null)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_locked) return;
                    setState(() => _uiVisible = !_uiVisible);
                    if (_uiVisible) _resetHideTimer();
                  },
                  onDoubleTapDown: (details) {
                    if (_locked) return;
                    final width = MediaQuery.of(context).size.width;
                    if (details.globalPosition.dx < width / 2) {
                      unawaited(_control('seekBy', -10));
                    } else {
                      unawaited(_control('seekBy', 10));
                    }
                  },
                  child: WebViewWidget(controller: _controller!),
                ),
              if (_loading || _controller == null)
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 16,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 36,
                          height: 36,
                          child: CircularProgressIndicator(
                            strokeWidth: 3.0,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              kPrimaryAccent,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _source.label.isEmpty
                              ? 'Loading video…'
                              : 'Loading ${_source.label}…',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],

            // ── top bar (auto-hides after 3 s / 5 s on Vidsuper) ────────────
            if (_uiVisible && !_locked)
              PlayerTopBar(
                itemType: widget.itemType,
                title: _title.isEmpty ? _source.label : _title,
                season: _dynSeason,
                episode: _dynEpisode,
                episodeTitle: _episodeTitle,
                locked: _locked,
                onBack: () => Navigator.of(context).maybePop(),
                onToggleLock: _toggleLock,
              ),

            if (_uiVisible && !_locked)
              PlayerBrightnessSlider(
                brightness: _brightness,
                onChanged: (b) {
                  setState(() => _brightness = b);
                  unawaited(DisplayChannel.setBrightness(b));
                  _resetHideTimer();
                },
              ),

            if (_uiVisible && !_locked)
              Positioned.fill(
                child: PlayerCenterTransport(
                  playing: !_paused,
                  onRewind: () => unawaited(_control('seekBy', -10)),
                  onTogglePlay: () => unawaited(_control('toggle')),
                  onForward: () => unawaited(_control('seekBy', 10)),
                ),
              ),

            if (_uiVisible && !_locked)
              PlayerBottomControls(
                itemType: widget.itemType,
                positionSeconds: _posSec,
                durationSeconds: _durSec,
                playbackSpeed: _rate,
                introSegments: _introSegments,
                hasNextEpisode: _hasNextTvEpisode,
                onScrubChanged: (v) => setState(() => _posSec = v),
                onScrubEnd: (v) => unawaited(_control('seek', v)),
                onTapSpeed: _showSpeedDialog,
                onTapEpisodes: widget.itemType == 'tv'
                    ? () => unawaited(_showEpisodesSheet())
                    : null,
                onTapAudioSubtitles: () => unawaited(
                  _showAudioSubtitlesDialog(
                    settings: settings,
                    servers: servers,
                    currentServer: currentServer,
                  ),
                ),
                onTapNextEpisode: _hasNextTvEpisode
                    ? () => unawaited(_goNextEpisode())
                    : null,
              ),

            // ── lock shield ────────────────────────────────────────────────
            // While locked, a full-screen opaque layer eats every tap; only the
            // padlock stays reachable, so nothing can pause or scrub by accident.
            if (_locked) PlayerLockShield(onUnlock: _toggleLock),

            if (!_locked && !_showResumePrompt)
              SkipSegmentOverlay(
                decision: _activeSkipDecision,
                uiVisible: _uiVisible,
                bottomOffsetWhenUiVisible: 128,
                bottomOffsetWhenUiHidden: 28,
                rightInset: cutout,
                bottomInset: mq.padding.bottom,
                onSkip: _executeSkipSegment,
                onDismiss: _dismissSkipSegment,
              ),

            // ── debug chip (debug builds only: it must not show in front of
            //    anyone using the release build) ──────────────────────────────
            if (kDebugMode)
              Positioned(
                bottom: 6,
                right: 10,
                child: Text(
                  '${_source.label}  bridge:$_bridgeMessages  startAt:${_startAtSeconds}s  '
                  'sub:${settings.subCode.isEmpty ? "off" : settings.subCode}  '
                  'ads:$_blockedNavigations',
                  style: const TextStyle(fontSize: 10, color: Colors.white38),
                ),
              ),

            // ── resume prompt ───────────────────────────────────────────────
            if (_showResumePrompt)
              Container(
                color: Colors.black54,
                child: Center(
                  child: AlertDialog(
                    backgroundColor: kBackgroundCard,
                    title: const Text('Resume playback?'),
                    content: Text(
                      'You left off at ${_formatHms(_historyProgressMs)}.',
                      style: const TextStyle(color: kTextMuted),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _showResumePrompt = false;
                            _userStartedOver = true;
                          });
                          _rebuildUrl(startAt: 0);
                        },
                        child: const Text('Start over'),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: kPrimaryAccent,
                        ),
                        onPressed: () {
                          setState(() => _showResumePrompt = false);
                          _rebuildUrl(
                            startAt: _historyProgressMs ~/ 1000,
                            autoPlay: true,
                          );
                        },
                        child: const Text('Resume'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ── native transport overlay (§3.6) ──────────────────────────────────────
  /// Drives the embed's own `<video>` through `window.TMoviesControl`. Every
  /// call is best-effort: with no video yet it is a no-op and the next 1 Hz
  /// state push corrects the UI.
  Future<void> _control(String action, [num? value]) async {
    final c = _controller;
    if (c == null) return;
    log('control: $action ${value ?? ''}');
    await c.runJavaScript(
      'window.TMoviesControl && '
      'window.TMoviesControl.cmd("$action", ${value ?? 'null'});',
    );
    _resetHideTimer();
  }

  void _toggleLock() {
    setState(() => _locked = !_locked);
    if (_locked) {
      _hideTimer?.cancel();
    } else {
      _uiVisible = true;
      _resetHideTimer();
    }
  }

  void _showSpeedDialog() {
    _hideTimer?.cancel();
    unawaited(
      PlayerSpeedSheet.show(
        context,
        currentSpeed: _rate,
        onSpeedChanged: (speed) {
          if (!mounted) return;
          setState(() => _rate = speed);
          unawaited(_control('rate', speed));
        },
      ).whenComplete(() {
        if (mounted) _resetHideTimer();
      }),
    );
  }

  Future<void> _showAudioSubtitlesDialog({
    required PlaybackSettings settings,
    required List<PlayServer> servers,
    required String currentServer,
  }) async {
    _hideTimer?.cancel();
    final subOptions = <TrackOption>[
      for (final lang in kSubtitleCodes.keys)
        if (lang != 'Off')
          TrackOption(
            id: lang,
            label: lang == 'English' ? 'English (CC)' : lang,
          ),
    ];
    final currentSubId = settings.subtitleLang == 'Off'
        ? null
        : settings.subtitleLang;

    final result = await PlayerAudioSubtitlesDialog.show(
      context,
      audioOptions: const [
        TrackOption(id: 'default', label: 'English [Original]'),
      ],
      initialAudioId: 'default',
      subtitleOptions: subOptions,
      initialSubtitleId: currentSubId,
      bottomLeftExtra: _embedServerSourceControls(
        servers: servers,
        currentServer: currentServer,
      ),
      onPause: () => unawaited(_control('pause')),
      onResume: () {
        if (mounted) {
          unawaited(_control('play'));
        }
      },
    );
    if (!mounted) return;
    if (result != null) {
      final chosenLang = result.subtitleId ?? 'Off';
      if (chosenLang != settings.subtitleLang) {
        _pickSubtitle(chosenLang);
      }
    }
    _resetHideTimer();
  }

  Widget _embedServerSourceControls({
    required List<PlayServer> servers,
    required String currentServer,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PopupMenuButton<String>(
          color: kBackgroundCard,
          icon: const Icon(Icons.dns_outlined, color: Colors.white70),
          tooltip: 'Server',
          onSelected: (srv) {
            Navigator.of(context).pop();
            _pickServer(srv);
          },
          itemBuilder: (_) => [
            for (final s in servers)
              PopupMenuItem(
                value: s.name,
                child: Row(
                  children: [
                    if (s.name == currentServer)
                      const Icon(Icons.check, size: 16, color: Colors.white),
                    const SizedBox(width: 6),
                    Text(s.name),
                  ],
                ),
              ),
          ],
        ),
        PopupMenuButton<PlaySource>(
          color: kBackgroundCard,
          icon: const Icon(Icons.swap_horiz, color: Colors.white70),
          tooltip: 'Source',
          onSelected: (s) {
            Navigator.of(context).pop();
            log('source picked: ${s.label}');
            if (s.kind == SourceKind.direct) {
              Navigator.of(context).pushReplacement(
                MaterialPageRoute<void>(
                  builder: (_) => DirectPlayerScreen(
                    itemId: widget.itemId,
                    itemType: widget.itemType,
                    season: _dynSeason,
                    episode: _dynEpisode,
                  ),
                ),
              );
              return;
            }
            _rebuildUrl(source: s);
          },
          itemBuilder: (_) => PlaySource.values
              .where((s) => s.enabled)
              .map(
                (s) => PopupMenuItem(
                  value: s,
                  child: Row(
                    children: [
                      if (s == _source)
                        const Icon(Icons.check, size: 16, color: Colors.white),
                      const SizedBox(width: 6),
                      Text(s.label),
                    ],
                  ),
                ),
              )
              .toList(),
        ),
      ],
    );
  }

  Future<void> _showTvSourceDialog() async {
    _hideTimer?.cancel();
    final sources = PlaySource.values.where((s) => s.enabled).toList();
    final picked = await showTvChoiceDialog<PlaySource>(
      context,
      title: 'Select Source',
      choices: sources
          .map(
            (s) => TvChoice<PlaySource>(
              value: s,
              label: s.label,
              selected: s == _source,
            ),
          )
          .toList(),
    );
    if (picked != null) {
      if (picked.kind == SourceKind.direct) {
        if (!mounted) return;
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            builder: (_) => DirectPlayerScreen(
              itemId: widget.itemId,
              itemType: widget.itemType,
              season: _dynSeason,
              episode: _dynEpisode,
            ),
          ),
        );
        return;
      }
      _rebuildUrl(source: picked);
    }
    if (mounted) _resetHideTimer();
  }

  Future<void> _showEpisodesSheet() async {
    if (widget.itemType != 'tv' || _seasons.isEmpty) return;
    _hideTimer?.cancel();
    final picked = await PlayerEpisodesSheet.show(
      context,
      seasons: _seasons,
      currentSeason: _dynSeason,
      currentEpisode: _dynEpisode,
      loadSeasonDetails: _seasonDetails,
      onPause: () => unawaited(_control('pause')),
      onResume: () {
        if (mounted) {
          unawaited(_control('play'));
        }
      },
    );
    if (!mounted) return;
    if (picked != null &&
        (picked.season != _dynSeason || picked.episode != _dynEpisode)) {
      await _advanceTo(picked.season, picked.episode);
    } else {
      _resetHideTimer();
    }
  }

  Future<void> _goNextEpisode() async {
    if (_seasons.isEmpty) return;
    final next = nextEpisode(
      season: _dynSeason,
      episode: _dynEpisode,
      seasons: _seasons,
    );
    if (next == null) return;
    await _advanceTo(next.season, next.episode);
  }

  Future<void> _loadIntroSegments() async {
    _dismissedSegments.clear();
    _autoSkippedSegments.clear();
    if (mounted) {
      setState(() {
        _introSegments = MediaSegments.empty;
        _activeSkipDecision = null;
      });
    }
    final segments = await ref
        .read(introDbClientProvider)
        .getMediaSegments(
          type: widget.itemType,
          tmdbId: widget.itemId,
          tvdbId: _tvdbId,
          imdbId: _imdbId,
          season: _dynSeason,
          episode: _dynEpisode,
        );
    if (!mounted) return;
    setState(() => _introSegments = segments);
    _evaluateIntroSkip((_posSec * 1000).round(), (_durSec * 1000).round());
  }

  bool get _hasNextTvEpisode =>
      widget.itemType == 'tv' &&
      nextEpisode(
            season: _dynSeason,
            episode: _dynEpisode,
            seasons: _seasons,
          ) !=
          null;

  void _evaluateIntroSkip(int positionMs, int durationMs) {
    if (_showResumePrompt || _introSegments.isEmpty) {
      if (_activeSkipDecision != null && mounted) {
        setState(() => _activeSkipDecision = null);
      }
      return;
    }
    final decision = evaluateSkipSegment(
      segments: _introSegments,
      positionMs: positionMs,
      durationMs: durationMs,
      settings: ref.read(playbackSettingsProvider),
      dismissedSegments: _dismissedSegments,
      autoSkippedSegments: _autoSkippedSegments,
      hasNextEpisode: _hasNextTvEpisode,
    );
    if (decision?.kind == SkipActionKind.autoSeek &&
        decision?.targetMs != null) {
      _autoSkippedSegments.add(decision!.segment);
      final targetSec = decision.targetMs! / 1000.0;
      log(
        'introdb webview auto-skip: ${decision.segment.type.jsonKey} -> ${decision.targetMs}ms',
      );
      if (_activeSkipDecision != null && mounted) {
        setState(() => _activeSkipDecision = null);
      }
      unawaited(_control('seek', targetSec));
      return;
    }
    if (decision?.kind == SkipActionKind.autoNextEpisode) {
      _autoSkippedSegments.add(decision!.segment);
      final next = nextEpisode(
        season: _dynSeason,
        episode: _dynEpisode,
        seasons: _seasons,
      );
      if (next != null) {
        log('introdb webview auto-skip credits -> next episode $next');
        if (_activeSkipDecision != null && mounted) {
          setState(() => _activeSkipDecision = null);
        }
        unawaited(_advanceTo(next.season, next.episode));
        return;
      }
    }
    if (_activeSkipDecision?.segment != decision?.segment ||
        _activeSkipDecision?.kind != decision?.kind ||
        _activeSkipDecision?.advancesToNextEpisode !=
            decision?.advancesToNextEpisode) {
      setState(() => _activeSkipDecision = decision);
    }
  }

  void _executeSkipSegment() {
    final d = _activeSkipDecision;
    if (d == null) return;
    _dismissedSegments.add(d.segment);
    _autoSkippedSegments.add(d.segment);
    setState(() => _activeSkipDecision = null);
    if (d.advancesToNextEpisode) {
      final next = nextEpisode(
        season: _dynSeason,
        episode: _dynEpisode,
        seasons: _seasons,
      );
      if (next != null) {
        log('introdb webview manual skip credits -> next episode $next');
        unawaited(_advanceTo(next.season, next.episode));
        return;
      }
    }
    if (d.targetMs != null) {
      log(
        'introdb webview manual skip: ${d.segment.type.jsonKey} -> ${d.targetMs}ms',
      );
      unawaited(_control('seek', d.targetMs! / 1000.0));
    }
  }

  void _dismissSkipSegment() {
    final d = _activeSkipDecision;
    if (d == null) return;
    setState(() {
      _dismissedSegments.add(d.segment);
      _activeSkipDecision = null;
    });
  }

  static String _formatHms(int ms) {
    final total = ms ~/ 1000;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m ${s.toString().padLeft(2, '0')}s';
  }
}
