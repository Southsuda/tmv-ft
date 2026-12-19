/// Player for the `direct` source kind ("Auto") — the debrid path.
///
/// This is the counterpart to `player_screen.dart`, not a replacement for it.
/// The WebView player owns the embed path and everything built on top of the JS
/// bridge (resume-by-force-seek, the 10 s progress reports, auto-advance). None
/// of that transfers here, because there is no page and no `<video>` to hook:
/// the resolver hands back a range-served `application/octet-stream` MKV and
/// libmpv owns the demuxer. So this screen re-implements the *same contracts*
/// against the player API instead of the bridge:
///
///   | WebView player                  | this screen                        |
///   |---------------------------------|------------------------------------|
///   | `ProgressBridge.reportProgress`  | `surface.snapshots` position       |
///   | injected `v.currentTime = x`     | `surface.seek()`                   |
///   | embed's own "next" button        | `snapshots.completed` → `nextEpisode` |
///   | `AdShield` main-frame allow-list | n/a — no third-party page to leave  |
///   • none of this                                 |                                    |
///
/// The *persistence* side is deliberately shared, not reimplemented: it calls
/// the same `MovieRepository` methods with the same units, so a title watched
/// via Auto shows up in Continue Watching and resumes exactly like an embed.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/debrid/release_info.dart';
import '../../core/debrid/resolver_client.dart';
import '../../core/debrid/source_config.dart';
import '../../core/media/external_player.dart';
import '../../core/media/media3_surface.dart';
import '../../core/media/hdr_probe.dart';
import '../../core/media/local_engine_policy.dart';
import '../../core/media/player_surface.dart';
import '../../core/play_sources.dart';
import '../../core/providers.dart';
import '../../core/resume_guard.dart';
import '../../core/screen_orientation.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/scrapers/stream_scraper.dart';
import '../../data/torrent/torrent_release.dart';
import '../../data/torrent/torrserver.dart';
import '../../services/scrapers/playtorrio_stream_service.dart';
import '../../services/subtitles/subtitle_service.dart';
import '../../services/display_channel.dart';
import '../../services/introdb/introdb_models.dart';
import '../../services/introdb/skip_controller.dart';
import '../../services/tv_channel.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';
import '../details/details_screen.dart' show seasonDetailsProvider;
import '../torrent/torrent_picker_screen.dart';
import 'next_episode.dart';
import 'player_screen.dart';
import 'skip_segment_button.dart';
import 'source_picker_sheet.dart';
import 'server_picker_sheet.dart';
import 'tv_player_osd.dart';
import 'widgets/player_audio_subtitles_dialog.dart';
import 'widgets/player_bottom_actions.dart';
import 'widgets/player_brightness_slider.dart';
import 'widgets/player_center_transport.dart';
import 'widgets/player_episodes_sheet.dart';
import 'widgets/player_speed_dialog.dart';
import 'widgets/player_top_bar.dart';

/// Debug hooks, same style as `PLAYER_SOURCE` / `PLAYER_FALLBACK_DEMO` in
/// `player_screen.dart` so a verification run can drive this path from the
/// command line.
const bool kDirectAutoPickDemo = bool.fromEnvironment('DIRECT_AUTOPICK_DEMO');
const String kDirectReleaseFilter = String.fromEnvironment(
  'DIRECT_RELEASE_FILTER',
);

/// What each resolver server can deliver, shown next to its name. Only stated
/// where it is actually known — an invented ceiling is worse than none.
const _serverHints = <String, String>{'miami': 'up to 4K'};

class DirectPlayerScreen extends ConsumerStatefulWidget {
  const DirectPlayerScreen({
    super.key,
    required this.itemId,
    required this.itemType,
    this.title,
    this.season = 1,
    this.episode = 1,
    this.torrentUrl,
    this.torrentHash,
    this.torrentLabel,
    this.torrentRelease,
    this.pinnedHeaders,
    this.localFilePath,
  });

  final int itemId;
  final String itemType;
  final String? title;
  final int season;
  final int episode;

  /// A already-resolved stream to play instead of running the resolver — the
  /// torrent path hands over a loopback URL from TorrServer.
  ///
  /// It exists as a parameter rather than as a second player screen because the
  /// torrent engine serves plain HTTP byte ranges: everything this screen
  /// already does (resume, seek, progress persistence, source menu) applies
  /// unchanged, and a forked player would drift.
  final String? torrentUrl;

  /// Infohash behind [torrentUrl], used for the live stats chip and to stop
  /// seeding when the player closes.
  final String? torrentHash;

  /// e.g. `Torrent · 4K · 1337x`, shown as the source name.
  final String? torrentLabel;

  /// The release being played, so the source menu can mark it and the picker can
  /// be reopened with the same title context.
  final TorrentRelease? torrentRelease;

  /// Absolute file path to an offline downloaded video file.
  final String? localFilePath;

  /// HTML headers required by an already-resolved stream (VidZee's CDN answers
  /// 403 without its player origin). Ignored on the resolver path, which brings
  /// its own.
  final Map<String, String>? pinnedHeaders;

  @override
  ConsumerState<DirectPlayerScreen> createState() => _DirectPlayerScreenState();
}

class _DirectPlayerScreenState extends ConsumerState<DirectPlayerScreen> {
  /// libmpv for streams; Media3/ExoPlayer for downloaded files.
  late PlaybackSurface _surface;
  /// True once the frame-level HDR check fired, so the swap can never loop.
  bool _hdrUpgradeTried = false;
  String? _initialLocalPath;
  List<String> _localSubtitleFiles = const [];

  StreamSubscription<PlayerSnapshot>? _snapSub;
  Timer? _progressTimer;

  /// Live swarm numbers for the torrent chip. Null unless a torrent is playing.
  TorrentStats? _torrentStats;
  Timer? _torrentStatsTimer;

  PlayerSnapshot _snap = const PlayerSnapshot();

  /// Candidate list from the resolver, ranked. Empty while loading.
  List<RankedCandidate> _candidates = const [];

  bool _loading = true;

  bool get _isVideoLoadingOrBuffering =>
      _error == null &&
      (_loading ||
          _currentUrl == null ||
          _snap.buffering ||
          (!_snap.hasVideo && _snap.duration == Duration.zero));

  String get _loadingStatusText {
    if (_candidates.isEmpty && _loading) {
      return 'Finding streams…';
    }
    if (widget.torrentUrl != null || widget.torrentHash != null) {
      final stats = _torrentStats;
      if (stats != null && stats.activePeers > 0) {
        return 'Buffering torrent (${stats.activePeers} peers · ${stats.speedLabel})…';
      }
      return 'Connecting to torrent swarm…';
    }
    if (_snap.buffering) {
      return 'Buffering…';
    }
    return 'Loading video…';
  }

  String? _error;

  String _title = '';
  String _year = '';
  String? _posterPath;
  String? _imdbId;
  int? _tvdbId;

  // ── TheIntroDB segments & per-session skip state ──────────────────────────
  MediaSegments _introSegments = MediaSegments.empty;
  final Set<SkipSegment> _dismissedSegments = {};
  final Set<SkipSegment> _autoSkippedSegments = {};
  SkipDecision? _activeSkipDecision;

  String _activeAutoServer = 'Boise';
  Map<String, bool> _serverAvailability = {};

  /// Best stream per scraped provider for this title, shown in the server
  /// selector next to PlayTorrio's own servers.
  Map<String, ScrapedSource> _scrapedByProvider = {};

  /// Every scraped candidate, grouped by provider and ordered best-first, kept
  /// so a dead "best" can fall back to the provider's next rendition.
  Map<String, List<ScrapedSource>> _scrapedPool = {};
  List<SubtitleItem> _availableSubtitles = [];
  SubtitleItem? _selectedSubtitle;
  String? _selectedEmbeddedSubtitleId;
  Duration _subtitleDelay = Duration.zero;
  bool _probingServers = false;
  String? _episodeTitle;

  int _dynSeason = 1;
  int _dynEpisode = 1;

  /// Resume target in milliseconds. The native surface seeks with millisecond
  /// precision, so there is no reason to round to whole seconds here.
  int _startAtMs = 0;

  /// When the current candidate was opened, for the resume guard.
  DateTime? _openedAt;

  /// The user explicitly asked to start from the beginning.
  bool _userStartedOver = false;

  /// A "Resume" tap arrived before the resolver had candidates; honour it as
  /// soon as they exist.
  bool _resumePending = false;
  bool _startOverPending = false;
  bool _resumeStarting = false;
  int _historyProgressMs = 0;
  bool _showResumePrompt = false;

  int _playbackSeconds = 0;
  int _durationSeconds = 0;

  /// `${season}:${episode}` already auto-advanced past, so a repeated report
  /// cannot double-advance.
  String? _advancedFor;

  int _currentCandidateIndex = 0;

  /// True once the candidate currently loaded has produced a frame (duration
  /// or position observed). A stream that already played is never abandoned
  /// because of a stray error line — that is how a failed subtitle load used
  /// to throw the user onto another provider's stream.
  bool _candidateProducedVideo = false;

  /// Fatal errors are only acted on once per candidate, so a burst of error
  /// lines cannot skip several candidates in a row.
  bool _candidateFailureHandled = false;

  /// The title's real length, from TMDB. A "movie" that reports 2 minutes is
  /// an advert or a troll clip served by a bad provider, not the film — the
  /// duration is the only thing a stream cannot lie about.
  int? _expectedRuntimeMinutes;

  /// URLs already judged by duration, so each candidate is measured once.
  String? _durationCheckedUrl;

  /// Streams proven to be the wrong content. Never offered again.
  final Set<String> _rejectedUrls = {};

  /// Providers caught serving the wrong video, by name, with a strike per
  /// offence. Session-wide (static): a source that handed over a troll clip is
  /// tried last for the next film too, not only for the one it ruined.
  static final Map<String, int> _providerStrikes = {};

  /// Puts candidates from struck providers last. Stable for everything else.
  List<RankedCandidate> _demoteBadProviders(List<RankedCandidate> list) {
    if (_providerStrikes.isEmpty) return list;
    int strikes(RankedCandidate c) {
      var worst = 0;
      for (final entry in _providerStrikes.entries) {
        if (c.stream.title.contains(entry.key) && entry.value > worst) {
          worst = entry.value;
        }
      }
      return worst;
    }
    final copy = List<RankedCandidate>.of(list);
    copy.sort((a, b) => strikes(a).compareTo(strikes(b)));
    return copy;
  }

  /// Set when an error arrived on a stream that was already playing. If the
  /// playhead then stays put for [_kErrorStallGrace], the stream really is
  /// dead and the fallback runs; otherwise the error was cosmetic.
  DateTime? _errorStallAt;
  Duration _errorStallPosition = Duration.zero;
  static const Duration _kErrorStallGrace = Duration(seconds: 12);

  /// The candidate URL currently loaded, so the source sheet can mark it.
  String? _currentUrl;

  /// Scrub position, which leads [_playbackSeconds] while the thumb is dragged
  /// so the label tracks the finger instead of stuttering back to the decoder.
  double _seekValue = 0;

  /// True while the thumb is being dragged, so incoming position ticks do not
  /// fight the user's finger.
  bool _scrubbing = false;

  double get _seekTarget =>
      _durationSeconds == 0 ? 1 : _durationSeconds.toDouble();

  void _onScrub(double v) {
    setState(() {
      _scrubbing = true;
      _seekValue = v.clamp(0, _seekTarget);
      _playbackSeconds = _seekValue.round();
    });
  }

  void _onScrubEnd(double v) {
    setState(() {
      _scrubbing = false;
      _seekValue = v.clamp(0, _seekTarget);
    });
    unawaited(_surface.seek(Duration(seconds: _seekValue.round())));
    _resetHideTimer();
  }

  bool _uiVisible = true;
  bool _locked = false;
  double _playbackRate = 1.0;
  double _brightness = 0.5;
  Timer? _hideTimer;

  final Map<int, dynamic> _seasonCache = {};
  List<Season> _seasons = const [];
  bool _isTv = false;

  @override
  void initState() {
    super.initState();
    _isTv = ref.read(isTvProvider);
    _dynSeason = widget.season;
    _dynEpisode = widget.episode;

    var local = widget.localFilePath;
    if (local == null || local.isEmpty) {
      try {
        final path = ref
            .read(downloadCoordinatorProvider)
            .completedLocalPathFor(
              tmdbId: widget.itemId,
              mediaType: widget.itemType,
              season: widget.itemType == 'tv' ? widget.season : null,
              episode: widget.itemType == 'tv' ? widget.episode : null,
            );
        if (path != null && File(path).existsSync()) local = path;
      } catch (_) {}
    }
    _initialLocalPath = local;
    final settings = ref.read(playbackSettingsProvider);
    // The engine for a local file depends on its HDR metadata, which is an
    // async container probe. Start on the safe choice and upgrade before the
    // first frame: _engineReady is awaited by _loadAndAutoPlay.
    final forcedMpv = kLocalMpv || settings.localVideoEngine == 'mpv';
    _surface = (local != null && !forcedMpv) ? Media3Surface() : PlayerSurface();
    if (_surface case final PlayerSurface p) {
      p.localDecodeMode = settings.localDecodeMode;
    }
    _watchFrameTransfer(_surface);
    if (local != null && !forcedMpv && settings.localVideoEngine != 'media3') {
      _engineReady = _chooseLocalEngine(local);
    }
    unawaited(
      DisplayChannel.getBrightness().then((b) {
        if (mounted) setState(() => _brightness = b);
      }),
    );
    _snapSub = _surface.snapshots.listen((s) => _onSnapshot(s));
    // A resume seek that lands but never advances means this stream cannot
    // serve from that offset; the embed player can, so hand off to it rather
    // than leave the user parked on a frozen frame.
    _surface.onResumeStalled = () {
      if (!mounted) return;
      if (_isTv) {
        log('tv direct player: resume stalled, staying on stream');
        return;
      }
      _fallbackToEmbed('resume stalled after seek');
    };
    // Refcounted: a handoff (gate → native, native → embed) keeps landscape
    // because the outgoing screen's dispose no longer writes portrait.
    unawaited(ScreenOrientation.instance.acquire(tv: _isTv));
    // 24p content needs 120Hz for a 5:5 cadence; 60Hz adds 3:2 judder.
    unawaited(DisplayChannel.holdVideoRefresh());
    if (kDirectVideoOutput) {
      unawaited(DisplayChannel.setHdrColorMode(true));
    }
    // TV screensaver guard - see player_screen.dart.
    if (_isTv) unawaited(TvChannel.keepScreenOn(true));
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    if (_isTv) unawaited(TvChannel.keepScreenOn(false));
    _hideTimer?.cancel();
    // `cancel()` returns void, unlike `PlayerSurface.dispose()`.
    _progressTimer?.cancel();
    _torrentStatsTimer?.cancel();
    // Leaving the player ends the swarm. A phone left seeding in the background
    // is a battery complaint and, for the user, an ISP one.
    final hash = widget.torrentHash;
    if (hash != null && hash.isNotEmpty) {
      unawaited(TorrentEngine.instance.drop(hash));
    }
    unawaited(_snapSub?.cancel());
    unawaited(_surface.dispose());
    unawaited(ScreenOrientation.instance.release());
    if (kDirectVideoOutput) {
      unawaited(DisplayChannel.setHdrColorMode(false));
    }
    unawaited(
      DisplayChannel.releaseVideoRefresh(
        highRefreshUi: ref.read(playbackSettingsProvider).highRefreshRate,
      ),
    );
    super.dispose();
  }

  // Orientation + system bars are owned by `core/screen_orientation.dart`: a
  // handoff keeps landscape because only the last player out restores portrait.

  // ── bootstrap: details, resume decision, continue-watching row ───────────
  Future<void> _bootstrap() async {
    final repo = ref.read(movieRepoProvider);
    final settings = ref.read(playbackSettingsProvider);
    final profileId = ref.read(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);

    _dynSeason = widget.season;
    _dynEpisode = widget.episode;

    // Check if an offline/downloaded file exists right away
    var local = widget.localFilePath;
    if (local == null || local.isEmpty) {
      final path = ref
          .read(downloadCoordinatorProvider)
          .completedLocalPathFor(
            tmdbId: widget.itemId,
            mediaType: widget.itemType,
            season: widget.itemType == 'tv' ? _dynSeason : null,
            episode: widget.itemType == 'tv' ? _dynEpisode : null,
          );
      if (path != null && File(path).existsSync()) {
        local = path;
      }
    }

    if (local != null && local.isNotEmpty) {
      // Offline mode: load title/poster from download metadata without waiting for network
      final dl = ref
          .read(downloadCoordinatorProvider)
          .existingFor(
            tmdbId: widget.itemId,
            mediaType: widget.itemType,
            season: _dynSeason,
            episode: _dynEpisode,
          );
      if (dl != null) {
        if (_title.isEmpty && dl.title.isNotEmpty) _title = dl.title;
        _posterPath ??= dl.posterPath;
        if (dl.episodeTitle != null) _episodeTitle = dl.episodeTitle;
      }
      if (_title.isEmpty && widget.title != null && widget.title!.isNotEmpty) {
        _title = widget.title!;
      }

      try {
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

        if (history != null && isMatchingEpisode) {
          _historyProgressMs = history.progressMs;
          if (history.progressMs > 30000) {
            if (settings.resumeBehavior == 'Always') {
              _startAtMs = history.progressMs;
            } else if (settings.resumeBehavior == 'Ask') {
              _showResumePrompt = true;
            }
          }
        }
      } catch (_) {}

      // Play local file immediately!
      if (!mounted) return;
      await _loadAndAutoPlay(settings, localPath: local);

      // In background, fetch metadata if online, without blocking playback
      unawaited(() async {
        try {
          final details = await repo
              .getDetails(widget.itemId, widget.itemType)
              .timeout(const Duration(seconds: 4));
          if (mounted) {
            setState(() {
              if (_title.isEmpty) _title = details.displayTitle;
              _year = details.displayYear;
              _posterPath ??= details.posterPath;
              _seasons = details.seasons ?? const [];
              _expectedRuntimeMinutes ??= widget.itemType == 'movie'
                  ? details.runtime
                  : (details.episodeRunTime?.isNotEmpty ?? false
                      ? details.episodeRunTime!.first
                      : null);
            });
          }
        } catch (_) {}
      }());
      return;
    }

    try {
      final details = await repo
          .getDetails(widget.itemId, widget.itemType)
          .timeout(const Duration(seconds: 4));
      _title = details.displayTitle;
      _year = details.displayYear;
      _posterPath = details.posterPath;
      _seasons = details.seasons ?? const [];
      _expectedRuntimeMinutes = widget.itemType == 'movie'
          ? details.runtime
          : (details.episodeRunTime?.isNotEmpty ?? false
              ? details.episodeRunTime!.first
              : null);
      final extIds = await repo
          .getExternalIds(widget.itemId, widget.itemType)
          .timeout(const Duration(seconds: 3));
      _imdbId = extIds.imdbId;
      _tvdbId = extIds.tvdbId;
      unawaited(_probeServers());
      unawaited(_loadSubtitles());
    } catch (e) {
      // Not fatal: the resolver only needs the TMDB id, and a details failure
      // must not block playback. Say so rather than dying.
      log('direct player: details load failed: $e');
    }

    if (_title.isEmpty && widget.title != null && widget.title!.isNotEmpty) {
      _title = widget.title!;
    }

    try {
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

      if (history != null && isMatchingEpisode) {
        // Remember the stored position even below the 30 s resume threshold: the
        // row written on open must not replace a 20 s position with 0.
        _historyProgressMs = history.progressMs;
        if (history.progressMs > 30000) {
          if (settings.resumeBehavior == 'Always') {
            _startAtMs = history.progressMs;
          } else if (settings.resumeBehavior == 'Ask') {
            _showResumePrompt = true;
          }
        }
      }
      _dynSeason = widget.season;
      _dynEpisode = widget.episode;
      log(
        'direct player resume: history=${history?.progressMs ?? 0}ms '
        'behavior=${settings.resumeBehavior} startAt=${_startAtMs}ms isMatching=$isMatchingEpisode',
      );

      // Parity with the embed player: write the row on open so the title shows
      // in Continue Watching immediately, and drop it from the watchlist.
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
          // Never zero a known duration: it drives the card's progress bar and the
          // 95 % filter, and 0 / 0 is not resume-able.
          durationMs: Value(isMatchingEpisode ? (history?.durationMs ?? 0) : 0),
        ),
      );
      await repo.removeFromWatchlist(widget.itemId, profileId, ownerId);

      if (widget.itemType == 'tv') {
        final sd = await _seasonDetails(_dynSeason)
            .timeout(const Duration(seconds: 3), onTimeout: () => null);
        _episodeTitle = _titleOf(sd, _dynEpisode);
      }
      unawaited(_loadIntroSegments());
    } catch (e) {
      log('direct player: history/progress setup failed: $e');
    }

    if (!mounted) return;
    await _loadAndAutoPlay(settings);
  }

  Future<void> _loadAndAutoPlay(
    PlaybackSettings settings, {
    String? localPath,
  }) async {
    // The local HDR probe may still be choosing the engine; the first open must
    // land on the final surface (a texture shows HDR as unmapped SDR).
    final engine = _engineReady;
    if (engine != null) {
      _engineReady = null;
      await engine;
      if (!mounted) return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });

    // 0a. Local offline file path: play directly from disk via libmpv.
    // Prefer an explicit path, but also discover a completed download so the
    // player works offline when opened from Continue Watching or a deep link
    // that does not carry the file path.
    var local = _initialLocalPath ?? localPath ?? widget.localFilePath;
    if (local == null || local.isEmpty) {
      final path = ref
          .read(downloadCoordinatorProvider)
          .completedLocalPathFor(
            tmdbId: widget.itemId,
            mediaType: widget.itemType,
            season: widget.itemType == 'tv' ? _dynSeason : null,
            episode: widget.itemType == 'tv' ? _dynEpisode : null,
          );
      if (path != null && File(path).existsSync()) {
        local = path;
        log('direct player: using completed download $path');
      }
    }
    if (local != null && local.isNotEmpty) {
      await _loadLocalSubtitles(local, settings);
      final candidate = RankedCandidate(
        stream: ResolverStream(title: 'Offline Download', url: local),
        info: const ReleaseInfo(),
        score: 2000,
      );
      setState(() {
        _candidates = _demoteBadProviders([candidate]);
      });
      log('direct player: offline playback from $local');
      if (_showResumePrompt) return;
      _currentCandidateIndex = 0;
      await _play(candidate);
      return;
    }

    // 0b. Torrent path: the URL is already resolved (TorrServer loopback), so
    // there is nothing to scrape. Ranked as 1000 — higher than any resolver
    // score — so the source menu treats it as what it is: the chosen source.
    final pinned = widget.torrentUrl;
    if (pinned != null && pinned.isNotEmpty) {
      final release = widget.torrentRelease;
      final candidate = RankedCandidate(
        stream: ResolverStream(
          title: widget.torrentLabel ?? 'Torrent',
          url: pinned,
        ),
        info: release == null
            ? const ReleaseInfo()
            : ReleaseParser.parse(release.displayTitle),
        score: 1000,
        headers: widget.pinnedHeaders,
      );
      setState(() {
        _candidates = _demoteBadProviders([candidate]);
      });
      _armTorrentStats();
      // Not necessarily a torrent: VidZee and any other HTTP-extractable embed
      // arrive here through the same "already resolved" path.
      log(
        'direct player: pre-resolved source ${widget.torrentHash ?? ''} '
        '(${widget.torrentLabel ?? 'Torrent'})',
      );
      if (_showResumePrompt) return;
      _currentCandidateIndex = 0;
      await _play(candidate);
      return;
    }

    // 1a. Provider scrapers (VidZee, Hexa, Rive, 111477 …) run on their own.
    // They used to run only when the PlayTorrio resolver returned something,
    // which meant a resolver outage hid every scraped source and the player fell
    // straight through to an embed.
    final scraped = await _scrapedCandidates(
      exclude: const <String>{},
      options: RankOptions(
        maxSizeGb: settings.maxSizeGb,
        maxHeight: settings.maxHeight,
      ),
    );

    // 1b. PlayTorrio direct HLS scraper: fast multi-CDN HLS streams
    if (_title.isNotEmpty) {
      try {
        final ptStreams = await PlayTorrioStreamService().resolve(
          tmdbId: widget.itemId,
          title: _title,
          year: _year,
          mediaType: widget.itemType,
          season: _dynSeason,
          episode: _dynEpisode,
        );

        if (ptStreams.isNotEmpty && mounted) {
          final directCandidates = ptStreams.map((s) {
            final info = ReleaseParser.parse(s.label);
            return RankedCandidate(
              stream: ResolverStream(title: s.label, url: s.url),
              info: info,
              score: s.quality == 'Adaptive HLS' ? 1000 : (info.height ?? 720),
              headers: s.headers,
            );
          }).toList();

          // The registry already ran (1a): drop anything the resolver just
          // returned so one stream is not listed twice.
          final directUrls = directCandidates.map((c) => c.stream.url).toSet();
          final extras = scraped
              .where((c) => !directUrls.contains(c.stream.url))
              .toList();

          // Each PlayTorrio HLS master is one "Adaptive HLS" row. Splitting the
          // master adds a row per rendition (1080p/720p/…), which is where the
          // long source list in PlayTorrio comes from.
          var variants = const <ScrapedSource>[];
          try {
            variants = await ref.read(hlsExpanderProvider).expandAll([
              for (final s in ptStreams)
                ScrapedSource(
                  provider: 'PlayTorrio',
                  title: s.label,
                  url: s.url,
                  headers: s.headers,
                ),
            ]);
          } catch (e) {
            log('direct player: HLS expansion failed: $e');
          }
          final variantCandidates = [
            for (final v in variants)
              RankedCandidate(
                stream: ResolverStream(title: v.title, url: v.url),
                info: ReleaseParser.parse(v.title),
                score: ReleaseParser.parse(v.title).height ?? 500,
                headers: v.headers,
              ),
          ];

          final all = [...directCandidates, ...variantCandidates, ...extras];

          setState(() {
            _candidates = _demoteBadProviders(all);
          });

          if (_showResumePrompt) {
            if (_resumePending || _startOverPending) {
              await _runPendingPlaybackChoice();
            }
            return;
          }
          _currentCandidateIndex = 0;
          await _play(all.first);
          return;
        }
      } catch (e) {
        log('direct player: PlayTorrio scraper error: $e');
      }
    }

    // 2. Fallback to Stremio debrid resolver
    final ranked = await _resolve(settings);
    if (!mounted) return;

    final playable = ranked.where((c) => !c.isRejected).toList();
    setState(() {
      _candidates = _demoteBadProviders(ranked);
      if (playable.isEmpty) {
        _loading = false;
        _error = ranked.isEmpty
            ? 'No streams found for this title.'
            : 'Found ${ranked.length} release(s), but all were rejected by your '
                  'size (${settings.maxSizeGb} GB) or quality '
                  '(${settings.maxHeight}p) limit.';
      }
    });

    log(
      'direct player: ${playable.length} playable of ${ranked.length} '
      '(rejected: ${ranked.where((c) => c.isRejected).map((c) => c.rejectReason).toSet().join('; ')})',
    );

    if (playable.isEmpty) {
      if (scraped.isNotEmpty) {
        log(
          'direct player: resolver empty, playing a scraped source '
          '(${scraped.length} available)',
        );
        setState(() {
          _candidates = _demoteBadProviders(scraped);
          _error = null;
        });
        if (_showResumePrompt) {
          if (_resumePending || _startOverPending) {
            await _runPendingPlaybackChoice();
          }
          return;
        }
        _currentCandidateIndex = 0;
        await _play(scraped.first);
        return;
      }
      log('direct player: no playable releases, falling back to embed');
      _fallbackToEmbed('No direct streams passed size/quality limits');
      return;
    }

    if (_showResumePrompt) {
      if (_resumePending || _startOverPending) {
        await _runPendingPlaybackChoice();
      }
      return;
    }
    _currentCandidateIndex = 0;
    await _play(playable.first);
  }

  void _fallbackToEmbed(String reason) {
    if (!mounted) return;
    final isOfflinePlayback =
        widget.localFilePath != null ||
        _candidates.any((c) => c.stream.title == 'Offline Download');
    if (isOfflinePlayback) {
      log('offline playback failed, skipping embed fallback: $reason');
      setState(() {
        _loading = false;
        _error = 'Playback failed for offline download: $reason';
      });
      return;
    }
    if (_isTv) {
      log('tv direct player error, skipping embed fallback: ');
      setState(() {
        _loading = false;
        _error = 'Playback failed. All direct streams are unavailable.';
      });
      return;
    }
    final next = PlaySource.values.firstWhere(
      (s) => s.enabled && s.kind == SourceKind.embed,
      orElse: () => PlaySource.vidfast,
    );
    log('direct player fallback to embed: ${next.label} ($reason)');
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          itemId: widget.itemId,
          itemType: widget.itemType,
          season: _dynSeason,
          episode: _dynEpisode,
          source: next,
          resumeAtMs: _startAtMs > 0
              ? _startAtMs
              : (_snap.position.inMilliseconds > 1000
                    ? _snap.position.inMilliseconds
                    : null),
        ),
      ),
    );
  }

  /// Scraped sources, merged and gated the same way resolver releases are.
  Future<List<RankedCandidate>> _scrapedCandidates({
    required Set<String> exclude,
    required RankOptions options,
  }) async {
    try {
      final registry = ref.read(scraperRegistryProvider);
      final scraped = await registry.scrapeAll(
        ScrapeRequest(
          tmdbId: widget.itemId,
          type: widget.itemType,
          season: _dynSeason,
          episode: _dynEpisode,
          // Resolved once here and shared by every scraper that keys on imdb
          // (VidAPI, 111477 do); a lookup failure only costs those providers.
          imdbId: await ref
              .read(tmdbApiProvider)
              .getImdbId(widget.itemType, widget.itemId),
        ),
      );
      final extra = registry.rank(scraped, options: options, exclude: exclude);
      if (extra.isNotEmpty) {
        log('direct player: scrapers added ${extra.length} candidate(s)');
      }
      // Keep the best stream per provider so the server selector can offer
      // "Rive · Mirage", "111477", … directly instead of a generic Auto.
      if (scraped.isNotEmpty && mounted) {
        final pool = <String, List<ScrapedSource>>{};
        for (final s in scraped) {
          (pool[s.provider] ??= []).add(s);
        }
        for (final list in pool.values) {
          list.sort(
            (a, b) => (ReleaseParser.parse(b.title).height ?? 0).compareTo(
              ReleaseParser.parse(a.title).height ?? 0,
            ),
          );
        }
        _scrapedPool = pool;
        // Optimistic first paint: the menu can open while the probes run.
        setState(
          () => _scrapedByProvider = {
            for (final e in pool.entries) e.key: e.value.first,
          },
        );
        unawaited(_pruneDeadSources());
      }
      return extra;
    } catch (e) {
      log('direct player: scrapers failed: $e');
      return const [];
    }
  }

  Future<List<RankedCandidate>> _resolve(PlaybackSettings settings) async {
    RankOptions? options;
    var ranked = const <RankedCandidate>[];
    try {
      final config = await ref.read(sourceConfigProvider.future);
      final gate = ref.read(resolverGateProvider);
      // The user's own settings win over the remote document.
      final effective = config.withUserOverrides(
        sort: ResolverSort.parse(settings.resolverSort),
        maxSizeGb: settings.maxSizeGb,
        maxHeight: settings.maxHeight,
      );
      final path = ResolverClient.buildPath(
        itemType: widget.itemType,
        tmdbId: widget.itemId,
        season: _dynSeason,
        episode: _dynEpisode,
      );
      options = RankOptions(
        maxSizeGb: effective.maxSizeGb,
        maxHeight: effective.maxHeight,
      );
      ranked = await gate.resolveRanked(effective, path, rankOptions: options);
    } on ResolverException catch (e) {
      log('direct player: resolve failed: $e');
      if (mounted) {
        setState(
          () => _error = e.isRateLimited
              ? 'The stream resolver is busy right now. Try again in a moment.'
              : 'Could not reach the stream resolver: ${e.message}',
        );
      }
    } catch (e) {
      log('direct player: resolve threw: $e');
      if (mounted) {
        setState(() => _error = 'Could not reach the stream resolver.');
      }
    }

    // Provider scrapers run even when the resolver failed: they are separate
    // sources, which is the whole point of having them.
    final extra = await _scrapedCandidates(
      exclude: ranked.map((c) => c.stream.url).toSet(),
      options: options ?? const RankOptions(),
    );
    if (extra.isNotEmpty) {
      if (mounted && _error != null) setState(() => _error = null);
      log('direct player: ${ranked.length} resolver + ${extra.length} scraped');
      return [...ranked, ...extra];
    }
    return ranked;
  }

  /// Start [candidate]. [startAt] overrides the saved resume position — pass the
  /// live playhead when switching source mid-playback so the swap is seamless,
  /// and omit it on first play so the history resume applies.
  Future<void> _play(
    RankedCandidate candidate, {
    Duration? startAt,
    bool startedOver = false,
  }) async {
    // A different title/episode is a new decision: the frame probe must be
    // allowed to upgrade this one even if the previous file already tried.
    if (candidate.stream.url != _currentUrl) _hdrUpgradeTried = false;
    setState(() {
      _error = null;
      _currentUrl = candidate.stream.url;
      _loading = true;
    });
    _candidateProducedVideo = false;
    _candidateFailureHandled = false;
    _errorStallAt = null;
    final resume =
        startAt ?? (_startAtMs > 0 ? Duration(milliseconds: _startAtMs) : null);
    // Remember the offset: every later fallback (next candidate, embed player)
    // reads `_startAtMs`. In "Ask" mode it used to stay 0, so answering
    // "Resume" played from the beginning on the first stream swap.
    if (resume != null && resume > Duration.zero) {
      _startAtMs = resume.inMilliseconds;
    }
    _openedAt = DateTime.now();
    // A new media starts with unshifted subtitles and no old embedded track id.
    _selectedEmbeddedSubtitleId = null;
    _subtitleDelay = Duration.zero;
    unawaited(_surface.setSubtitleDelay(Duration.zero));
    // Only an explicit "Start over" may make a low position legitimate. Inferring
    // it from `startAt == 0` was wrong: an instant Resume that arrives with no
    // known position also passes zero, and that is what let 521 ms overwrite 5m.
    _userStartedOver = startedOver;
    await _surface.open(
      candidate.stream.url,
      headers: candidate.headers,
      startAt: resume,
      subtitles: [
        for (final path in _localSubtitleFiles)
          ExternalSubtitleFile(
            path: path,
            label: path.split(RegExp(r'[\\/]')).last,
          ),
      ],
    );
    _armProgressTimer();
    _resetHideTimer();
  }

  // ── torrent stats (1 Hz, torrent playback only) ─────────────────────────
  /// `12.4 MB/s · 34 peers · 62%` while a torrent plays. Without it "buffering"
  /// and "this swarm is dead" look identical to the user.
  Widget _torrentChip(TorrentStats s) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.cloud_download_outlined,
            color: Colors.white70,
            size: 12,
          ),
          const SizedBox(width: 4),
          Text(
            '${s.speedLabel} · ${s.activePeers}p · '
            '${(s.bufferedFraction * 100).round()}%',
            style: const TextStyle(color: Colors.white70, fontSize: 10),
          ),
        ],
      ),
    ),
  );

  void _armTorrentStats() {
    final hash = widget.torrentHash;
    if (hash == null || hash.isEmpty) return;
    _torrentStatsTimer?.cancel();
    Future<void> poll() async {
      try {
        final info = await TorrentEngine.instance.info(hash);
        if (!mounted) return;
        setState(() => _torrentStats = info.info);
      } catch (_) {
        // A stats failure must never disturb playback.
      }
    }

    unawaited(poll());
    _torrentStatsTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => poll(),
    );
  }

  // ── progress persistence, same units as the embed path ──────────────────
  void _armProgressTimer() {
    _progressTimer?.cancel();
    // Every 10 s to match the JS bridge's own cadence, so a title watched on
    // either source produces the same row density.
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      // A dead stream may stop emitting snapshots entirely, so the stall
      // escalation is also checked here, not only in _onSnapshot.
      _checkErrorStall(_snap);
      // One rule for both players: while a resume is landing the playhead reads
      // 0 or a few seconds, and persisting that overwrites the position we are
      // resuming to. See core/resume_guard.dart.
      final guarded = progressToPersist(
        positionMs: _snap.position.inMilliseconds,
        durationMs: _snap.duration.inMilliseconds,
        expectedStartMs: _startAtMs,
        storedMs: _userStartedOver ? 0 : _historyProgressMs,
        elapsedSinceOpenMs: _openedAt == null
            ? 0
            : DateTime.now().difference(_openedAt!).inMilliseconds,
        userStartedOver: _userStartedOver,
      );
      if (guarded == null) return;
      unawaited(_persist(_snap.position, _snap.duration));
    });
  }

  Future<void> _persist(Duration position, Duration duration) async {
    final repo = ref.read(movieRepoProvider);
    await repo.upsertContinueWatching(
      ContinueWatchingCompanion.insert(
        tmdbId: widget.itemId,
        profileId: ref.read(profileIdProvider),
        ownerId: Value(ref.read(ownerIdProvider)),
        mediaType: widget.itemType,
        title: _title,
        posterPath: Value(_posterPath),
        season: Value(widget.itemType == 'tv' ? _dynSeason : null),
        episode: Value(widget.itemType == 'tv' ? _dynEpisode : null),
        episodeTitle: Value(_episodeTitle),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        progressMs: Value(position.inMilliseconds),
        durationMs: Value(duration.inMilliseconds),
      ),
    );
    log(
      'direct player: progress persisted '
      '${position.inMilliseconds}ms/${duration.inMilliseconds}ms',
    );
    await _maybeAutoAdvance(position, duration);
  }

  /// A stream whose length is nothing like the title's is the wrong video:
  /// providers serve adverts, trailers and troll clips. The duration is the
  /// one property a stream cannot fake, so it decides before the user spends
  /// two minutes wondering why the film is an advert.
  ///
  /// Only films are judged — an episode's length varies by show and TMDB's
  /// episode runtime is an average, so TV is left alone.
  bool _checkDurationMismatch(PlayerSnapshot s) {
    if (widget.itemType != 'movie') return false;
    final expected = _expectedRuntimeMinutes;
    if (expected == null || expected < 40) return false;
    final duration = s.duration;
    // Not measured yet (live, still opening) — nothing to judge.
    if (duration < const Duration(seconds: 60)) return false;
    final url = _currentUrl;
    if (url == null || _durationCheckedUrl == url) return false;
    _durationCheckedUrl = url;
    final actualMinutes = duration.inSeconds / 60.0;
    if (actualMinutes >= expected * 0.5) return false;

    log(
      'direct player: wrong stream — ${duration.inMinutes}m reported for a '
      '${expected}m film ($url)',
    );
    _rejectedUrls.add(url);
    final provider = _scrapedByProvider.entries
        .where((e) => e.value.url == url)
        .map((e) => e.value.provider)
        .firstOrNull;
    if (provider != null) {
      _providerStrikes[provider] = (_providerStrikes[provider] ?? 0) + 1;
    }
    for (final entry in _scrapedPool.entries) {
      entry.value.removeWhere((src) => src.url == url);
    }
    _scrapedPool.removeWhere((_, list) => list.isEmpty);
    _scrapedByProvider.removeWhere((_, src) => src.url == url);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Wrong stream (${duration.inMinutes} min, film is $expected min) '
            '— trying another source',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
    _candidateProducedVideo = false;
    _candidateFailureHandled = true;
    _advanceCandidateOrEmbed('wrong stream', s);
    return true;
  }

  /// Escalates an error that stopped the playhead into a real failure.
  /// Returns true when the caller should stop processing this snapshot.
  bool _checkErrorStall(PlayerSnapshot s) {
    final stalled = _errorStallAt;
    if (stalled == null) return false;
    if (s.position > _errorStallPosition) {
      _errorStallAt = null; // moving again: the error was cosmetic
      return false;
    }
    if (DateTime.now().difference(stalled) < _kErrorStallGrace) return false;
    log('direct player: error + stalled playhead → treating stream as dead');
    _errorStallAt = null;
    _candidateProducedVideo = false;
    _candidateFailureHandled = true;
    _advanceCandidateOrEmbed(s.error ?? 'stream stalled after an error', s);
    return true;
  }

  /// Moves to the next playable candidate, carrying the playhead; falls back to
  /// the embed player when there is nothing left.
  void _advanceCandidateOrEmbed(String reason, PlayerSnapshot s) {
    final playable = _candidates
        .where((c) => !c.isRejected && !_rejectedUrls.contains(c.stream.url))
        .toList();
    if (_currentCandidateIndex + 1 < playable.length) {
      _currentCandidateIndex++;
      // Carry the playhead across the swap. Without this the fallback starts
      // the next candidate at 0, which is what made a resumed title restart
      // from the beginning after the first stream dropped.
      final resumeAt = s.position > const Duration(seconds: 1)
          ? s.position
          : (_startAtMs > 0 ? Duration(milliseconds: _startAtMs) : null);
      log(
        'direct player fallback to candidate #$_currentCandidateIndex'
        '${resumeAt != null ? ' at ${resumeAt.inMilliseconds}ms' : ''}',
      );
      unawaited(_play(playable[_currentCandidateIndex], startAt: resumeAt));
      return;
    }
    _fallbackToEmbed('All direct streams failed: $reason');
  }

  void _onSnapshot(PlayerSnapshot s) {
    if (!mounted) return;
    final previousCompleted = _snap.completed;
    final hasLoadedVideo =
        (s.hasVideo ||
            s.duration > Duration.zero ||
            s.position > Duration.zero) &&
        !s.buffering;
    setState(() {
      _snap = s;
      _playbackSeconds = s.position.inSeconds;
      _durationSeconds = s.duration.inSeconds;
      if (_loading && hasLoadedVideo) {
        _loading = false;
      }
      // Follow the decoder unless the user is mid-drag.
      if (!_scrubbing) _seekValue = _playbackSeconds.toDouble();
    });
    if (s.hasVideo || s.duration > Duration.zero || s.position > Duration.zero) {
      _candidateProducedVideo = true;
    }
    if (_checkErrorStall(s)) return;
    if (_checkDurationMismatch(s)) return;
    if (s.error != null) {
      // A stream that has already shown video is not dead because mpv logged
      // something. Changing the subtitle, a missing font, one rejected
      // segment — all of them used to swap the user onto another provider's
      // stream mid-film. Only a candidate that never played may be replaced.
      if (_candidateProducedVideo || _candidateFailureHandled) {
        // Tolerate it, but do not tolerate a stream that then stops moving:
        // a real mid-play failure must still reach the fallback.
        if (_errorStallAt == null) {
          _errorStallAt = DateTime.now();
          _errorStallPosition = s.position;
        }
        log('direct player: ignoring error on a playing stream: ${s.error}');
      } else {
        _candidateFailureHandled = true;
        log(
          'direct player error on candidate #$_currentCandidateIndex: ${s.error}',
        );
        _advanceCandidateOrEmbed(s.error!, s);
      }
    }
    // `completed` can re-emit; only act on the edge.
    if (s.completed && !previousCompleted) {
      unawaited(_handleCompleted());
    }
    _evaluateIntroSkip(s.position.inMilliseconds, s.duration.inMilliseconds);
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
    _evaluateIntroSkip(
      _snap.position.inMilliseconds,
      _snap.duration.inMilliseconds,
    );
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
      log(
        'introdb auto-skip: ${decision.segment.type.jsonKey} -> ${decision.targetMs}ms',
      );
      if (_activeSkipDecision != null && mounted) {
        setState(() => _activeSkipDecision = null);
      }
      unawaited(_surface.seek(Duration(milliseconds: decision.targetMs!)));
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
        log('introdb auto-skip credits -> next episode $next');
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
        log('introdb manual skip credits -> next episode $next');
        unawaited(_advanceTo(next.season, next.episode));
        return;
      }
    }
    if (d.targetMs != null) {
      log('introdb manual skip: ${d.segment.type.jsonKey} -> ${d.targetMs}ms');
      unawaited(_surface.seek(Duration(milliseconds: d.targetMs!)));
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

  Future<void> _handleCompleted() async {
    if (_snap.duration <= Duration.zero) return;
    log(
      'direct player: playback completed at ${_snap.position.inMilliseconds}ms',
    );
    await _persist(_snap.position, _snap.duration);
  }

  Future<void> _maybeAutoAdvance(Duration position, Duration duration) async {
    final settings = ref.read(playbackSettingsProvider);
    if (widget.itemType != 'tv' || !settings.autoNext) return;
    if (!episodeFinished(position.inMilliseconds, duration.inMilliseconds)) {
      return;
    }
    final key = '$_dynSeason:$_dynEpisode';
    if (_advancedFor == key) return;
    _advancedFor = key;

    var seasons = _seasons;
    if (seasons.isEmpty) {
      final sd = await _seasonDetails(_dynSeason);
      if (sd == null) {
        log('direct player: no season data for S$_dynSeason, cannot advance');
        return;
      }
      seasons = [
        Season(
          id: sd.id,
          seasonNumber: sd.seasonNumber,
          episodeCount: sd.episodes.length,
        ),
      ];
    }
    final next = nextEpisode(
      season: _dynSeason,
      episode: _dynEpisode,
      seasons: seasons,
    );
    if (next == null) {
      log('direct player: S$_dynSeason E$_dynEpisode finished, series ended');
      return;
    }
    log('direct player: auto-advance $_dynSeason:$_dynEpisode -> $next');
    await _advanceTo(next.season, next.episode);
  }

  Future<void> _advanceTo(int season, int episode) async {
    final sd = await _seasonDetails(season);
    setState(() {
      _dynSeason = season;
      _dynEpisode = episode;
      _episodeTitle = _titleOf(sd, episode);
      _startAtMs = 0;
      _candidates = const [];
    });
    unawaited(_loadIntroSegments());
    unawaited(_loadSubtitles());

    await ref
        .read(movieRepoProvider)
        .upsertContinueWatching(
          ContinueWatchingCompanion.insert(
            tmdbId: widget.itemId,
            profileId: ref.read(profileIdProvider),
            ownerId: Value(ref.read(ownerIdProvider)),
            mediaType: widget.itemType,
            title: _title,
            posterPath: Value(_posterPath),
            season: Value(season),
            episode: Value(episode),
            episodeTitle: Value(_episodeTitle),
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );

    await _loadAndAutoPlay(ref.read(playbackSettingsProvider));
  }

  Future<void> _probeServers() async {
    if (_title.isEmpty || _probingServers) return;
    _probingServers = true;
    try {
      final res = await PlayTorrioStreamService().probeServerAvailability(
        tmdbId: widget.itemId,
        title: _title,
        year: _year,
        mediaType: widget.itemType,
        season: _dynSeason,
        episode: _dynEpisode,
      );
      if (mounted) setState(() => _serverAvailability = res);
    } catch (_) {}
    _probingServers = false;
  }

  Future<void> _loadSubtitles() async {
    if (_imdbId == null || _imdbId!.isEmpty) return;
    try {
      final subs = await SubtitleService().fetchSubtitles(
        imdbId: _imdbId!,
        type: widget.itemType,
        season: _dynSeason,
        episode: _dynEpisode,
      );
      if (mounted && subs.isNotEmpty) {
        setState(() => _availableSubtitles = subs);
      }
    } catch (_) {}
  }

  Future<void> _switchAutoServer(String server) async {
    if (server == _kTorrentMenuItem) {
      await _openTorrentPicker();
      return;
    }
    if (server == _kAllSourcesMenuItem) {
      await _showServerSheet();
      return;
    }
    if (server.startsWith('scrape:')) {
      await _playScraped(server.substring('scrape:'.length));
      return;
    }
    if (server.startsWith('web:')) {
      final name = server.substring('web:'.length);
      final source = PlaySource.values.firstWhere(
        (s) => s.name == name,
        orElse: () => PlaySource.vidfast,
      );
      if (!mounted) return;
      await _surface.pause();
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PlayerScreen.route(
            itemId: widget.itemId,
            itemType: widget.itemType,
            season: _dynSeason,
            episode: _dynEpisode,
            source: source,
            settings: ref.read(playbackSettingsProvider),
          ),
        ),
      );
      return;
    }
    final serverLower = server.toLowerCase();
    setState(() {
      _activeAutoServer = server[0].toUpperCase() + server.substring(1);
      _loading = true;
    });

    try {
      final streams = await PlayTorrioStreamService().resolveForServer(
        server: serverLower,
        tmdbId: widget.itemId,
        title: _title,
        year: _year,
        mediaType: widget.itemType,
        season: _dynSeason,
        episode: _dynEpisode,
      );

      if (streams.isNotEmpty && mounted) {
        final directCandidates = streams.map((s) {
          final info = ReleaseParser.parse(s.label);
          return RankedCandidate(
            stream: ResolverStream(title: s.label, url: s.url),
            info: info,
            score: s.quality == 'Adaptive HLS' ? 1000 : (info.height ?? 720),
            headers: s.headers,
          );
        }).toList();

        setState(() {
          _candidates = directCandidates;
        });
        await _play(directCandidates.first, startAt: _snap.position);
        return;
      }
    } catch (e) {
      log('direct player: switch server $server failed: $e');
    }

    if (mounted) {
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Server $server is currently unavailable')),
      );
    }
  }

  /// Web sources that are genuinely embed-only: their playlists are walled to a
  /// real browser, so they cannot become direct candidates.
  ///
  /// VidZee and Hexa used to live here too. They are now extracted
  /// (`VidzeeScraper`, `HexaScraper`) and appear as normal scraped rows — this
  /// list would otherwise offer a WebView for a stream mpv can play.
  /// Only sources with no native extractor stay here. VidZee, Hexa and VidAPI
  /// all resolve over plain HTTP now, so they appear as scraped rows instead
  /// (and still fall back to their embed inside the gate if an API changes).
  static const _webSources = [PlaySource.vixsrc];

  /// Menu value for "open the torrent picker". A prefix instead of a new enum
  /// keeps the existing `PopupMenuButton<String>` intact.
  static const String _kTorrentMenuItem = '__torrent__';

  /// Menu value for opening the full server sheet (every scraped row, not
  /// just the best per provider).
  static const String _kAllSourcesMenuItem = '__all_sources__';

  /// Opens the picker for the title that is already playing, so a bad stream can
  /// be swapped for a torrent without backing out to Details.
  Future<void> _openTorrentPicker() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TorrentPickerScreen(
          itemId: widget.itemId,
          itemType: widget.itemType,
          season: _dynSeason,
          episode: _dynEpisode,
        ),
      ),
    );
  }

  PopupMenuItem<String> _torrentEntry() {
    return PopupMenuItem<String>(
      value: _kTorrentMenuItem,
      child: Row(
        children: [
          const Icon(
            Icons.download_for_offline_outlined,
            size: 16,
            color: kPrimaryAccent,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              _torrentMenuLabel(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }

  /// The torrent row's label, shared by the popup entry and the server sheet.
  String _torrentMenuLabel() {
    final release = widget.torrentRelease;
    return widget.torrentHash == null
        ? 'Torrent · choose…'
        : 'Torrent · ${release?.qualityLabel ?? 'playing'}'
            '${release == null ? '' : ' · ${release.provider}'}';
  }

  List<PopupMenuItem<String>> _webSourceItems() => [
    const PopupMenuItem<String>(
      enabled: false,
      height: 28,
      child: Text(
        'Web sources',
        style: TextStyle(fontSize: 11, color: Colors.white54),
      ),
    ),
    for (final s in _webSources)
      PopupMenuItem<String>(
        value: 'web:${s.name}',
        child: Row(
          children: [
            const Icon(Icons.language, size: 16, color: Colors.white54),
            const SizedBox(width: 8),
            Text(s.label, style: const TextStyle(color: Colors.white)),
            const Spacer(),
            const Text(
              'embed',
              style: TextStyle(fontSize: 10, color: Colors.white38),
            ),
          ],
        ),
      ),
  ];

  /// The scraped providers, best quality first, appended under the city
  /// servers. Only providers that actually returned something for this title
  /// are listed, so the menu never offers a source that cannot play — and a
  /// trailing entry opens the sheet with every row, since the menu shows just
  /// the verified-best stream per provider.
  List<PopupMenuEntry<String>> _scrapedServerItems() {
    if (_scrapedByProvider.isEmpty) return const [];
    final entries = _scrapedByProvider.entries.toList()
      ..sort((a, b) {
        final ah =
            ReleaseParser.parse(a.value.title).height ?? 0;
        final bh =
            ReleaseParser.parse(b.value.title).height ?? 0;
        return bh.compareTo(ah);
      });
    final total =
        _scrapedPool.values.fold<int>(0, (n, list) => n + list.length);
    return [
      const PopupMenuItem<String>(
        enabled: false,
        height: 28,
        child: Text(
          'Scraped sources',
          style: TextStyle(fontSize: 11, color: Colors.white54),
        ),
      ),
      for (final entry in entries)
        PopupMenuItem<String>(
          value: 'scrape:${entry.key}',
          child: Row(
            children: [
              if (_activeAutoServer == entry.key)
                const Icon(Icons.check, size: 16, color: kPrimaryAccent)
              else
                const Icon(
                  Icons.cloud_outlined,
                  size: 16,
                  color: Colors.white54,
                ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  entry.key,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _activeAutoServer == entry.key
                        ? kPrimaryAccent
                        : Colors.white,
                    fontWeight: _activeAutoServer == entry.key
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Builder(
                  builder: (_) {
                    final q = splitQuality(entry.value.title);
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (q.badge != null) ...[
                          _qualityChip(q.badge!),
                          if (q.label.isNotEmpty) const SizedBox(width: 6),
                        ],
                        if (q.label.isNotEmpty)
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 110),
                            child: Text(
                              q.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10,
                                color: Colors.white38,
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      PopupMenuItem<String>(
        value: _kAllSourcesMenuItem,
        child: Row(
          children: [
            const Icon(Icons.view_list_outlined,
                size: 16, color: kPrimaryAccent),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                'All $total sources…',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  /// A small outlined pill so quality reads at a glance: 4K in the accent,
  /// everything else in neutral white.
  Widget _qualityChip(String badge) {
    final isUhd = badge == '4K';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        border: Border.all(
          color: isUhd ? kPrimaryAccent : Colors.white30,
          width: 0.8,
        ),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        badge,
        style: TextStyle(
          fontSize: 9,
          height: 1.3,
          letterSpacing: 0.3,
          fontWeight: FontWeight.w700,
          color: isUhd ? kPrimaryAccent : Colors.white70,
        ),
      ),
    );
  }

  /// Drops any scraped source that does not answer, and swaps a provider's row
  /// to its next rendition when the best one is dead. A provider with nothing
  /// alive loses its row entirely rather than offering a link that cannot play.
  Future<void> _pruneDeadSources() async {
    final pool = _scrapedPool;
    if (pool.isEmpty) return;
    try {
      final live = await ref
          .read(sourceProbeProvider)
          .firstLivePerProvider(pool);
      if (!mounted) return;
      if (live.length != _scrapedByProvider.length ||
          live.keys.any((k) => _scrapedByProvider[k]?.url != live[k]?.url)) {
        log(
          'direct player: ${pool.length - live.length} dead source(s) hidden',
        );
        setState(() => _scrapedByProvider = live);
      }
    } catch (e) {
      log('direct player: source probe failed: $e');
    }
  }

  /// The full server sheet: every scraped row (not just the best per
  /// provider), then the city servers, web sources and the torrent entry.
  /// Picks route through the same `_switchAutoServer` codes the popup uses.
  Future<void> _showServerSheet() async {
    final picked = await showServerPickerSheet(
      context,
      pool: _scrapedPool,
      liveUrls: {
        for (final s in _scrapedByProvider.values) s.url,
      },
      currentUrl: _currentUrl,
      probe: ref.read(sourceProbeProvider),
      cityServers: [
        for (final s in PlayTorrioStreamService.availableServers)
          CityServerRow(
            name: s,
            available: _serverAvailability[s] ?? true,
            hint: _serverHints[s],
            isCurrent:
                _activeAutoServer.toLowerCase() == s.toLowerCase(),
          ),
      ],
      webSources: [
        for (final s in _webSources)
          WebSourceRow(name: s.name, label: s.label),
      ],
      torrentReady: ref.read(playbackSettingsProvider).torrentReady,
      torrentLabel: _torrentMenuLabel(),
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case ScrapedPick(:final source):
        await _playScrapedSource(source);
      case CityPick(:final server):
        await _switchAutoServer(server);
      case WebPick(:final sourceName):
        await _switchAutoServer('web:$sourceName');
      case TorrentPick():
        await _switchAutoServer(_kTorrentMenuItem);
    }
  }

  /// Plays the stored best stream for a scraped provider.
  Future<void> _playScraped(String providerKey) async {
    final src = _scrapedByProvider[providerKey];
    if (src == null) return;
    await _playScrapedSource(src);
  }

  /// Plays one exact scraped row (the sheet can offer alternates the menu
  /// never lists). The provider key doubles as the active-server label.
  Future<void> _playScrapedSource(ScrapedSource src) async {
    final info = ReleaseParser.parse(src.title);
    final candidate = RankedCandidate(
      stream: ResolverStream(
        title: '${src.title} [${src.provider}]',
        url: src.url,
      ),
      info: info,
      score: info.height ?? 720,
      headers: src.headers,
    );
    setState(() {
      _activeAutoServer = src.provider;
      _loading = true;
    });
    await _play(candidate, startAt: _snap.position);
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

  void _showSpeedDialog() {
    _hideTimer?.cancel();
    unawaited(
      PlayerSpeedSheet.show(
        context,
        currentSpeed: _playbackRate,
        onSpeedChanged: (speed) {
          if (!mounted) return;
          setState(() => _playbackRate = speed);
          unawaited(_surface.setRate(speed));
        },
      ).whenComplete(() {
        if (mounted) _resetHideTimer();
      }),
    );
  }

  Future<void> _loadLocalSubtitles(
    String videoPath,
    PlaybackSettings settings,
  ) async {
    try {
      final file = File(videoPath);
      final dir = file.parent;
      final fileName = file.uri.pathSegments.last;
      final baseName = fileName.replaceAll(RegExp(r'\.[a-zA-Z0-9]+$'), '');

      if (!dir.existsSync()) return;
      final subFiles = dir.listSync().whereType<File>().where((f) {
        final name = f.uri.pathSegments.last;
        return name.startsWith(baseName) &&
            (name.endsWith('.srt') || name.endsWith('.vtt'));
      }).toList();

      _localSubtitleFiles = [for (final sf in subFiles) sf.path];
      final items = <SubtitleItem>[];
      for (final sf in subFiles) {
        final name = sf.uri.pathSegments.last;
        final clean = name
            .substring(baseName.length)
            .replaceAll(RegExp(r'^[._-]'), '')
            .replaceAll(RegExp(r'\.[a-zA-Z0-9]+$'), '');
        final langName = clean.isNotEmpty
            ? SubtitleItem.normalizeLang(clean)
            : 'Subtitles';
        items.add(
          SubtitleItem(
            id: sf.path,
            lang: clean.toLowerCase(),
            language: langName,
            url: sf.path,
          ),
        );
      }

      if (items.isNotEmpty) {
        setState(() => _availableSubtitles = items);
        final pref = settings.subtitleLang.toLowerCase();
        final match = items.firstWhere(
          (s) => s.language.toLowerCase() == pref || s.lang == pref,
          orElse: () => items.first,
        );
        setState(() => _selectedSubtitle = match);
        unawaited(
          _surface.setSubtitle(
            match.url,
            title: match.language,
            language: match.lang,
          ),
        );
        log(
          'direct player: auto-selected local subtitle ${match.language} (${match.url})',
        );
      }
    } catch (e) {
      log('direct player: error loading local subtitles: $e');
    }
  }

  /// Downloaded/local subtitle files plus the tracks demuxed from the video.
  List<SubtitleItem> _subtitleItemsForUi() {
    final embedded = _surface.subtitleTracks;
    return [
      for (final t in embedded)
        SubtitleItem(
          id: 'embedded:${t.id}',
          lang: '',
          language: t.label,
          url: 'embedded:${t.id}',
        ),
      ..._availableSubtitles,
    ];
  }

  SubtitleItem? _selectedSubtitleForUi() {
    final embeddedId = _selectedEmbeddedSubtitleId;
    if (embeddedId != null) {
      for (final track in _surface.subtitleTracks) {
        if (track.id == embeddedId) {
          return SubtitleItem(
            id: 'embedded:$embeddedId',
            lang: '',
            language: track.label,
            url: 'embedded:$embeddedId',
          );
        }
      }
    }
    return _selectedSubtitle;
  }

  Future<void> _showAudioSubtitlesDialog() async {
    _hideTimer?.cancel();
    final audioTracks = _surface.audioTracks
        .map((t) => TrackOption(id: t.id, label: t.label))
        .toList();
    final currentAudioId = _surface.selectedAudioTrackId;

    final subOptions = <TrackOption>[
      for (final s in _subtitleItemsForUi())
        TrackOption(id: s.id, label: s.language),
    ];

    final result = await PlayerAudioSubtitlesDialog.show(
      context,
      audioOptions: audioTracks,
      initialAudioId: currentAudioId,
      subtitleOptions: subOptions,
      initialSubtitleId: _selectedSubtitleForUi()?.id,
      subtitleDelayMs: _subtitleDelay.inMilliseconds,
      // ExoPlayer has no text-time offset; sync controls stay on libmpv.
      showSubtitleSync: _surface is! Media3Surface,
      bottomLeftExtra: _serverSourceControlsRow(),
      onPause: () => unawaited(_surface.pause()),
      onResume: () {
        if (mounted) {
          unawaited(_surface.play());
        }
      },
    );
    if (!mounted) return;
    if (result != null) {
      unawaited(_surface.setAudioTrackById(result.audioId));
      _subtitleDelay = Duration(milliseconds: result.subtitleDelayMs);
      unawaited(_surface.setSubtitleDelay(_subtitleDelay));

      final subtitleId = result.subtitleId;
      if (subtitleId == null || subtitleId.isEmpty) {
        setState(() {
          _selectedSubtitle = null;
          _selectedEmbeddedSubtitleId = null;
        });
        unawaited(_surface.setSubtitle(null));
      } else if (subtitleId.startsWith('embedded:')) {
        final trackId = subtitleId.substring('embedded:'.length);
        setState(() {
          _selectedSubtitle = null;
          _selectedEmbeddedSubtitleId = trackId;
        });
        unawaited(_surface.setSubtitleTrackById(trackId));
      } else {
        final match = _availableSubtitles
            .where((s) => s.id == subtitleId)
            .firstOrNull;
        if (match != null) {
          setState(() {
            _selectedSubtitle = match;
            _selectedEmbeddedSubtitleId = null;
          });
          unawaited(
            _surface.setSubtitle(
              match.url,
              title: match.language,
              language: match.lang,
            ),
          );
          unawaited(_confirmSubtitleLoaded(match.language));
        }
      }
    }
    _resetHideTimer();
  }

  /// A subtitle that never becomes a track is a silent failure the user blames
  /// on the film. Confirm it landed, and say so when it did not.
  Future<void> _confirmSubtitleLoaded(String label) async {
    await Future<void>.delayed(const Duration(seconds: 4));
    if (!mounted) return;
    final loaded = _surface.subtitleTracks.isNotEmpty ||
        _selectedEmbeddedSubtitleId != null;
    if (loaded) return;
    log('subtitle: "$label" did not become an active track');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Could not load the $label subtitle'),
        duration: const Duration(seconds: 3),
      ),
    );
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
      onPause: () => unawaited(_surface.pause()),
      onResume: () {
        if (mounted) {
          unawaited(_surface.play());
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
    if (widget.itemType != 'tv' || _seasons.isEmpty) return;
    final next = nextEpisode(
      season: _dynSeason,
      episode: _dynEpisode,
      seasons: _seasons,
    );
    if (next == null) return;
    await _advanceTo(next.season, next.episode);
  }

  Future<SeasonDetails?> _seasonDetails(int seasonNumber) async {
    final cached = _seasonCache[seasonNumber];
    if (cached != null) return cached;
    try {
      final sd = await ref
          .read(movieRepoProvider)
          .getSeasonDetails(widget.itemId, seasonNumber);
      _seasonCache[seasonNumber] = sd;
      return sd;
    } catch (e) {
      log('direct player: season $seasonNumber details failed: $e');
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

  // ── UI hide timer (3 s, matching the embed player) ──────────────────────
  void _resetHideTimer() {
    _hideTimer?.cancel();
    final delay = ref.read(isTvProvider)
        ? const Duration(seconds: 8)
        : const Duration(seconds: 3);
    _hideTimer = Timer(delay, () {
      if (mounted && _snap.playing) setState(() => _uiVisible = false);
    });
  }

  /// Set when a local file's HDR probe decides the engine; awaited before the
  /// first open so the wrong surface never renders a frame.
  Future<void>? _engineReady;

  /// Probes a local container and, when it is HDR, swaps the texture surface
  /// for the SurfaceView one.
  ///
  /// Media3 through a texture shows HDR as unmapped SDR; through a SurfaceView
  /// it is correct but the native controller replaces the Flutter OSD. libmpv
  /// tone-maps and keeps the OSD, and its software HEVC path holds 23.976 fps
  /// where Media3's copy-back crawls at ~9. So HDR files get the SurfaceView
  /// and everything else stays on libmpv, unless the setting says otherwise.
  Future<void> _chooseLocalEngine(String path) async {
    var transfer = await HdrProbe.probeTransfer(path);
    // The container is authoritative when it answers (MP4 `colr` boxes do).
    // MKV remuxes usually do not: Interstellar's `Video` master is 22 bytes —
    // dimensions only — and the colour lives in the bitstream VUI. A
    // MediaCodec probe was tried for that case and removed: on this device it
    // reports BT.709/SDR for a PQ stream, and takes 4 s to say so. The decoded
    // frames decide instead — see `onFrameTransfer` / `_upgradeToHdrSurface`.
    if (localEngineForTransfer(transfer) == LocalEngine.libmpv) {
      log('local engine: libmpv for SDR/unknown (probe=$transfer)');
      // Actually move the surface: `initState` started on Media3, and leaving
      // it there is the ~9 fps copy-back trap. Only HDR earns the SurfaceView.
      if (_surface is! PlayerSurface) await _swapSurface(PlayerSurface());
      return;
    }
    log('local engine: Media3 SurfaceView for HDR (probe=$transfer)');
    await _swapSurface(Media3Surface(hdrSurface: true));
  }

  /// Replaces the playback surface, moving the snapshot subscription and the
  /// stall hook with it. Used when the HDR probe changes the answer after
  /// initState has already built one.
  Future<void> _swapSurface(PlaybackSurface next) async {
    if (!mounted) return;
    final old = _surface;
    await _snapSub?.cancel();
    _surface = next;
    if (next case final PlayerSurface p) {
      p.localDecodeMode = ref.read(playbackSettingsProvider).localDecodeMode;
    }
    next.onResumeStalled = old.onResumeStalled;
    _watchFrameTransfer(next);
    _snapSub = next.snapshots.listen((s) => _onSnapshot(s));
    unawaited(old.dispose());
    if (mounted) setState(() {});
  }

  /// Decoded frames are the only trustworthy HDR signal for MKV remuxes; when
  /// they say PQ/HLG, move the film to Media3's SurfaceView (the only path
  /// that keeps the PQ/BT.2020 buffers intact) and reopen where it was.
  void _watchFrameTransfer(PlaybackSurface surface) {
    if (surface is! PlayerSurface) return;
    surface.onFrameTransfer = (transfer) {
      if (transfer != 'pq' && transfer != 'hlg') return;
      if (_hdrUpgradeTried) return;
      if (ref.read(playbackSettingsProvider).localVideoEngine != 'auto') return;
      _hdrUpgradeTried = true;
      unawaited(_upgradeToHdrSurface(transfer));
    };
  }

  Future<void> _upgradeToHdrSurface(String transfer) async {
    if (_surface is! PlayerSurface) return;
    if (_currentCandidateIndex >= _candidates.length) return;
    final candidate = _candidates[_currentCandidateIndex];
    final pos = _snap.position;
    log('local engine: frames are $transfer — switching to the Media3 '
        'SurfaceView at ${pos.inMilliseconds}ms');
    await _swapSurface(Media3Surface(hdrSurface: true));
    if (!mounted) return;
    await _play(candidate, startAt: pos > Duration.zero ? pos : null);
  }

  Future<void> _showSourceSheet() async {
    final settings = ref.read(playbackSettingsProvider);
    final ranked = await _resolve(settings);
    if (!mounted) return;
    setState(() => _candidates = ranked);
    if (ranked.isEmpty) return;

    final picked = await showSourcePickerSheet(
      context,
      candidates: ranked,
      currentUrl: _snap.error == null ? _currentUrl : null,
      releaseFilter: kDirectReleaseFilter,
    );
    if (picked == null || !mounted) return;
    await _play(picked, startAt: _snap.position);
  }

  // ── TV build path ──────────────────────────────────────────────────────────

  /// The 10-foot native player: same surface, D-pad OSD, focusable source menu
  /// and episode picker. Resume, fallback, auto-advance and progress writes are
  /// all below this layer and unchanged.
  Widget _buildTv(BuildContext context) {
    final duration = _snap.duration;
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
      onPlayPause: () =>
          unawaited(_snap.playing ? _surface.pause() : _surface.play()),
      onSeekBy: _tvSeekBy,
      onSeekTo: (to) => unawaited(_surface.seek(to)),
      onPlayFromBeginning: () {
        unawaited(_surface.seek(Duration.zero));
        unawaited(_surface.play());
      },
      onNextEpisode: hasNextEpisode
          ? () => unawaited(_advanceTo(nextEp.season, nextEp.episode))
          : null,
      onSources: () => unawaited(_showTvSourceDialog()),
      onEpisodes: widget.itemType == 'tv' ? _showTvEpisodeDialog : null,
      onSelectSubtitle: (sub) {
        if (sub == null) {
          setState(() {
            _selectedSubtitle = null;
            _selectedEmbeddedSubtitleId = null;
          });
          unawaited(_surface.setSubtitle(null));
          return;
        }
        if (sub.id.startsWith('embedded:')) {
          final trackId = sub.id.substring('embedded:'.length);
          setState(() {
            _selectedSubtitle = null;
            _selectedEmbeddedSubtitleId = trackId;
          });
          unawaited(_surface.setSubtitleTrackById(trackId));
          return;
        }
        setState(() {
          _selectedSubtitle = sub;
          _selectedEmbeddedSubtitleId = null;
        });
        unawaited(
          _surface.setSubtitle(
            sub.url,
            title: sub.language,
            language: sub.lang,
          ),
        );
      },
      onSelectAudio: (audioId) {
        unawaited(_surface.setAudioTrackById(audioId));
      },
      onSkipSegment: hasSkipPrompt ? _executeSkipSegment : null,
      onClose: () => Navigator.of(context).maybePop(),
      onOpenExternal: _openInExternalPlayer,
    );

    return PopScope(
      canPop: !_uiVisible,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) {
          log('tv back: pop-route (native player, system pop)');
          return;
        }
        setState(() => _uiVisible = false);
        log('tv back: close-overlay (native player OSD)');
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: TvPlayerKeyLayer(
          osdVisible: _uiVisible,
          onPlayPause: () =>
              unawaited(_snap.playing ? _surface.pause() : _surface.play()),
          onSeekBy: _tvSeekBy,
          onShowOsd: () {
            if (!_uiVisible) setState(() => _uiVisible = true);
            _resetHideTimer();
          },
          onPlay: () => unawaited(_surface.play()),
          onPause: () => unawaited(_surface.pause()),
          onEpisodes: widget.itemType == 'tv' ? _showTvEpisodeDialog : null,
          onSkipSegment: hasSkipPrompt ? _executeSkipSegment : null,
          child: Stack(
            children: [
              if (_error != null && _snap.duration == Duration.zero)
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
              else
                Center(
                  child: AspectRatio(
                    aspectRatio: _tvAspect(),
                    child: _surface.buildVideo(),
                  ),
                ),
              if (_isVideoLoadingOrBuffering && !_showResumePrompt)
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
                          _loadingStatusText,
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
              TvSkipPromptBanner(
                decision: _activeSkipDecision,
                osdVisible: _uiVisible,
              ),
              TvPlayerOsd(
                visible: _uiVisible,
                playing: _snap.playing,
                position: _snap.position,
                duration: duration,
                title: _title,
                subtitle: _activeAutoServer.isEmpty ? null : _activeAutoServer,
                seasonEpisodeLabel: seasonEpisodeLabel,
                buffering: _snap.buffering,
                showNextEpisode: hasNextEpisode,
                availableSubtitles: _subtitleItemsForUi(),
                selectedSubtitle: _selectedSubtitleForUi(),
                audioTracks: _surface.audioTracks,
                selectedAudioTrackId: _surface.selectedAudioTrackId,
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

  double _tvAspect() {
    final w = _snap.videoWidth;
    final h = _snap.videoHeight;
    if (w != null && h != null && h > 0) return w / h;
    return 16 / 9;
  }

  void _tvSeekBy(int seconds) {
    final target = _snap.position + Duration(seconds: seconds);
    final max = _snap.duration;
    var clamped = target < Duration.zero ? Duration.zero : target;
    if (max > Duration.zero && clamped > max) clamped = max;
    log(
      'tv native seek: ${clamped.inMilliseconds}ms (${seconds > 0 ? '+' : ''}$seconds s)',
    );
    unawaited(_surface.seek(clamped));
    if (_uiVisible) _resetHideTimer();
  }

  /// Source menu as a focusable dialog — P4 converts the sheets, and this is the
  /// native player's share of it.
  Future<void> _showTvSourceDialog() async {
    _hideTimer?.cancel();
    final settings = ref.read(playbackSettingsProvider);
    final ranked = await _resolve(settings);
    if (!mounted) return;
    setState(() => _candidates = ranked);
    final playable = ranked.where((c) => !c.isRejected).toList();

    final choices = <TvChoice<String>>[];

    if (_currentUrl != null && _currentUrl!.isNotEmpty) {
      choices.add(
        const TvChoice(
          label: 'Open in External Player (Just Player / VLC)',
          subtitle: 'Direct hardware decode for stutter-free 1080p',
          value: 'external_player',
        ),
      );
    }

    for (var i = 0; i < playable.length; i++) {
      final c = playable[i];
      final res = c.info.height != null ? '${c.info.height}p' : 'Direct';
      choices.add(
        TvChoice(
          label: '$res • ${c.stream.title}',
          subtitle: c.stream.url == _currentUrl ? 'Currently playing' : null,
          value: 'stream:$i',
          selected: c.stream.url == _currentUrl,
        ),
      );
    }

    for (final s in PlayTorrioStreamService.availableServers) {
      final name = s[0].toUpperCase() + s.substring(1);
      final isCurrent = _activeAutoServer.toLowerCase() == s.toLowerCase();
      choices.add(
        TvChoice(
          label: 'Server: $name',
          subtitle: s == 'miami' ? '4K / High bitrate' : 'Fast 1080p',
          value: 'server:$s',
          selected: isCurrent,
        ),
      );
    }

    for (final src in PlaySource.values) {
      if (!src.enabled || src == PlaySource.auto) continue;
      if (src.kind == SourceKind.embed) continue;
      choices.add(
        TvChoice(
          label: 'Switch source: ${src.label}',
          subtitle: src.kind == SourceKind.direct ? 'Native' : 'Web embed',
          value: 'web:${src.name}',
        ),
      );
    }

    final picked = await showTvChoiceDialog<String>(
      context,
      title: 'Select Stream / Source',
      choices: choices,
    );
    if (mounted) _resetHideTimer();
    if (picked == null || !mounted) return;

    if (picked == 'external_player') {
      await _openInExternalPlayer();
      return;
    } else if (picked.startsWith('stream:')) {
      final idx = int.tryParse(picked.substring('stream:'.length)) ?? 0;
      if (idx >= 0 && idx < playable.length) {
        log('tv native source -> ${playable[idx].stream.title}');
        await _play(playable[idx], startAt: _snap.position);
      }
    } else if (picked.startsWith('server:')) {
      final s = picked.substring('server:'.length);
      log('tv switch server -> $s');
      await _switchAutoServer(s);
    } else if (picked.startsWith('web:')) {
      final srcName = picked.substring('web:'.length);
      log('tv switch web source -> $srcName');
      await _switchAutoServer(picked);
    }
  }

  /// Launch the currently playing direct/HLS stream in an external player
  /// (such as Just Player, VLC, Kodi, or Nova) using Android's native MediaCodec
  /// hardware tunneling for zero-copy, lag-free 1080p/4K playback on low-end TV boxes.
  Future<void> _openInExternalPlayer() async {
    final url = _currentUrl;
    if (url == null || url.isEmpty) return;

    unawaited(_surface.pause());

    final candidate = _candidates.where((c) => c.stream.url == url).firstOrNull;
    final headers =
        candidate?.headers ?? widget.pinnedHeaders ?? const <String, String>{};

    final title = (widget.title != null && widget.title!.isNotEmpty)
        ? (widget.itemType == 'tv'
              ? '${widget.title} S${_dynSeason}E$_dynEpisode'
              : widget.title!)
        : 'TMovies Stream';

    final success = await ExternalPlayer.open(
      url: url,
      title: title,
      headers: headers,
    );
    if (!success && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not launch external player. Make sure Just Player or VLC is installed.',
          ),
        ),
      );
    }
  }

  /// Episode picker. A route replacement reuses the whole open/resume pipeline
  /// rather than re-seeding native state by hand.
  Future<void> _showTvEpisodeDialog() async {
    _hideTimer?.cancel();
    if (_seasons.isEmpty) return;
    final season = _seasons.firstWhere(
      (s) => s.seasonNumber == _dynSeason,
      orElse: () => _seasons.first,
    );
    final sd = await ref.read(
      seasonDetailsProvider((widget.itemId, season.seasonNumber)).future,
    );
    if (!mounted) return;
    final picked = await showTvChoiceDialog<int>(
      context,
      title: 'Season ${season.seasonNumber}',
      choices: [
        for (final e in sd.episodes)
          TvChoice(
            label: 'E${e.episodeNumber}  ${e.name ?? ''}'.trim(),
            value: e.episodeNumber,
            selected: e.episodeNumber == _dynEpisode,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    log('tv native episode -> S${season.seasonNumber}E$picked');
    context.pushReplacement(
      '/player/${widget.itemId}/tv?season=${season.seasonNumber}&episode=$picked',
    );
  }

  // ── end TV build path ──────────────────────────────────────────────────────

  /// Read-only view of the current snap for the TV path's tests/logs.
  PlayerSnapshot get tvSnapshot => _snap;

  @override
  Widget build(BuildContext context) {
    // TV: separate build path with the shared D-pad OSD (§P3). The phone build
    // below is untouched.
    if (ref.watch(isTvProvider)) return _buildTv(context);

    // Full-bleed video, symmetric control insets — see the note in
    // player_screen.dart: a body SafeArea insets only the cutout side in
    // landscape and shifts everything, leaving an unbalanced black strip.
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        left: false,
        right: false,
        top: false,
        bottom: false,
        child: Stack(
          children: [
            if (_error != null && _snap.duration == Duration.zero)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!, textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: kPrimaryAccent,
                        ),
                        onPressed: () {
                          setState(() => _error = null);
                          unawaited(
                            _loadAndAutoPlay(
                              ref.read(playbackSettingsProvider),
                            ),
                          );
                        },
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              )
            else
              Center(
                child: AspectRatio(
                  aspectRatio: _snap.hasVideo
                      ? _snap.videoWidth! / _snap.videoHeight!
                      : 16 / 9,
                  child: _surface.buildVideo(),
                ),
              ),

            // A platform view (ExoPlayer/TextureView) swallows touches, so the
            // GestureDetector cannot wrap it. This transparent layer sits above
            // the video but below the controls, keeping tap/double-tap working
            // for both the Flutter video widget and the Android surface.
            Positioned.fill(
              child: GestureDetector(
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
                    unawaited(_seekBy(-10));
                  } else {
                    unawaited(_seekBy(10));
                  }
                },
              ),
            ),

            if (_isVideoLoadingOrBuffering && !_showResumePrompt)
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
                        _loadingStatusText,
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

            if (_uiVisible && !_locked)
              PlayerTopBar(
                itemType: widget.itemType,
                title: _title.isEmpty ? 'Auto' : _title,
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

            if (_uiVisible &&
                !_locked &&
                _snap.duration > Duration.zero &&
                !_snap.buffering)
              Positioned.fill(
                child: PlayerCenterTransport(
                  playing: _snap.playing,
                  onRewind: () {
                    unawaited(_seekBy(-10));
                    _resetHideTimer();
                  },
                  onTogglePlay: () {
                    unawaited(
                      _snap.playing ? _surface.pause() : _surface.play(),
                    );
                    _resetHideTimer();
                  },
                  onForward: () {
                    unawaited(_seekBy(10));
                    _resetHideTimer();
                  },
                ),
              ),

            if (_uiVisible &&
                !_locked &&
                _snap.duration > Duration.zero &&
                !_snap.buffering)
              PlayerBottomControls(
                itemType: widget.itemType,
                positionSeconds: _seekValue,
                durationSeconds: _durationSeconds.toDouble(),
                playbackSpeed: _playbackRate,
                introSegments: _introSegments,
                isSeekable: _snap.isSeekable,
                hasNextEpisode: _hasNextTvEpisode,
                onScrubChanged: _onScrub,
                onScrubEnd: _onScrubEnd,
                onTapSpeed: _showSpeedDialog,
                onTapEpisodes: widget.itemType == 'tv'
                    ? () => unawaited(_showEpisodesSheet())
                    : null,
                onTapAudioSubtitles: () =>
                    unawaited(_showAudioSubtitlesDialog()),
                onTapNextEpisode: _hasNextTvEpisode
                    ? () => unawaited(_goNextEpisode())
                    : null,
              ),

            if (_locked) PlayerLockShield(onUnlock: _toggleLock),

            if (!_locked && !_showResumePrompt)
              Builder(
                builder: (context) {
                  final mq = MediaQuery.of(context);
                  final cutout = math.max(mq.padding.left, mq.padding.right);
                  return SkipSegmentOverlay(
                    decision: _activeSkipDecision,
                    uiVisible: _uiVisible,
                    rightInset: cutout,
                    bottomInset: mq.padding.bottom,
                    onSkip: _executeSkipSegment,
                    onDismiss: _dismissSkipSegment,
                  );
                },
              ),

            if (kDebugMode && _candidates.isNotEmpty)
              Positioned(
                bottom: 6,
                right: 10,
                child: Text(
                  'Auto  ${_playbackSeconds}s/${_durationSeconds}s  '
                  'buf:${_snap.bufferedFraction.toStringAsFixed(2)}  '
                  'cands:${_candidates.where((c) => !c.isRejected).length}'
                  '/${_candidates.length}',
                  style: const TextStyle(fontSize: 10, color: Colors.white38),
                ),
              ),

            if (_showResumePrompt) _resumeDialog(),
          ],
        ),
      ),
    );
  }

  /// Subtle server & source controls shown at the bottom-left of the
  /// Audio & Subtitles modal so the top bar remains completely uncluttered.
  Widget _serverSourceControlsRow() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_torrentStats != null) _torrentChip(_torrentStats!),
        PopupMenuButton<PlaySource>(
          color: kBackgroundCard,
          icon: const Icon(Icons.swap_horiz, color: Colors.white70),
          tooltip: 'Source',
          onSelected: (s) {
            Navigator.of(context).pop();
            if (s.kind == SourceKind.embed) {
              Navigator.of(context).pushReplacement(
                MaterialPageRoute<void>(
                  builder: (_) => PlayerScreen(
                    itemId: widget.itemId,
                    itemType: widget.itemType,
                    season: _dynSeason,
                    episode: _dynEpisode,
                    source: s,
                  ),
                ),
              );
            } else {
              unawaited(_showSourceSheet());
            }
          },
          itemBuilder: (_) => PlaySource.values
              .where((s) => s.enabled)
              .map(
                (s) => PopupMenuItem(
                  value: s,
                  child: Row(
                    children: [
                      if (s.kind == SourceKind.direct)
                        const Icon(Icons.check, size: 16, color: Colors.white),
                      if (s.kind == SourceKind.direct) const SizedBox(width: 8),
                      Text(
                        s.label,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: s.kind == SourceKind.direct
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                ),
              )
              .toList(),
        ),
        PopupMenuButton<String>(
          color: kBackgroundCard,
          icon: const Icon(Icons.dns_outlined, color: Colors.white70),
          tooltip: 'Server: $_activeAutoServer',
          onSelected: (s) {
            Navigator.of(context).pop();
            unawaited(_switchAutoServer(s));
          },
          itemBuilder: (_) =>
              (ref.read(playbackSettingsProvider).torrentReady
                  ? <PopupMenuEntry<String>>[
                      _torrentEntry(),
                      const PopupMenuDivider(),
                    ]
                  : const <PopupMenuEntry<String>>[]) +
              _scrapedServerItems() +
              _webSourceItems() +
              PlayTorrioStreamService.availableServers.map((s) {
                final name = s[0].toUpperCase() + s.substring(1);
                final isAvailable = _serverAvailability[s] ?? true;
                final isCurrent =
                    _activeAutoServer.toLowerCase() == s.toLowerCase();

                return PopupMenuItem<String>(
                  value: s,
                  enabled: isAvailable,
                  child: Row(
                    children: [
                      if (isCurrent)
                        const Icon(Icons.check, size: 16, color: Colors.white)
                      else if (!isAvailable)
                        const Icon(Icons.block, size: 16, color: Colors.white24)
                      else
                        const SizedBox(width: 16),
                      const SizedBox(width: 8),
                      Text(
                        name,
                        style: TextStyle(
                          color: isAvailable ? Colors.white : Colors.white24,
                          fontWeight: isCurrent
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                      const Spacer(),
                      if (_serverHints[s] != null) ...[
                        Text(
                          _serverHints[s]!,
                          style: const TextStyle(
                            fontSize: 10,
                            color: Colors.white38,
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      if (!isAvailable)
                        const Text(
                          'Offline',
                          style: TextStyle(fontSize: 10, color: Colors.white24),
                        ),
                    ],
                  ),
                );
              }).toList(),
        ),
        IconButton(
          icon: const Icon(Icons.open_in_new, color: Colors.white70),
          tooltip: 'Open in external player',
          onPressed: _openInExternalPlayer,
        ),
      ],
    );
  }

  Future<void> _seekBy(int seconds) {
    final max = _durationSeconds > 0 ? _durationSeconds : 1 << 30;
    final target = (_snap.position.inSeconds + seconds).clamp(0, max);
    return _surface.seek(Duration(seconds: target));
  }

  Widget _resumeDialog() => Container(
    color: Colors.black54,
    child: Center(
      child: AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Resume playback?'),
        content: Text(
          _resumeStarting
              ? 'Starting the stream…'
              : 'You left off at ${_formatHms(_historyProgressMs)}.',
          style: const TextStyle(color: kTextMuted),
        ),
        actions: [
          TextButton(
            onPressed: _resumeStarting
                ? null
                : () {
                    setState(() => _resumeStarting = true);
                    unawaited(_startOverNow());
                  },
            child: const Text('Start over'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: _resumeStarting
                ? null
                : () {
                    setState(() => _resumeStarting = true);
                    unawaited(_resumeNow());
                  },
            child: _resumeStarting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                    ),
                  )
                : const Text('Resume'),
          ),
        ],
      ),
    ),
  );

  Future<void> _runPendingPlaybackChoice() async {
    if (_startOverPending) {
      _startOverPending = false;
      await _startOverNow();
      return;
    }
    if (_resumePending) {
      _resumePending = false;
      await _resumeNow();
    }
  }

  Future<void> _startOverNow() async {
    final first = _candidates.where((c) => !c.isRejected).toList();
    if (first.isEmpty) {
      _startOverPending = true;
      if (mounted) setState(() => _resumeStarting = true);
      log('start over tapped before candidates were ready — waiting');
      return;
    }
    if (mounted) {
      setState(() {
        _showResumePrompt = false;
        _resumeStarting = false;
      });
    }
    await _play(first.first, startedOver: true);
    if (mounted) setState(() => _resumeStarting = false);
  }

  Future<void> _resumeNow() async {
    final first = _candidates.where((c) => !c.isRejected).toList();
    if (first.isEmpty) {
      // The tap beat the resolver. Keep the prompt up with a spinner and retry
      // once candidates land — one tap is enough.
      _resumePending = true;
      if (mounted) setState(() => _resumeStarting = true);
      log(
        'resume tapped before candidates were ready — waiting for the resolver',
      );
      return;
    }
    // A tap that lands before the history read completed would otherwise start
    // at 0 and then persist it. Fall back to whatever is known, and if nothing
    // is, say so instead of pretending this was a resume.
    final target = _historyProgressMs > 0 ? _historyProgressMs : _startAtMs;
    if (mounted) {
      setState(() {
        _showResumePrompt = false;
        _resumeStarting = false;
      });
    }
    if (target <= 0) {
      log('resume tapped with no known position — playing from the start');
      await _play(first.first, startedOver: true);
      if (mounted) setState(() => _resumeStarting = false);
      return;
    }
    log('resume tapped: continuing at ${target}ms');
    await _play(first.first, startAt: Duration(milliseconds: target));
    if (mounted) setState(() => _resumeStarting = false);
  }

  static String _formatHms(int ms) {
    final total = ms ~/ 1000;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m ${s.toString().padLeft(2, '0')}s';
  }
}
