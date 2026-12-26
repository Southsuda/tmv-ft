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
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/config.dart';
import '../../core/debrid/release_info.dart';
import '../../core/debrid/resolver_client.dart';
import '../../core/debrid/source_config.dart';
import '../../core/media/external_player.dart';
import '../../core/media/media3_surface.dart';
import '../../core/media/hdr_probe.dart';
import '../../core/media/local_engine_policy.dart';
import '../../core/media/player_surface.dart';
import '../../core/media/stream_proxy_server.dart';
import '../../core/media/subtitle_file_cache.dart';
import '../../core/media/subtitle_parser.dart';
import '../../core/play_sources.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../core/resume_guard.dart';
import '../../core/screen_orientation.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/repo/movie_repo.dart';
import '../../data/scrapers/cipher_bridge.dart';
import '../../data/scrapers/embed_resolve_scraper.dart';
import '../../data/scrapers/hls_expander.dart';
import '../../data/scrapers/stream_scraper.dart';
import '../../data/source_settings.dart';
import '../../data/torrent/torrent_release.dart';
import '../../data/torrent/torrserver.dart';
import '../../services/scrapers/playtorrio_stream_service.dart';
import '../../services/subtitles/subtitle_service.dart';
import '../../services/cast/cast_service.dart';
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
import 'widgets/cast_sheet.dart';
import 'widgets/player_audio_subtitles_dialog.dart';
import 'widgets/player_bottom_actions.dart';
import 'widgets/player_brightness_slider.dart';
import 'widgets/player_center_transport.dart';
import 'widgets/player_episodes_sheet.dart';
import 'widgets/player_speed_dialog.dart';
import 'widgets/player_top_bar.dart';
import 'widgets/tv_subtitle_overlay.dart';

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
    this.embedFallbackSource,
    this.autoResume = false,
    this.startOver = false,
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

  /// The embed source this screen was reached through (the gate's own source).
  /// Used only as the last resort after every registry source is dead.
  final PlaySource? embedFallbackSource;

  /// HTML headers required by an already-resolved stream (VidZee's CDN answers
  /// 403 without its player origin). Ignored on the resolver path, which brings
  /// its own.
  final Map<String, String>? pinnedHeaders;

  /// Explicitly requested resume (e.g. from TV Details "Resume" button).
  final bool autoResume;

  /// Explicitly requested start from the beginning (e.g. "Play from beginning").
  final bool startOver;

  @override
  ConsumerState<DirectPlayerScreen> createState() => _DirectPlayerScreenState();
}

class _DirectPlayerScreenState extends ConsumerState<DirectPlayerScreen>
    with WidgetsBindingObserver {
  /// libmpv for streams; Media3/ExoPlayer for downloaded files.
  late PlaybackSurface _surface;

  /// True once the frame-level HDR check fired, so the swap can never loop.
  bool _hdrUpgradeTried = false;

  /// Set once the last-resort registry sweep has run for this title.
  bool _deepResolveTried = false;

  /// Every URL this screen has already opened. Candidate lists get merged and
  /// re-sorted while a stream is dying, so "the next one" cannot be an index.
  final Set<String> _triedUrls = {};

  /// The background registry pass started behind a pinned stream. The embed
  /// must not open before it finishes — that is what sent The Matrix to the
  /// WebView 7 s before 29 alternatives arrived.
  Future<void>? _fallbacksTask;

  /// Registry results for this title, so `_resolve` does not scrape twice
  /// (the first pass and the resolver both used to run every scraper).
  List<RankedCandidate>? _registryCache;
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

  /// Progress of the source sweep, shown under the loading spinner:
  /// "Searching sources · 12 of 38" while it looks, then "Movy · 3 of 32"
  /// once a list exists. The registry reports each provider as it finishes.
  int _sourcesAnswered = 0;
  int _sourcesTotal = 0;

  /// HLS renditions of the stream that is playing, highest first. Empty for
  /// progressive files and for media playlists (single rendition) — the
  /// selector only appears when there is something to choose.
  List<HlsVariant> _hlsVariants = const [];

  /// The rendition the user pinned, or null for automatic.
  int? _qualityHeight;

  /// True once an external subtitle was accepted after `open` — mpv reports no
  /// track for a side-loaded file on some builds, so this is the honest signal
  /// the "Could not load …" snackbar must not ignore.
  bool _subtitleApplied = false;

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
    // A gate-pinned stream also arrives as `torrentUrl` (it is just a
    // pre-resolved URL), so the swarm wording keys on the infohash instead —
    // otherwise a VidZee HLS stream said "Connecting to torrent swarm".
    if (widget.torrentHash != null) {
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

  /// The line under the spinner: which provider is being opened, and where it
  /// sits in the list. Null when there is nothing truthful to say.
  /// 'hw'/'sw' for the current media. Media3 is always hardware.
  String get _decodeLabel => _surface is PlayerSurface
      ? (_surface as PlayerSurface).decodeModeLabel
      : 'hw';

  /// `exo` or `mpv`, so the corner line says which engine actually ran on a box
  /// with no adb.
  String get _engineLabel => _surface is Media3Surface ? 'exo' : 'mpv';

  /// The stream Auto should start: embed fetch order (Cinejoy first), then
  /// English tier, then quality — mirroring embed-server's walk instead of
  /// "highest score wins" (which put 2160p 111477/3EyedRaven rows first).
  /// Rows above the ceiling never win while something inside it exists.
  RankedCandidate? _autoCandidate() {
    final inside = _candidates
        .where((c) => !c.isRejected && !c.overCeiling)
        .toList();
    final playable = inside.isNotEmpty
        ? inside
        : _candidates.where((c) => !c.isRejected).toList();
    if (playable.isEmpty) return null;
    final ordered = _fetchOrdered(playable, pinCurrent: false);
    final pick = ordered.first;
    final h = pick.info.height;
    if (h != null && h < 720) {
      log('auto: fetch-order pick is ${h}p — tolerating it (priority order)');
    }
    return pick;
  }

  /// Provider named at the end of a scraped title — `The Odyssey [VidZee]`.
  /// This is what the label under the title has to show: the server that is
  /// actually feeding the picture, not whichever one was picked at launch.
  static String? _providerFromTitle(String title) {
    final m = RegExp(r'\[([^\]]+)\]\s*$').firstMatch(title.trim());
    final value = m?.group(1)?.trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  /// MediaCodec the platform player picked, shortened: `c2.android` is
  /// software on most boxes, `c2.amlogic`/`OMX.amlogic` hardware.
  String get _decoderLabel {
    final surface = _surface;
    if (surface is! Media3Surface) return '';
    final name = _snap.decoderName;
    if (name == null || name.isEmpty) return '';
    final parts = name.split('.');
    return parts.length >= 2 ? '${parts[0]}.${parts[1]}' : name;
  }

  /// '23.9fps d3/v12' — rendered rate plus where frames were lost. Empty for
  /// Media3 (its counters are not exposed here).
  String get _statsLabel =>
      _surface is PlayerSurface ? (_surface as PlayerSurface).statsLabel : '';

  String? get _sourceStatusLine {
    if (_candidates.isEmpty) {
      if (_sourcesTotal > 0) {
        return 'Searching sources · $_sourcesAnswered of $_sourcesTotal';
      }
      return null;
    }
    final idx = _currentCandidateIndex.clamp(0, _candidates.length - 1);
    final c = _candidates[idx];
    var provider = _providerOf(c);
    if (!c.stream.title.contains('[') && widget.embedFallbackSource != null) {
      provider = widget.embedFallbackSource!.label;
    }
    final base = '$provider · ${idx + 1} of ${_candidates.length}';
    // The list is still filling while this one is being opened: say so, so a
    // "1 of 1" reads as "the only one so far", not "the only one there is".
    if (_sourcesTotal > 0 && _sourcesAnswered < _sourcesTotal) {
      return '$base · searching $_sourcesAnswered/$_sourcesTotal';
    }
    return base;
  }

  /// Scraped rows carry "label [Provider]"; resolver/torrent rows carry their
  /// own title (`Offline Download`, the release name). Show the provider when
  /// there is one, never an empty string.
  static String _providerOf(RankedCandidate c) {
    final title = c.stream.title;
    final open = title.lastIndexOf('[');
    final close = title.lastIndexOf(']');
    if (open >= 0 && close > open) {
      return title.substring(open + 1, close);
    }
    return title.split(' · ').first;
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

  /// Persisted subtitle preferences (language / size / background / delay),
  /// mirroring the embed player's `hs.sub.*` prefs. Loaded in initState;
  /// defaults apply until then.
  SubtitlePreferences _subPrefs = SubtitlePreferences();
  bool _subsLoading = false;
  bool _subsFailed = false;
  bool _subsLoadedOnce = false;
  int _subsGeneration = 0;
  int _subsRetryCount = 0;
  Timer? _subsRetryTimer;

  /// True once a media is open on the surface: auto-pick may only *apply*
  /// a subtitle from then on (mpv's sub-add has no media to attach to
  /// before that — it fails silently).
  bool _mediaOpened = false;

  /// In-flight external-subtitle apply, used to serialise concurrent calls
  /// (auto-pick racing _play's apply block): the second sub-add of the same
  /// file replaces rather than appends, so its track-count check would
  /// falsely report failure and prune the language's rows.
  Future<void>? _subtitleApplyFuture;

  /// Live picker rows/status for the open subtitles dialog (the catalogue
  /// keeps merging in the background after the dialog opens).
  final ValueNotifier<List<TrackOption>> _subOptionsNotifier =
      ValueNotifier<List<TrackOption>>(const []);
  final ValueNotifier<String> _subStatusNotifier = ValueNotifier<String>('');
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

  /// Immutable progress floor for this title/episode: the position stored
  /// on disk when this screen opened. Unlike [_historyProgressMs] it never
  /// follows session writes downward, and (with [_resetAllowed]) it makes
  /// resetting progress toward 0 impossible outside "Always Start Over".
  int _storedProgressFloorMs = 0;

  /// Last snapshot-driven rebuild (see the throttle in _onSnapshot).
  DateTime? _lastSnapshotRebuildAt;

  /// The ONLY sanctioned reset: resume behaviour set to "Always Start Over"
  /// (`'Never'` internally), captured when the resume decision is made.
  /// Prompt taps, scrubs and failed seeks do not qualify, however explicit
  /// they feel in the moment. A field (not a provider read) so the
  /// dispose-time flush can use it safely.
  bool _resetAllowed = false;

  /// Longest duration seen for this title. A short/wrong stream (advert,
  /// trailer) must never overwrite the film's real duration and make the
  /// progress fraction jump past the 95% Continue-Watching cutoff.
  int _historyDurationMs = 0;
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

  /// TMDB runtime in ms as a strict duration reference — movies only (an
  /// episode runtime is a season average, so TV passes 0 and relies on the
  /// stored duration instead).
  int get _expectedMsForResume =>
      widget.itemType == 'movie' && _expectedRuntimeMinutes != null
      ? _expectedRuntimeMinutes! * 60000
      : 0;

  /// Streams proven to be the wrong content. Never offered again.
  final Set<String> _rejectedUrls = {};

  /// Providers caught serving the wrong video, by name, with a strike per
  /// offence. Session-wide (static): a source that handed over a troll clip is
  /// tried last for the next film too, not only for the one it ruined.
  static final Map<String, int> _providerStrikes = {};

  /// Label → scraper id for display providers (`Cinejoy Light` → `cinejoy`).
  /// Built once from the factories so new scrapers need no extra mapping.
  static final Map<String, String> _labelToScraperId = {
    for (final e in kScraperFactories.entries)
      e.value().label.toLowerCase(): e.key,
    'framextv': 'framex',
    '3eyedraven': 'threeyedraven',
    'playtorrio': '111477',
    '111477': '111477',
    'streamos': 'framex',
  };

  /// Scraper id for a candidate: stamped id first, then provider-label match.
  String _candidateScraperId(RankedCandidate c) {
    if (c.scraperId.isNotEmpty) return c.scraperId;
    final tag = (_providerFromTitle(c.stream.title) ?? '').toLowerCase();
    if (tag.isEmpty) return '';
    String? bestId;
    var bestLen = -1;
    for (final e in _labelToScraperId.entries) {
      if (tag.startsWith(e.key) && e.key.length > bestLen) {
        bestLen = e.key.length;
        bestId = e.value;
      }
    }
    return bestId ?? '';
  }

  int _compareFetch(RankedCandidate a, RankedCandidate b) {
    final canon = ScraperRegistry.compareCanonical(
      _candidateScraperId(a),
      _candidateScraperId(b),
      kCanonicalScraperOrder,
    );
    if (canon != 0) return canon;
    final eng = ScraperRegistry.englishRankOf(
      a.stream.title,
      a.stream.url,
    ).compareTo(ScraperRegistry.englishRankOf(b.stream.title, b.stream.url));
    if (eng != 0) return eng;
    final tier = fetchQualityTier(a.info.height)
        .compareTo(fetchQualityTier(b.info.height));
    if (tier != 0) return tier;
    final ceil = (a.overCeiling ? 1 : 0).compareTo(b.overCeiling ? 1 : 0);
    if (ceil != 0) return ceil;
    return b.score.compareTo(a.score);
  }

  /// Embed fetch-order sort (stable): rejected last, then canonical scraper
  /// order, English tier, quality tier, score. The currently-playing
  /// candidate stays pinned first so merge callers keep index-0 semantics.
  List<RankedCandidate> _fetchOrdered(
    List<RankedCandidate> list, {
    bool pinCurrent = true,
  }) {
    if (list.length < 2) return list;
    final currentIdx = (!pinCurrent || _currentUrl == null)
        ? -1
        : list.indexWhere((c) => c.stream.url == _currentUrl);
    final decorated = [for (var i = 0; i < list.length; i++) (i, list[i])];
    decorated.sort((a, b) {
      final aCur = a.$1 == currentIdx;
      final bCur = b.$1 == currentIdx;
      if (aCur != bCur) return aCur ? -1 : 1;
      final aRej = a.$2.isRejected ? 1 : 0;
      final bRej = b.$2.isRejected ? 1 : 0;
      if (aRej != bRej) return aRej.compareTo(bRej);
      final f = _compareFetch(a.$2, b.$2);
      return f != 0 ? f : a.$1.compareTo(b.$1);
    });
    return [for (final d in decorated) d.$2];
  }

  /// Fetch-orders the list, then puts candidates from struck providers last.
  /// Stable for everything else.
  List<RankedCandidate> _demoteBadProviders(List<RankedCandidate> list) {
    final ordered = _fetchOrdered(list);
    if (_providerStrikes.isEmpty) return ordered;
    int strikes(RankedCandidate c) {
      var worst = 0;
      for (final entry in _providerStrikes.entries) {
        if (c.stream.title.contains(entry.key) && entry.value > worst) {
          worst = entry.value;
        }
      }
      return worst;
    }

    final decorated = [
      for (var i = 0; i < ordered.length; i++) (i, ordered[i]),
    ];
    decorated.sort((a, b) {
      final s = strikes(a.$2).compareTo(strikes(b.$2));
      return s != 0 ? s : a.$1.compareTo(b.$1);
    });
    return [for (final d in decorated) d.$2];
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

  Duration? _pendingSeekTarget;
  DateTime? _pendingSeekAt;
  static const Duration _kPendingSeekWindow = Duration(milliseconds: 1500);

  double get _seekTarget =>
      _durationSeconds == 0 ? 1 : _durationSeconds.toDouble();

  void _onScrub(double v) {
    setState(() {
      _scrubbing = true;
      _pendingSeekTarget = null;
      _pendingSeekAt = null;
      _seekValue = v.clamp(0, _seekTarget);
      _playbackSeconds = _seekValue.round();
    });
  }

  void _onScrubEnd(double v) {
    setState(() {
      _scrubbing = false;
      _pendingSeekTarget = null;
      _pendingSeekAt = null;
      _seekValue = v.clamp(0, _seekTarget);
    });
    unawaited(_surface.seek(Duration(seconds: _seekValue.round())));
    _resetHideTimer();
  }

  bool _uiVisible = true;
  bool _locked = false;
  double _playbackRate = 1.0;
  double _brightness = 0.5;

  /// True once this candidate's resume was retried on ExoPlayer. mpv wedges
  /// when a seek lands on the 4K HLS sources (movy/cno): duration known, clock
  /// frozen, black picture. ExoPlayer seeks the same playlist correctly, so the
  /// stream gets one second chance before the candidate is abandoned.
  bool _resumeMedia3Tried = false;

  /// Set once a device proves it cannot present an HDR surface at all. Every
  /// later open in this run then goes straight to software instead of spending
  /// five seconds failing on ExoPlayer first (Helio P60 + Dolby Vision).
  static bool _hdrSurfaceBlocked = false;

  /// Watches an ExoPlayer open that never produces a picture. Weak SoCs fail
  /// HDR there (no HW HDR surface), and the file then simply never plays —
  /// VLC manages it in software, so the app degrades instead of giving up.
  Timer? _videoWatchdog;

  /// True once the software (libmpv + tone-map) path was tried for this title,
  /// so a device that cannot do HDR at all does not loop between engines.
  bool _mpvFallbackTried = false;

  Timer? _hideTimer;

  final Map<int, dynamic> _seasonCache = {};
  List<Season> _seasons = const [];
  bool _isTv = false;
  List<SubtitleCue> _overlaySubtitleCues = const [];
  final ValueNotifier<String> _activeSubtitleText = ValueNotifier<String>('');

  void _syncActiveSubtitleText([Duration? pos]) {
    final p = pos ?? _snap.position;
    final next = _overlaySubtitleCues.isEmpty
        ? ''
        : activeSubtitleText(
            _overlaySubtitleCues,
            p.inMilliseconds - _subtitleDelay.inMilliseconds,
          );
    if (_activeSubtitleText.value != next) {
      _activeSubtitleText.value = next;
    }
  }

  late final MovieRepository _repo;
  late final String _profileId;
  late final String _ownerId;
  late final bool _highRefreshUi;
  final CastService _castService = CastService();

  StreamSubscription<({ScrapedSource source, bool verified})>? _embedSseSub;
  Completer<ScrapedSource?>? _firstEmbedStream;
  Timer? _embedUnverifiedTimer;
  bool _embedPlaying = false;
  bool _embedSseDone = false;
  bool _localBackupTriggered = false;
  int _lastGoodPositionMs = 0;
  final Set<String> _resignedUrls = {};
  final Set<String> _verifiedEmbedUrls = {};
  final ValueNotifier<int> _serverListVersion = ValueNotifier<int>(0);

  Duration? _preservedSwitchPosition() {
    final posMs = _snap.position.inMilliseconds > 5000
        ? _snap.position.inMilliseconds
        : _lastGoodPositionMs;
    if (posMs > 0) return Duration(milliseconds: posMs);
    if (_startAtMs > 0) return Duration(milliseconds: _startAtMs);
    return null;
  }

  void _startEmbedSse() {
    unawaited(_embedSseSub?.cancel());
    _embedSseSub = null;
    _embedUnverifiedTimer?.cancel();
    _embedUnverifiedTimer = null;
    _embedPlaying = false;
    _embedSseDone = false;
    _localBackupTriggered = false;
    _verifiedEmbedUrls.clear();

    final sourceSettings = ref.read(sourceSettingsProvider);
    if (sourceSettings.disabled.contains('embed')) {
      _firstEmbedStream = null;
      _embedSseDone = true;
      return;
    }

    final completer = Completer<ScrapedSource?>();
    _firstEmbedStream = completer;

    final playSettings = ref.read(playbackSettingsProvider);
    final options = RankOptions(
      maxSizeGb: playSettings.maxSizeGb,
      maxHeight: playSettings.maxHeight,
    );
    final registry = ref.read(scraperRegistryProvider);
    final req = ScrapeRequest(
      tmdbId: widget.itemId,
      type: widget.itemType,
      season: _dynSeason,
      episode: _dynEpisode,
    );

    ScrapedSource? firstUnverified;
    _embedSseSub = EmbedResolveScraper().resolveStream(req).listen(
      (ev) {
        if (!mounted) return;
        final ranked = registry.rank([ev.source], options: options);
        final existingUrls = _candidates.map((c) => c.stream.url).toSet();
        final fresh = [
          for (final c in ranked)
            if (existingUrls.add(c.stream.url)) c,
        ];

        void applyArrival() {
          if (fresh.isNotEmpty) {
            _candidates = _demoteBadProviders([..._candidates, ...fresh]);
            final ci = _currentUrl == null
                ? -1
                : _candidates.indexWhere((c) => c.stream.url == _currentUrl);
            if (ci >= 0) _currentCandidateIndex = ci;
          }
          if (ranked.isNotEmpty) {
            if (ev.verified) {
              _verifiedEmbedUrls.add(ev.source.url);
            }
            final pool = _scrapedPool[ev.source.provider] ??= [];
            final existingIdx = pool.indexWhere((e) => e.url == ev.source.url);
            if (existingIdx < 0) {
              pool.add(ev.source);
            } else if (ev.verified) {
              pool[existingIdx] = ev.source;
            }
            if (!_scrapedByProvider.containsKey(ev.source.provider) ||
                ev.verified) {
              _scrapedByProvider = {
                ..._scrapedByProvider,
                ev.source.provider: ev.source,
              };
            }
          }
        }

        if (_embedPlaying && !_uiVisible) {
          applyArrival();
        } else {
          setState(applyArrival);
        }
        _serverListVersion.value++;
        if (ev.verified && !completer.isCompleted) {
          _embedUnverifiedTimer?.cancel();
          _embedUnverifiedTimer = null;
          completer.complete(ev.source);
        } else if (firstUnverified == null) {
          firstUnverified = ev.source;
          _embedUnverifiedTimer ??= Timer(
            const Duration(milliseconds: 2500),
            () {
              if (!completer.isCompleted) {
                completer.complete(firstUnverified);
              }
            },
          );
        }
      },
      onError: (Object e) {
        log('direct player: embed SSE error: $e');
        _embedUnverifiedTimer?.cancel();
        _embedUnverifiedTimer = null;
        _embedSseDone = true;
        _serverListVersion.value++;
        if (!completer.isCompleted) completer.complete(firstUnverified);
      },
      onDone: () {
        _embedUnverifiedTimer?.cancel();
        _embedUnverifiedTimer = null;
        _embedSseDone = true;
        _serverListVersion.value++;
        if (!completer.isCompleted) completer.complete(firstUnverified);
      },
    );
  }

  void _onCastChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _openCastSheet() async {
    final local = _initialLocalPath ?? widget.localFilePath;
    final url = _currentUrl ?? local ?? '';
    if (url.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for video to load before casting'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    _hideTimer?.cancel();
    final headers = _candidates.isNotEmpty
        ? (_candidates[_currentCandidateIndex.clamp(0, _candidates.length - 1)]
                  .headers ??
              const <String, String>{})
        : (widget.pinnedHeaders ?? const <String, String>{});
    final epSubtitle = widget.itemType == 'tv'
        ? 'S$_dynSeason:E$_dynEpisode${_episodeTitle != null ? ' · $_episodeTitle' : ''}'
        : null;
    await CastSheet.show(
      context,
      castService: _castService,
      sourceUrl: url,
      title: _title.isEmpty ? 'TMovies' : _title,
      subtitle: epSubtitle,
      posterUrl: _posterPath != null ? AppConfig.poster(_posterPath) : null,
      localFilePath: local,
      headers: headers,
      subtitleCues: _overlaySubtitleCues,
      currentPosition: _snap.position,
      onCastStarted: () => unawaited(_surface.pause()),
      onCastStopped: (pos) {
        if (pos > Duration.zero) unawaited(_surface.seek(pos));
        unawaited(_surface.play());
      },
    );
    if (mounted) _resetHideTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Backgrounding/killing the app used to lose up to a timer interval of
    // progress; flush on every transition away from the foreground.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _flushProgress();
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _castService.addListener(_onCastChanged);
    _isTv = ref.read(isTvProvider);
    _repo = ref.read(movieRepoProvider);
    _profileId = ref.read(profileIdProvider);
    _ownerId = ref.read(ownerIdProvider);
    _highRefreshUi = ref.read(playbackSettingsProvider).highRefreshRate;
    // A device that already failed an HDR surface goes straight to software,
    // including on later launches.
    _hdrSurfaceBlocked = ref.read(settingsServiceProvider).hdrSurfaceBlocked;
    _dynSeason = widget.season;
    _dynEpisode = widget.episode;

    // Persisted subtitle preferences (embed parity): saved language, size,
    // background and sync delay apply from the first open and survive
    // stream switches, unlike the old session-only delay that _play reset.
    unawaited(() async {
      _subPrefs = await SubtitlePreferences.load();
      if (!mounted) return;
      _subtitleDelay = Duration(milliseconds: _subPrefs.delayMs);
      _applySubtitleStyle(save: false);
      _autoPickSubtitle();
      _refreshSubtitleOptions();
    }());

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
    // 'compat' is the weak-device route: software decode + HDR tone mapping,
    // the same thing VLC does when the SoC/GPU cannot present an HDR surface.
    final compatMode = settings.localVideoEngine == 'compat';
    final forcedMpv =
        !Platform.isAndroid ||
        kLocalMpv ||
        settings.localVideoEngine == 'mpv' ||
        compatMode;
    // On a TV box ExoPlayer is the better engine: MediaCodec renders into a
    // Surface/Texture zero-copy, while libmpv's copy-back path is what dropped
    // frames on a Mali-G31 at 1080p. Torrents stay on libmpv (the stats chip
    // and TorrServer loopback are wired to it).
    // Any TV playback goes through ExoPlayer unless the user pinned mpv. The
    // old `torrentHash == null` test was wrong: a gate-pinned HLS stream also
    // arrives with a hash, so the TV kept landing on libmpv's copy-back path —
    // with HEVC excluded from hardware — and dropping frames. ExoPlayer plays a
    // loopback TorrServer URL perfectly well; only its stats chip is lost.
    // Default both phone and TV network streams + local files to ExoPlayer
    // (Media3) for instant HLS/DASH resume and zero-copy hardware decode,
    // keeping libmpv as fallback for MKV/exotic codecs or when explicitly pinned.
    _surface = !forcedMpv
        ? Media3Surface()
        : (compatMode
              ? (PlayerSurface()
                  ..localDecodeMode = 'software'
                  ..forceToneMap = true)
              : PlayerSurface());
    if (_surface case final PlayerSurface p) {
      p.localDecodeMode = settings.localDecodeMode;
      p.preferHardwareSdr = ref.read(isTvProvider);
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
      final url = _currentUrl ?? '';
      if (Platform.isAndroid &&
          _surface is PlayerSurface &&
          url.startsWith('http') &&
          !_resumeMedia3Tried) {
        // mpv cannot serve this offset on the 4K HLS sources. ExoPlayer reads
        // the same playlist and seeks by segment, so give the source one more
        // chance before throwing it away.
        _resumeMedia3Tried = true;
        unawaited(_retryResumeOnMedia3());
        return;
      }
      // A stall on one source must not throw away the whole list: move on (the
      // advance path sweeps the registry before it reaches the embed).
      unawaited(_advanceCandidateOrEmbed('resume stalled after seek', _snap));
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
    WidgetsBinding.instance.removeObserver(this);
    _castService.removeListener(_onCastChanged);
    unawaited(_castService.stopAndDisconnect());
    _castService.dispose();
    unawaited(_embedSseSub?.cancel());
    _embedSseSub = null;
    _embedUnverifiedTimer?.cancel();
    _embedUnverifiedTimer = null;
    _videoWatchdog?.cancel();
    if (_isTv) unawaited(TvChannel.keepScreenOn(false));
    _hideTimer?.cancel();
    // `cancel()` returns void, unlike `PlayerSurface.dispose()`.
    _progressTimer?.cancel();
    _torrentStatsTimer?.cancel();
    _flushProgress(useCachedRefs: true);
    _subsRetryTimer?.cancel();
    _subOptionsNotifier.dispose();
    _subStatusNotifier.dispose();
    _activeSubtitleText.dispose();
    _serverListVersion.dispose();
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
      DisplayChannel.releaseVideoRefresh(highRefreshUi: _highRefreshUi),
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
        _applyResumeDecision(history, settings);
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

    // Start embed-server SSE immediately in parallel with TMDB metadata and
    // watch history instead of waiting 3-7s before resolving streams.
    if (widget.torrentUrl == null || widget.torrentUrl!.isEmpty) {
      _startEmbedSse();
    }

    if (_title.isEmpty && widget.title != null && widget.title!.isNotEmpty) {
      _title = widget.title!;
    }
    _dynSeason = widget.season;
    _dynEpisode = widget.episode;

    // Only await the local SQLite history lookup before starting playback so
    // TMDB network calls and DB writes never block first play / resume.
    ContinueWatchingData? history;
    var isMatchingEpisode = widget.itemType != 'tv';
    try {
      history = await repo.getContinueWatchingItem(
        widget.itemId,
        profileId,
        ownerId,
      );
      if (_title.isEmpty && history != null && history.title.trim().isNotEmpty) {
        _title = history.title.trim();
        _posterPath ??= history.posterPath;
      }
      isMatchingEpisode = _applyResumeDecision(history, settings);
      log(
        'direct player resume: history=${history?.progressMs ?? 0}ms '
        'behavior=${settings.resumeBehavior} autoResume=${widget.autoResume} '
        'startOver=${widget.startOver} startAt=${_startAtMs}ms '
        'isMatching=$isMatchingEpisode',
      );
    } catch (e) {
      log('direct player: history lookup failed: $e');
    }

    unawaited(() async {
      final detailsFuture = () async {
        try {
          final details = await repo
              .getDetails(widget.itemId, widget.itemType)
              .timeout(const Duration(seconds: 8));
          if (!mounted) return;
          setState(() {
            if (_title.isEmpty) _title = details.displayTitle;
            _year = details.displayYear;
            _posterPath ??= details.posterPath;
            _seasons = details.seasons ?? const [];
            _expectedRuntimeMinutes = widget.itemType == 'movie'
                ? details.runtime
                : (details.episodeRunTime?.isNotEmpty ?? false
                      ? details.episodeRunTime!.first
                      : null);
          });
        } catch (e) {
          log('direct player: details load failed: $e');
          if (_title.isEmpty && mounted) {
            await Future<void>.delayed(const Duration(seconds: 3));
            if (!mounted || _title.isNotEmpty) return;
            try {
              final retry = await repo
                  .getDetails(widget.itemId, widget.itemType)
                  .timeout(const Duration(seconds: 8));
              if (!mounted) return;
              setState(() {
                if (_title.isEmpty) _title = retry.displayTitle;
                _year = retry.displayYear;
                _posterPath ??= retry.posterPath;
                _seasons = retry.seasons ?? const [];
              });
            } catch (_) {}
          }
        }
      }();

      final extIdsFuture = () async {
        try {
          final extIds = await repo
              .getExternalIds(widget.itemId, widget.itemType)
              .timeout(const Duration(seconds: 4));
          if (mounted) {
            _imdbId = extIds.imdbId;
            _tvdbId = extIds.tvdbId;
          }
        } catch (_) {}
      }();

      await Future.wait([detailsFuture, extIdsFuture]);
      if (!mounted) return;
      unawaited(_probeServers());
      unawaited(_loadSubtitles());
      unawaited(_loadIntroSegments());
      try {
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
            durationMs: Value(isMatchingEpisode ? (history?.durationMs ?? 0) : 0),
          ),
        );
        await repo.removeFromWatchlist(widget.itemId, profileId, ownerId);
      } catch (e) {
        log('direct player: progress row upsert failed: $e');
      }
      if (widget.itemType == 'tv' && mounted) {
        unawaited(
          _seasonDetails(_dynSeason)
              .timeout(const Duration(seconds: 3), onTimeout: () => null)
              .then((sd) {
                if (mounted && sd != null) {
                  setState(() => _episodeTitle = _titleOf(sd, _dynEpisode));
                }
              }),
        );
      }
    }());

    if (!mounted) return;
    await _loadAndAutoPlay(settings);
  }

  /// Applies resume vs start-over policy for [history] and returns whether the
  /// stored history item matches the requested movie or episode.
  bool _applyResumeDecision(
    ContinueWatchingData? history,
    PlaybackSettings settings,
  ) {
    final isMatchingEpisode =
        widget.itemType != 'tv' ||
        (history != null &&
            (history.season == null || history.season == widget.season) &&
            (history.episode == null || history.episode == widget.episode));

    _resetAllowed = settings.resumeBehavior == 'Never';

    // The stored floor is captured for EVERY matching open — including an
    // explicit start-over entry — and never follows writes downward. It is
    // what makes resetting progress to ~0 impossible unless the resume
    // behaviour setting is "Always Start Over" (see _resetAllowed).
    if (history != null && isMatchingEpisode) {
      _historyDurationMs = history.durationMs;
      // Duration strictness: a pair whose progress exceeds its own duration
      // is corrupt (older bug, or the duration shrank since) — clamp the
      // in-memory floor to the duration so the row rewritten on open is at
      // least self-consistent (100 %, i.e. finished, instead of >100 %).
      _historyProgressMs =
          history.durationMs > 0 && history.progressMs > history.durationMs
          ? history.durationMs
          : history.progressMs;
      _storedProgressFloorMs = _historyProgressMs;
    }

    if (widget.startOver) {
      _startAtMs = 0;
      _showResumePrompt = false;
      _userStartedOver = true;
      return isMatchingEpisode;
    }

    if (history != null && isMatchingEpisode) {
      // ...and a corrupt/finished pair is never offered as a resume: no
      // auto-seek to 99 %, no prompt pointing at an ending.
      final usableResume = isUsableResumePoint(
        progressMs: history.progressMs,
        durationMs: history.durationMs,
        expectedMs: _expectedMsForResume,
      );
      if (!usableResume && history.progressMs > 0) {
        log(
          'direct player resume: stored pair ${history.progressMs}ms/'
          '${history.durationMs}ms is not a usable resume point '
          '(corrupt or finished) — starting at 0',
        );
      }
      final thresholdMs = widget.autoResume ? 10000 : 30000;
      if (usableResume && history.progressMs > thresholdMs) {
        if (widget.autoResume || _isTv) {
          if (widget.autoResume || settings.resumeBehavior != 'Never') {
            _startAtMs = history.progressMs;
          }
          _showResumePrompt = false;
        } else {
          if (settings.resumeBehavior == 'Always') {
            _startAtMs = history.progressMs;
          } else if (settings.resumeBehavior == 'Ask') {
            _showResumePrompt = true;
          }
        }
      }
    }
    return isMatchingEpisode;
  }

  Future<void> _loadAndAutoPlay(
    PlaybackSettings settings, {
    String? localPath,
  }) async {
    // The local HDR probe may still be choosing the engine; the first open must
    // land on the final surface (a texture shows HDR as unmapped SDR).
    await _awaitEngineReady();
    if (!mounted) return;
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
      // A tap on Resume/Start over can beat this line: `_resumeNow` finds no
      // candidates yet (they are created here, after the engine probe), parks
      // the choice in `_resumePending`, and returns. Honour it now instead of
      // leaving the prompt spinning forever.
      if (_resumePending || _startOverPending) {
        await _runPendingPlaybackChoice();
        return;
      }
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
      // The gate (VidZee/Hexa) or a torrent hands over one URL. Ask the registry
      // for real sources in the background right away — while a resume prompt
      // is still up, so the list is ready before playback — and keep them
      // behind the pinned stream: a wrong/stalled one then has somewhere to
      // fall back to instead of the embed, and the menu offers them.
      _fallbacksTask = _addRegistryFallbacks(candidate);
      if (_showResumePrompt) return;
      _currentCandidateIndex = 0;
      await _play(candidate);
      return;
    }

    // 1. Primary path: real-time SSE from embed-server (pre-verified, relayed).
    // Local phone scrapers are kept strictly as a backup if embed-server is
    // disabled, unreachable, or returns zero streams.
    final embedFuture = _firstEmbedStream?.future;
    if (embedFuture != null) {
      final embedFirst = await embedFuture.timeout(
        const Duration(seconds: 35),
        onTimeout: () => null,
      );
      if (!mounted) return;
      final embedPlayable = _candidates.where((c) => !c.isRejected).toList();
      if (embedFirst != null || embedPlayable.isNotEmpty) {
        _embedPlaying = true;
        setState(() => _error = null);
        if (_resumePending || _startOverPending) {
          await _runPendingPlaybackChoice();
          return;
        }
        if (_showResumePrompt) return;
        final chosen = _autoCandidate() ??
            (embedPlayable.isNotEmpty
                ? embedPlayable.first
                : RankedCandidate(
                    stream: ResolverStream(
                      title: '${embedFirst!.title} [${embedFirst.provider}]',
                      url: embedFirst.url,
                      mimeType: embedFirst.mimeType,
                      subtitles: embedFirst.subtitles,
                    ),
                    info: ReleaseParser.parse(embedFirst.title),
                    score: 1000,
                    scraperId: embedFirst.scraperId,
                  ));
        final idx = _candidates.indexOf(chosen);
        if (idx >= 0) _currentCandidateIndex = idx;
        log(
          'direct player: playing embed-server SSE stream immediately '
          '(${chosen.stream.title}) — local scrapers skipped',
        );
        await _play(chosen);
        return;
      }
    }

    // 1a. Local phone scraper backup: only runs when embed-server is disabled,
    // timed out, or returned zero streams.
    _localBackupTriggered = true;
    final scraped = await _scrapedCandidates(
      exclude: const <String>{},
      options: RankOptions(
        maxSizeGb: settings.maxSizeGb,
        maxHeight: settings.maxHeight,
      ),
      instantTopSource: true,
    );

    // Instant top-source start: a top-10 provider answered first — play it
    // NOW instead of waiting out the PlayTorrio pass too. The remaining
    // scrapers keep fetching in the background and merge in via onLate;
    // the late-arrival switch still upgrades fetch order/2160p within 20 s.
    final instantPlayable = _lastScrapeWasInstant
        ? scraped.where((c) => !c.isRejected).toList()
        : const <RankedCandidate>[];
    if (instantPlayable.isNotEmpty && mounted) {
      setState(() {
        _candidates = _demoteBadProviders(instantPlayable);
        _error = null;
      });
      if (_resumePending || _startOverPending) {
        await _runPendingPlaybackChoice();
        return;
      }
      if (!_showResumePrompt) {
        final chosen = _autoCandidate() ?? instantPlayable.first;
        final idx = _candidates.indexOf(chosen);
        if (idx >= 0) _currentCandidateIndex = idx;
        log(
          'direct player: instant top-source playback '
          '(${chosen.stream.title}) — remaining sources fetching in background',
        );
        await _play(chosen);
        return;
      }
      // Resume prompt is up: fall through to the normal flow below (which
      // honours the prompt at its playback points).
    }

    // Play what the scrapers already found NOW (unless a resume prompt is
    // still deciding): PlayTorrio and the debrid resolver used to be
    // awaited before first playback, adding their full round-trips after
    // usable sources were already in hand. They now fill in behind the
    // playing stream (see _backgroundFills).
    final scrapedPlayable = scraped.where((c) => !c.isRejected).toList();
    if (scrapedPlayable.isNotEmpty &&
        !(_showResumePrompt && !_resumePending && !_startOverPending)) {
      setState(() {
        _candidates = _demoteBadProviders(scrapedPlayable);
        _error = null;
      });
      _fallbacksTask = _backgroundFills(settings);
      if (_resumePending || _startOverPending) {
        await _runPendingPlaybackChoice();
        return;
      }
      final chosen = _autoCandidate() ?? scrapedPlayable.first;
      final idx = _candidates.indexOf(chosen);
      if (idx >= 0) _currentCandidateIndex = idx;
      log(
        'direct player: playing scraped source immediately '
        '(${chosen.stream.title}) — PlayTorrio/resolver fetching in background',
      );
      await _play(chosen);
      return;
    }

    // 1b. PlayTorrio direct HLS scraper: fast multi-CDN HLS streams.
    // Foreground only when the scrapers found nothing playable (or a resume
    // prompt is deciding) — otherwise it runs behind playback above.
    if (_title.isNotEmpty) {
      try {
        final ptAll = await _playTorrioCandidates();
        if (ptAll.isNotEmpty && mounted) {
          final directUrls = ptAll.map((c) => c.stream.url).toSet();
          final extras = scraped
              .where((c) => !directUrls.contains(c.stream.url))
              .toList();
          final all = [...extras, ...ptAll];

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
          await _play(_autoCandidate() ?? all.first);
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
        await _play(_autoCandidate() ?? scraped.first);
        return;
      }
      if (_isAutoSource && !_deepResolveTried) {
        _deepResolveTried = true;
        log(
          'direct player: first pass found nothing — sweeping the registry '
          'with the long budget before the embed',
        );
        final fresh = await _deepResolveFresh();
        if (fresh.isNotEmpty && mounted) {
          setState(() => _candidates = _demoteBadProviders(fresh));
          if (_showResumePrompt) {
            if (_resumePending || _startOverPending) {
              await _runPendingPlaybackChoice();
            }
            return;
          }
          _currentCandidateIndex = 0;
          await _play(_autoCandidate() ?? fresh.first);
          return;
        }
      }
      log('direct player: no playable releases, falling back to embed');
      log(
        'direct player: registry sweep found nothing — every source is dead '
        'for this title',
      );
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
    await _play(_autoCandidate() ?? playable.first);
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
    final next =
        widget.embedFallbackSource ??
        PlaySource.values.firstWhere(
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

  /// PlayTorrio's direct candidates (masters + expanded renditions), or
  /// empty when it has nothing / errors. Shared by the foreground path
  /// (nothing scraped playable) and [_backgroundFills].
  Future<List<RankedCandidate>> _playTorrioCandidates() async {
    if (_title.isEmpty) return const [];
    final ptStreams = await PlayTorrioStreamService().resolve(
      tmdbId: widget.itemId,
      title: _title,
      year: _year,
      mediaType: widget.itemType,
      season: _dynSeason,
      episode: _dynEpisode,
    );
    if (ptStreams.isEmpty) return const [];
    final directCandidates = ptStreams.map((s) {
      final info = ReleaseParser.parse(s.label);
      return RankedCandidate(
        stream: ResolverStream(
          title: s.label,
          url: s.url,
          subtitles: [
            for (final sub in s.subtitles) (lang: sub.lang, url: sub.url),
          ],
        ),
        info: info,
        score: s.quality == 'Adaptive HLS' ? 1000 : (info.height ?? 720),
        headers: s.headers,
        scraperId: '111477',
      );
    }).toList();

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
          scraperId: '111477',
        ),
    ];
    return [...directCandidates, ...variantCandidates];
  }

  /// Behind-playback fills: PlayTorrio, then the debrid resolver, merged
  /// into the live candidate list as they land (fallbacks + menu rows).
  /// Assigned to [_fallbacksTask] so a dying stream waits for these instead
  /// of dropping straight to the embed.
  Future<void> _backgroundFills(PlaybackSettings settings) async {
    try {
      final pt = await _playTorrioCandidates();
      if (!mounted) return;
      if (pt.isNotEmpty) _mergeBackgroundCandidates(pt, 'PlayTorrio');
      final errorBefore = _error;
      final ranked = await _resolve(settings);
      if (!mounted) return;
      // _resolve reports failures via _error for the pre-play flow; behind
      // playback that must not splash over the video.
      if (_error != errorBefore) setState(() => _error = errorBefore);
      if (ranked.isNotEmpty) _mergeBackgroundCandidates(ranked, 'resolver');
    } catch (e) {
      log('direct player: background fills failed: $e');
    }
  }

  void _mergeBackgroundCandidates(List<RankedCandidate> fresh, String source) {
    final known = _candidates.map((c) => c.stream.url).toSet();
    final add = [
      for (final c in fresh)
        if (known.add(c.stream.url)) c,
    ];
    if (add.isEmpty) return;
    setState(() {
      _candidates = _demoteBadProviders([..._candidates, ...add]);
      final ci = _currentUrl == null
          ? -1
          : _candidates.indexWhere((c) => c.stream.url == _currentUrl);
      if (ci >= 0) _currentCandidateIndex = ci;
    });
    log(
      'direct player: $source appended ${add.length} background candidate(s)',
    );
  }

  /// Scraped sources, merged and gated the same way resolver releases are.
  /// Fetches the registry's candidates behind an already-playing pinned stream.
  ///
  /// The list is built from the playing candidate first, so nothing switches on
  /// its own; the new entries are fallbacks for a rejection/stall and rows in
  /// the source menu.
  Future<void> _addRegistryFallbacks(RankedCandidate playing) async {
    try {
      final settings = ref.read(playbackSettingsProvider);
      // Nobody waits on this pass: the pinned stream is already playing. So it
      // gets 25 s instead of the registry's 12 s — Movy (8-12 s) and Mapple
      // (~12 s) were being cut off and never reached the fallback list.
      final found = await _scrapedCandidates(
        exclude: {playing.stream.url},
        options: RankOptions(
          maxSizeGb: settings.maxSizeGb,
          maxHeight: settings.maxHeight,
        ),
        timeout: const Duration(seconds: 25),
      );
      if (!mounted || found.isEmpty) return;
      final merged = <RankedCandidate>[playing];
      final seen = <String>{playing.stream.url};
      for (final c in found) {
        if (seen.add(c.stream.url)) merged.add(c);
      }
      setState(() => _candidates = _demoteBadProviders(merged));
      log(
        'direct player: ${merged.length - 1} registry fallback(s) '
        'behind the pinned source',
      );
    } catch (e) {
      log('direct player: registry fallback failed: $e');
    }
  }

  /// Set by [_scrapedCandidates] when the returned batch came from the
  /// instant top-source path (first top-10 provider to answer) rather than
  /// the normal grace batch. The caller plays it immediately and skips the
  /// PlayTorrio/resolver phases; the rest still arrive via onLate.
  bool _lastScrapeWasInstant = false;

  Future<List<RankedCandidate>> _scrapedCandidates({
    required Set<String> exclude,
    required RankOptions options,
    Duration? timeout,
    bool forceRefresh = false,
    bool instantTopSource = false,
  }) async {
    _lastScrapeWasInstant = false;
    final registry = ref.read(scraperRegistryProvider);
    // Top-10 for instant start: the first ten canonical providers (the
    // hosted 'embed' aggregate excluded — its rows carry true provider ids
    // and qualify through those).
    final order = registry.fetchOrder.isNotEmpty
        ? registry.fetchOrder
        : kCanonicalScraperOrder;
    final instantIds = instantTopSource
        ? {for (final id in order.where((e) => e != 'embed').take(10)) id}
        : const <String>{};
    // A repeat open inside the cache window skips the whole scrape pass as
    // well: the rows are already known and 38 HTTP calls buy nothing.
    // (`forceRefresh` is the Sources-tab "Refresh sources" action.)
    final hit = forceRefresh ? null : _resolvedCache[_resolveKey];
    if (hit != null &&
        DateTime.now().difference(hit.at) < _resolvedCacheTtl &&
        hit.list.isNotEmpty) {
      log(
        'direct player: scrape skipped, ${hit.list.length} cached '
        'candidate(s)',
      );
      _lastScrapeWasInstant =
          instantTopSource &&
          hit.list.any(
            (c) => !c.isRejected && instantIds.contains(c.scraperId),
          );
      _restorePoolFromCache();
      return hit.list;
    }
    try {
      if (mounted) {
        setState(() {
          _sourcesTotal = registry.scrapers.length;
          _sourcesAnswered = 0;
        });
      }
      // Resolved once here and shared by every scraper that keys on imdb
      // (VidAPI, 111477 do); a lookup failure only costs those providers.
      // Reuse the bootstrap value when there is one, and never let a slow
      // lookup hold up the whole fan-out: 2 s, then proceed without it
      // (the deep pass retries with the cached value).
      final imdbId =
          _imdbId ??
          await ref
              .read(tmdbApiProvider)
              .getImdbId(widget.itemType, widget.itemId)
              .timeout(const Duration(seconds: 2), onTimeout: () => null);
      _imdbId ??= imdbId;
      final scraped = await registry.scrapeAll(
        ScrapeRequest(
          tmdbId: widget.itemId,
          type: widget.itemType,
          season: _dynSeason,
          episode: _dynEpisode,
          imdbId: imdbId,
          // Already fetched for the player title: saves providers (movy) a
          // metadata round trip before they can even build their seed call.
          title: _title,
          year: _year,
        ),
        // 18 s, not the registry's 12 s: movy needs ~13 s (its seed lookup plus
        // a wave of shards) and it is the main 4K source. The early return
        // below still starts playback in 4-10 s, so this budget only decides
        // how long the *late* merge keeps collecting, never how long the user
        // stares at the spinner.
        timeout: timeout ?? const Duration(seconds: 18),
        // Start on the first solid batch instead of waiting out every provider.
        // Four rows with at least one 1080p-or-adaptive after four seconds is
        // the point where more searching stops changing the pick.
        // 720p is enough to start: the 4K rows arrive a few seconds later and
        // the late upgrade switches to them. Waiting for 1080p here was the
        // difference between a 4 s and a 12 s first frame.
        earlyGrace: const Duration(seconds: 3),
        minCandidates: 3,
        requireHeight: 720,
        // Instant top-source start (main open only): the first top-10
        // provider with a ≥720p/adaptive row completes the scrape at once;
        // everyone else keeps fetching and lands via onLate below.
        instantSourceIds: instantIds,
        onInstant: instantTopSource ? () => _lastScrapeWasInstant = true : null,
        onSource: (id, found) {
          if (!mounted) return;
          setState(() => _sourcesAnswered++);
        },
        // movy answers at ~13 s and its 4K rows are the whole reason it is
        // first in the source order. Those rows land after the first play, so
        // append them to the live list instead of losing them to the early
        // return — this is what made The Matrix look like it had no movy.
        onLate: (all) {
          if (!mounted || all.isEmpty) return;
          final late = registry.rank(all, options: options, exclude: exclude);
          if (late.isEmpty) return;
          final known = _candidates.map((c) => c.stream.url).toSet();
          final fresh = [
            for (final c in late)
              if (known.add(c.stream.url)) c,
          ];
          if (fresh.isEmpty) return;
          setState(() {
            _candidates = _demoteBadProviders([..._candidates, ...fresh]);
            final ci = _currentUrl == null
                ? -1
                : _candidates.indexWhere((c) => c.stream.url == _currentUrl);
            if (ci >= 0) _currentCandidateIndex = ci;
            for (final s in all) {
              final pool = _scrapedPool[s.provider] ??= [];
              if (!pool.any((e) => e.url == s.url)) pool.add(s);
            }
            _resolvedPoolCache[_resolveKey] = {
              for (final e in _scrapedPool.entries)
                e.key: List<ScrapedSource>.of(e.value),
            };
          });
          log(
            'direct player: ${fresh.length} late source(s) appended '
            '(${fresh.map((c) => c.stream.title.split(' [').last).take(3).join(', ')})',
          );
          // Late arrivals: switch (within the first 20 s) to a fresh row that
          // either outranks the current one in fetch order (Cinejoy/Movy/
          // Mapple arriving after a 111477 row started playback) or is a 2160p
          // upgrade. Fetch-order switches only ever move earlier in the
          // embed priority list, so this cannot thrash back and forth.
          if (!_embedPlaying && _playbackSeconds < 20 && _candidates.isNotEmpty) {
            final curIdx = _currentCandidateIndex.clamp(
              0,
              _candidates.length - 1,
            );
            final currentCand = _candidates[curIdx];
            final currentH = currentCand.info.height ?? 0;
            final best = _fetchOrdered(fresh, pinCurrent: false).first;
            final fetchBetter = _compareFetch(best, currentCand) < 0;
            final qualityUpgrade =
                (best.info.height ?? 0) >= 2160 &&
                (best.info.height ?? 0) > currentH;
            if (fetchBetter || qualityUpgrade) {
              log(
                'direct player: switching to late '
                '${best.info.height ?? '?'}p '
                '(${best.stream.title.split(' [').last}) '
                '${fetchBetter ? '[fetch order]' : '[2160p upgrade]'}',
              );
              Future<void>.delayed(const Duration(milliseconds: 400), () {
                if (!mounted) return;
                final idx = _candidates.indexOf(best);
                if (idx >= 0) _currentCandidateIndex = idx;
                unawaited(
                  _play(best, startAt: Duration(seconds: _playbackSeconds)),
                );
              });
            }
          }
        },
      );
      final extra = registry.rank(scraped, options: options, exclude: exclude);
      _registryCache = extra;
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
        for (final e in pool.entries) {
          final provider = e.key;
          e.value.sort((a, b) {
            // English streams first, then quality. Language tags are checked
            // on provider + title + url, same as ranked output.
            final aEng = ScraperRegistry.englishRankOf(
              '$provider ${a.title}',
              a.url,
            );
            final bEng = ScraperRegistry.englishRankOf(
              '$provider ${b.title}',
              b.url,
            );
            if (aEng != bEng) return aEng.compareTo(bEng);
            return (ReleaseParser.parse(b.title).height ?? 0).compareTo(
              ReleaseParser.parse(a.title).height ?? 0,
            );
          });
        }
        _scrapedPool = pool;
        _resolvedPoolCache[_resolveKey] = {
          for (final e in pool.entries) e.key: List<ScrapedSource>.of(e.value),
        };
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

  /// Last resolved candidate list per title, so re-opening the same film (or
  /// bouncing back after a wrong stream) does not repeat the whole search.
  /// The resolver alone costs 10-13 s and it answers with the same list.
  static final Map<String, ({DateTime at, List<RankedCandidate> list})>
  _resolvedCache = {};

  /// Pool snapshot alongside [_resolvedCache]. Without it a cache hit left
  /// `_scrapedPool` empty on the new screen instance, so the Sources tab had
  /// no per-server rows to select on replay — only the ranked fallback.
  static final Map<String, Map<String, List<ScrapedSource>>>
  _resolvedPoolCache = {};
  static const Duration _resolvedCacheTtl = Duration(minutes: 10);

  String get _resolveKey =>
      '${widget.itemType}:${widget.itemId}:$_dynSeason:$_dynEpisode';

  /// Restore `_scrapedPool`/`_scrapedByProvider` from the pool snapshot taken
  /// alongside the cached candidate list (no-op when nothing was cached).
  void _restorePoolFromCache() {
    final pool = _resolvedPoolCache[_resolveKey];
    if (pool == null || pool.isEmpty || !mounted) return;
    _scrapedPool = {
      for (final e in pool.entries) e.key: List<ScrapedSource>.of(e.value),
    };
    setState(() {
      _scrapedByProvider = {
        for (final e in _scrapedPool.entries)
          if (e.value.isNotEmpty) e.key: e.value.first,
      };
    });
  }

  /// Drop every cache layer for this title so the next resolve really runs.
  void _clearResolveCaches() {
    _resolvedCache.remove(_resolveKey);
    _resolvedPoolCache.remove(_resolveKey);
    _registryCache = null;
    _scrapedPool = {};
    _scrapedByProvider = {};
  }

  /// Re-run the full search (resolver + scrapers) and merge the fresh list
  /// behind the stream that is currently playing, so playback never stops.
  /// Used by the Sources-tab "Refresh sources" action in both pickers.
  Future<void> _refreshSources() async {
    final settings = ref.read(playbackSettingsProvider);
    final current =
        (_currentCandidateIndex >= 0 &&
            _currentCandidateIndex < _candidates.length)
        ? _candidates[_currentCandidateIndex]
        : null;
    _clearResolveCaches();
    final fresh = await _resolve(settings, forceRefresh: true);
    if (!mounted || fresh.isEmpty) return;
    final merged = <RankedCandidate>[];
    final seen = <String>{};
    if (current != null && seen.add(current.stream.url)) merged.add(current);
    for (final c in fresh) {
      if (seen.add(c.stream.url)) merged.add(c);
    }
    setState(() {
      _candidates = _demoteBadProviders(merged);
      _currentCandidateIndex = current != null
          ? 0
          : _currentCandidateIndex.clamp(0, merged.length - 1);
    });
    log('direct player: sources refreshed (${fresh.length} fresh)');
  }

  Future<List<RankedCandidate>> _resolve(
    PlaybackSettings settings, {
    bool forceRefresh = false,
  }) async {
    final hit = forceRefresh ? null : _resolvedCache[_resolveKey];
    if (hit != null &&
        DateTime.now().difference(hit.at) < _resolvedCacheTtl &&
        hit.list.isNotEmpty) {
      log(
        'direct player: ${hit.list.length} candidate(s) from the '
        '10-minute cache (no search)',
      );
      _restorePoolFromCache();
      return hit.list;
    }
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
      ranked = [
        for (final c in await gate.resolveRanked(
          effective,
          path,
          rankOptions: options,
        ))
          c.withScraperId(c.scraperId.isEmpty ? '111477' : c.scraperId),
      ];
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
    // sources, which is the whole point of having them. If the first pass in
    // `_loadAndAutoPlay` already scraped this title, reuse it — running all 35
    // scrapers twice doubled the wait before the first frame.
    final cached = forceRefresh ? null : _registryCache;
    final extra = cached != null
        ? [
            for (final c in cached)
              if (!ranked.any((r) => r.stream.url == c.stream.url)) c,
          ]
        : await _scrapedCandidates(
            exclude: ranked.map((c) => c.stream.url).toSet(),
            options: options ?? const RankOptions(),
            forceRefresh: forceRefresh,
          );
    if (extra.isNotEmpty) {
      if (mounted && _error != null) setState(() => _error = null);
      log('direct player: ${ranked.length} resolver + ${extra.length} scraped');
      final merged = [...ranked, ...extra];
      _resolvedCache[_resolveKey] = (at: DateTime.now(), list: merged);
      return merged;
    }
    if (ranked.isNotEmpty) {
      _resolvedCache[_resolveKey] = (at: DateTime.now(), list: ranked);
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
    bool keepResumeRetry = false,
  }) async {
    // A fresh candidate gets its own retry budget; the ExoPlayer retry re-enters
    // here for the *same* candidate and must not clear its own flag.
    if (!keepResumeRetry) _resumeMedia3Tried = false;
    // The engine decision must land before the first open. A Resume tap that
    // arrives while `_chooseLocalEngine` is still probing used to open on the
    // surface that was about to be swapped away — `_swapSurface` then disposed
    // it and the playback died with no error.
    await _awaitEngineReady();
    if (!mounted) return;
    // A different title/episode is a new decision: the frame probe must be
    // allowed to upgrade this one even if the previous file already tried.
    if (candidate.stream.url != _currentUrl) _hdrUpgradeTried = false;
    _triedUrls.add(candidate.stream.url);
    // The label under the title follows the stream that is actually playing.
    // It used to be set only when a server was picked by hand, so the Auto path
    // sat on the launch default ("Boise") through every fallback.
    final providerTag = _providerFromTitle(candidate.stream.title);
    setState(() {
      _error = null;
      _currentUrl = candidate.stream.url;
      _loading = true;
      if (providerTag != null && providerTag != _activeAutoServer) {
        _activeAutoServer = providerTag;
      }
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
    // A new media has no embedded track id from the previous one. Subtitle
    // style (delay/size/bg) is NOT reset: it is the viewer's persisted
    // preference, applied after open below.
    _selectedEmbeddedSubtitleId = null;
    _mediaOpened = false;
    // Only an explicit "Start over" may make a low position legitimate. Inferring
    // it from `startAt == 0` was wrong: an instant Resume that arrives with no
    // known position also passes zero, and that is what let 521 ms overwrite 5m.
    _userStartedOver = startedOver || (widget.startOver && startAt == null);
    var openUrl = candidate.stream.url;
    var openHeaders = candidate.headers;
    if (Platform.isIOS) {
      final lower = openUrl.toLowerCase();
      final mime = (candidate.stream.mimeType ?? '').toLowerCase();
      final isRemoteHttp =
          (lower.startsWith('http://') || lower.startsWith('https://')) &&
          !lower.contains('127.0.0.1') &&
          !lower.contains('localhost');
      final isHls =
          mime.contains('mpegurl') ||
          lower.contains('.m3u8') ||
          lower.contains('.txt') ||
          lower.contains('/hls');
      if (isRemoteHttp && isHls) {
        try {
          openUrl = await StreamProxyServer.instance.getProxiedUrl(
            openUrl,
            headers: candidate.headers,
            forceHls: true,
          );
          openHeaders = const {};
          log('ios hls proxy: routed via local StreamProxyServer');
        } catch (e) {
          log('ios hls proxy failed, falling back to raw url: $e');
        }
      }
    }
    await _surface.open(
      openUrl,
      headers: openHeaders,
      mimeType: candidate.stream.mimeType,
      startAt: resume,
      // The timeline [resume] is expressed in: the surface fraction-scales
      // it into this source's timeline, or refuses a source that cannot
      // contain it (instead of seeking into a shorter stream's ending).
      storedDurationMs: _userStartedOver ? 0 : _historyDurationMs,
      subtitles: [
        for (final path in _localSubtitleFiles)
          ExternalSubtitleFile(
            path: path,
            label: path.split(RegExp(r'[\\/]')).last,
          ),
      ],
    );
    _mediaOpened = true;
    _applySubtitleStyle(save: false);
    _mergeStreamSubtitles(candidate);
    // Embed parity: nothing chosen yet → auto-pick the saved/preferred
    // language (selection only here; the block below applies it).
    if (_selectedSubtitle == null && _selectedEmbeddedSubtitleId == null) {
      _autoPickSubtitle(applyNow: false);
    }
    // Side-load the chosen subtitle now that the media is open. Doing it any
    // earlier is a no-op for mpv (the command has no file to attach to), which
    // is why a downloaded English .srt never showed while subtitles picked
    // from the sheet afterwards did.
    _subtitleApplied =
        _surface is Media3Surface && _overlaySubtitleCues.isNotEmpty;
    final autoSub = _selectedSubtitle;
    if (autoSub != null &&
        autoSub.url.isNotEmpty &&
        (_surface is! Media3Surface || _overlaySubtitleCues.isEmpty)) {
      await _applyExternalSubtitle(autoSub);
      log('direct player: subtitle applied after open (${autoSub.language})');
    }
    // First-frame watchdog for every engine, not just ExoPlayer. A stream that
    // accepts the connection and then sends nothing (torrentio's relays do
    // this) kept the player on a black screen for minutes: mpv reports no
    // error, so nothing advanced. 15 s is generous for a real stream and a
    // fraction of what the user was waiting.
    _videoWatchdog?.cancel();
    const watchdogSeconds = 12;
    _videoWatchdog = Timer(const Duration(seconds: watchdogSeconds), () {
      if (!mounted || _snap.hasVideo || _candidateProducedVideo) return;
      log(
        'direct player: no first frame after ${watchdogSeconds}s — moving on',
      );
      final isLocal =
          _initialLocalPath != null ||
          widget.localFilePath != null ||
          (_currentUrl != null && !_currentUrl!.startsWith('http'));
      if (isLocal &&
          _surface is Media3Surface &&
          !_isTv &&
          !_mpvFallbackTried) {
        unawaited(_fallbackToSoftware('no picture after ${watchdogSeconds}s'));
        return;
      }
      // A provider whose relay never sends a byte is demoted for the rest of
      // the session, so the next title does not start on it again.
      final tag = _providerFromTitle(
        _candidates[_currentCandidateIndex].stream.title,
      );
      if (tag != null) {
        _providerStrikes[tag] = (_providerStrikes[tag] ?? 0) + 1;
      }
      unawaited(
        _advanceCandidateOrEmbed(
          'no first frame after ${watchdogSeconds}s',
          _snap,
        ),
      );
    });

    // A master playlist carries the renditions; a media playlist does not, so
    // this is cheap for the common case and only lights up the selector when
    // there is a real choice (VyseTV-style quality menu).
    if (candidate.stream.url.startsWith('http')) {
      unawaited(_loadHlsVariants(candidate.stream.url, candidate.headers));
    }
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
        storedMs: _storedProgressFloorMs,
        storedDurationMs: _historyDurationMs,
        expectedDurationMs: _expectedMsForResume,
        elapsedSinceOpenMs: _openedAt == null
            ? 0
            : DateTime.now().difference(_openedAt!).inMilliseconds,
        allowReset: _resetAllowed,
      );
      if (guarded == null) return;
      unawaited(_persist(_snap.position, _snap.duration));
    });
  }

  void _flushProgress({bool useCachedRefs = false}) {
    final guarded = progressToPersist(
      positionMs: _snap.position.inMilliseconds,
      durationMs: _snap.duration.inMilliseconds,
      expectedStartMs: _startAtMs,
      storedMs: _storedProgressFloorMs,
      storedDurationMs: _historyDurationMs,
      expectedDurationMs: _expectedMsForResume,
      elapsedSinceOpenMs: _openedAt == null
          ? 0
          : DateTime.now().difference(_openedAt!).inMilliseconds,
      allowReset: _resetAllowed,
    );
    if (guarded == null) return;
    unawaited(
      _persist(_snap.position, _snap.duration, useCachedRefs: useCachedRefs),
    );
  }

  Future<void> _persist(
    Duration position,
    Duration duration, {
    bool useCachedRefs = false,
  }) async {
    final repo = useCachedRefs ? _repo : ref.read(movieRepoProvider);
    final profileId = useCachedRefs ? _profileId : ref.read(profileIdProvider);
    final ownerId = useCachedRefs ? _ownerId : ref.read(ownerIdProvider);
    // Duration lock: adopt the reported duration only when it agrees with
    // the TMDB runtime (movies) or with the stored one (same cut). The old
    // monotonic max() let one bogus huge duration inflate the row forever
    // and could never shrink back; a 0/short reading (still opening,
    // advert, wrong stream) must not shrink it either.
    final effectiveDurationMs = trustedDurationMs(
      reportedMs: duration.inMilliseconds,
      storedMs: _historyDurationMs,
      expectedMs: _expectedMsForResume,
    );
    // Never persist a position past the stored duration — the CW fraction
    // and the next resume both key off this pair.
    final persistPosMs = position.inMilliseconds > effectiveDurationMs
        ? effectiveDurationMs
        : position.inMilliseconds;
    // Backstop for callers that bypass progressToPersist (completion):
    // progress may never move below the stored floor unless the resume
    // behaviour is "Always Start Over". A completion at/near the end is
    // always at or above the floor, so this only refuses resets.
    if (!_resetAllowed &&
        _storedProgressFloorMs > 0 &&
        persistPosMs <
            _storedProgressFloorMs - kResumeTolerance.inMilliseconds) {
      log(
        'direct player: progress write refused — ${persistPosMs}ms is below '
        'the stored floor ${_storedProgressFloorMs}ms and reset is not allowed',
      );
      return;
    }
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
        episodeTitle: Value(_episodeTitle),
        updatedAt: DateTime.now().millisecondsSinceEpoch,
        progressMs: Value(persistPosMs),
        durationMs: Value(effectiveDurationMs),
      ),
    );
    // Keep the guard/prompt floor in step with what is actually on disk —
    // it used to stay frozen at the open-time value all session.
    _historyProgressMs = persistPosMs;
    _historyDurationMs = effectiveDurationMs;
    log(
      'direct player: progress persisted '
      '${persistPosMs}ms/${effectiveDurationMs}ms '
      '(reported ${duration.inMilliseconds}ms)',
    );
    if (!useCachedRefs) {
      await _maybeAutoAdvance(
        Duration(milliseconds: persistPosMs),
        Duration(milliseconds: effectiveDurationMs),
      );
    }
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
    unawaited(_advanceCandidateOrEmbed('wrong stream', s));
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
    unawaited(
      _advanceCandidateOrEmbed(s.error ?? 'stream stalled after an error', s),
    );
    return true;
  }

  /// Moves to the next playable candidate, carrying the playhead; falls back to
  /// the embed player when there is nothing left.
  Future<void> _advanceCandidateOrEmbed(String reason, PlayerSnapshot s) async {
    // Inside the resume settle window, a playhead far below the requested
    // offset means the seek never landed — carrying `s.position` (~6 s)
    // into the next candidate would silently replace the resume target
    // with the early position (and `_play` then overwrites `_startAtMs`).
    final settling =
        _openedAt != null &&
        DateTime.now().difference(_openedAt!) < kResumeSettleWindow;
    final resumeAt =
        (_startAtMs > 0 &&
            settling &&
            s.position.inMilliseconds <
                _startAtMs - kResumeTolerance.inMilliseconds)
        ? Duration(milliseconds: _startAtMs)
        : (s.position > const Duration(seconds: 1)
              ? s.position
              : (_lastGoodPositionMs > 5000
                    ? Duration(milliseconds: _lastGoodPositionMs)
                    : (_startAtMs > 0
                          ? Duration(milliseconds: _startAtMs)
                          : null)));

    // Single-source re-sign: if a relay stream failed mid-playback (expired
    // token after a pause), ask embed-server for a fresh link for just that
    // source (~1-2s) and resume at _lastGoodPositionMs instead of abandoning it.
    final curUrl = _currentUrl;
    if (curUrl != null &&
        curUrl.contains('/relay/') &&
        _candidateProducedVideo &&
        _lastGoodPositionMs > 5000 &&
        !_resignedUrls.contains(curUrl) &&
        _candidates.isNotEmpty) {
      _resignedUrls.add(curUrl);
      final cur =
          _candidates[_currentCandidateIndex.clamp(0, _candidates.length - 1)];
      if (cur.scraperId.isNotEmpty && cur.scraperId != 'embed') {
        log('direct player: re-signing expired relay source ${cur.scraperId}');
        try {
          final fresh = await EmbedResolveScraper().resignSource(
            ScrapeRequest(
              tmdbId: widget.itemId,
              type: widget.itemType,
              season: _dynSeason,
              episode: _dynEpisode,
            ),
            cur.scraperId,
          );
          if (!mounted) return;
          if (fresh != null && fresh.url != curUrl) {
            final settings = ref.read(playbackSettingsProvider);
            final ranked = ref.read(scraperRegistryProvider).rank(
              [fresh],
              options: RankOptions(
                maxSizeGb: settings.maxSizeGb,
                maxHeight: settings.maxHeight,
              ),
            );
            if (ranked.isNotEmpty) {
              final nextIdx = _candidates.length;
              setState(
                () => _candidates = _demoteBadProviders([
                  ..._candidates,
                  ...ranked,
                ]),
              );
              _currentCandidateIndex = nextIdx;
              await _play(
                ranked.first,
                startAt: Duration(milliseconds: _lastGoodPositionMs),
              );
              return;
            }
          }
        } catch (e) {
          log('direct player: single-source resign failed: $e');
        }
      }
    }

    // A pinned stream (VidZee gate, torrent) is one row in a list that the
    // registry is still filling in the background. Embedding while that pass
    // is in flight is how The Matrix "always went to the embed": the pinned
    // URL died after 5 s and 29 alternatives landed 7 s later, behind the
    // WebView.
    final pending = _fallbacksTask;
    if (pending != null) {
      _fallbacksTask = null;
      log(
        'direct player: stream died — waiting for the registry pass that is '
        'already running before the embed',
      );
      await pending;
      if (!mounted) return;
    }

    RankedCandidate? pickNextCandidate() {
      for (final c in _candidates) {
        if (c.isRejected) continue;
        if (_rejectedUrls.contains(c.stream.url)) continue;
        if (_triedUrls.contains(c.stream.url)) continue;
        return c;
      }
      return null;
    }

    var next = pickNextCandidate();
    if (next == null && _embedPlaying && !_embedSseDone) {
      final sseWait = Stopwatch()..start();
      while (mounted &&
          next == null &&
          !_embedSseDone &&
          sseWait.elapsed < const Duration(seconds: 6)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        next = pickNextCandidate();
      }
      if (!mounted) return;
    }
    if (next != null) {
      _currentCandidateIndex = _candidates.indexOf(next);
      // Carry the playhead across the swap. Without this the fallback starts
      // the next candidate at 0, which is what made a resumed title restart
      // from the beginning after the first stream dropped.
      log(
        'direct player fallback to candidate #$_currentCandidateIndex'
        '${resumeAt != null ? ' at ${resumeAt.inMilliseconds}ms' : ''}',
      );
      await _play(next, startAt: resumeAt);
      return;
    }

    // Backup: if embed-server candidates were exhausted and local phone
    // scrapers haven't run yet, run them now before falling back to WebView.
    if (!_localBackupTriggered) {
      _localBackupTriggered = true;
      _embedPlaying = false;
      log(
        'direct player: embed sources exhausted ($reason) — running local '
        'scraper backup',
      );
      final settings = ref.read(playbackSettingsProvider);
      final local = await _scrapedCandidates(
        exclude: _triedUrls,
        options: RankOptions(
          maxSizeGb: settings.maxSizeGb,
          maxHeight: settings.maxHeight,
        ),
        instantTopSource: false,
      );
      if (!mounted) return;
      final localPlayable = local.where((c) => !c.isRejected).toList();
      if (localPlayable.isNotEmpty) {
        final first = _candidates.length;
        setState(
          () => _candidates = _demoteBadProviders([
            ..._candidates,
            ...localPlayable,
          ]),
        );
        _currentCandidateIndex = first;
        await _play(_candidates[first], startAt: resumeAt);
        return;
      }
    }

    // The embed is the last resort for every source, not just Auto. Ask the
    // registry once more with a longer budget and a bigger per-source cap
    // before giving up — the first pass cuts every scraper off at 12 s and
    // keeps three rows per provider.
    if (!_deepResolveTried) {
      _deepResolveTried = true;
      log(
        'direct player: listed sources exhausted ($reason) — sweeping the '
        'registry before the embed',
      );
      final fresh = await _deepResolveFresh();
      if (!mounted) return;
      if (fresh.isNotEmpty) {
        final first = _candidates.length;
        setState(
          () => _candidates = _demoteBadProviders([..._candidates, ...fresh]),
        );
        _currentCandidateIndex = first;
        log(
          'direct player: registry sweep added ${fresh.length} source(s) — '
          'trying candidate #$first',
        );
        await _play(_candidates[first], startAt: resumeAt);
        return;
      }
      log(
        'direct player: registry sweep found nothing new — every direct '
        'source is dead, falling back to the embed',
      );
    }
    _fallbackToEmbed('All direct streams failed: $reason');
  }

  /// True when the user left the source on Auto (the registry decides).
  bool get _isAutoSource =>
      ref.read(playbackSettingsProvider).preferredSource == 'Auto';

  /// Last-resort sweep: every registered scraper with a 30 s budget and up to
  /// eight rows each, plus the resolver, minus everything already tried.
  Future<List<RankedCandidate>> _deepResolveFresh() async {
    final settings = ref.read(playbackSettingsProvider);
    final options = RankOptions(
      maxSizeGb: settings.maxSizeGb,
      maxHeight: settings.maxHeight,
    );
    final tried = <String>{
      ..._rejectedUrls,
      ..._candidates.map((c) => c.stream.url),
    };
    final out = <RankedCandidate>[];
    try {
      final registry = ref.read(scraperRegistryProvider);
      final scraped = await registry.scrapeAll(
        ScrapeRequest(
          tmdbId: widget.itemId,
          type: widget.itemType,
          season: _dynSeason,
          episode: _dynEpisode,
          imdbId: await ref
              .read(tmdbApiProvider)
              .getImdbId(widget.itemType, widget.itemId),
        ),
        timeout: const Duration(seconds: 30),
        perSourceCap: 8,
      );
      out.addAll(registry.rank(scraped, options: options, exclude: tried));
    } catch (e) {
      log('direct player: registry sweep failed: $e');
    }
    try {
      final resolved = await _resolve(settings);
      for (final c in resolved) {
        if (tried.contains(c.stream.url)) continue;
        if (out.any((o) => o.stream.url == c.stream.url)) continue;
        out.add(c);
      }
    } catch (e) {
      log('direct player: resolver sweep failed: $e');
    }
    return out;
  }

  void _onSnapshot(PlayerSnapshot s) {
    if (!mounted) return;
    final now = DateTime.now();
    final previousCompleted = _snap.completed;
    final wasPlaying = _snap.playing;
    final prevBuffering = _snap.buffering;
    final prevHasVideo = _snap.hasVideo;
    final prevWidth = _snap.videoWidth;
    final prevHeight = _snap.videoHeight;
    final prevError = _snap.error;
    final prevHadPosition = _snap.position > Duration.zero;
    final hasLoadedVideo =
        (s.hasVideo ||
            s.duration > Duration.zero ||
            s.position > Duration.zero) &&
        !s.buffering;

    var holdPendingSeek = false;
    final pendingTarget = _pendingSeekTarget;
    final pendingAt = _pendingSeekAt;
    if (pendingTarget != null && pendingAt != null) {
      if ((s.position - pendingTarget).abs() <=
              const Duration(milliseconds: 1500) ||
          now.difference(pendingAt) >= _kPendingSeekWindow) {
        _pendingSeekTarget = null;
        _pendingSeekAt = null;
      } else {
        holdPendingSeek = true;
      }
    }

    _snap = s;
    if (holdPendingSeek && !_scrubbing && pendingTarget != null) {
      _playbackSeconds = pendingTarget.inSeconds;
      _seekValue = pendingTarget.inMilliseconds / 1000.0;
    } else {
      _playbackSeconds = s.position.inSeconds;
    }
    _durationSeconds = s.duration.inSeconds;
    if (s.position.inMilliseconds > 5000 && s.duration.inMilliseconds > 0) {
      _lastGoodPositionMs = s.position.inMilliseconds;
    }
    _syncActiveSubtitleText(s.position);

    final shouldClearLoading = _loading && hasLoadedVideo;
    final stateChanged =
        shouldClearLoading ||
        wasPlaying != s.playing ||
        prevBuffering != s.buffering ||
        prevHasVideo != s.hasVideo ||
        prevWidth != s.videoWidth ||
        prevHeight != s.videoHeight ||
        prevError != s.error ||
        prevHadPosition != (s.position > Duration.zero);
    // Rebuild throttling: snapshots arrive every ~250 ms, and rebuilding the
    // whole player tree on each one starves input during candidate churn
    // (the searching-period ANRs). State changes rebuild immediately;
    // pure position ticks rebuild at most every 200 ms while visible.
    final throttleOk =
        _lastSnapshotRebuildAt == null ||
        now.difference(_lastSnapshotRebuildAt!) >=
            const Duration(milliseconds: 200);
    final uiNeedsRebuild =
        stateChanged || ((_uiVisible || _loading) && throttleOk);

    if (uiNeedsRebuild) {
      _lastSnapshotRebuildAt = now;
      setState(() {
        if (shouldClearLoading) _loading = false;
        // Follow the decoder unless the user is mid-drag or a seek is in flight.
        if (!_scrubbing && !holdPendingSeek) {
          _seekValue = _playbackSeconds.toDouble();
        }
      });
    } else if (!_scrubbing && !holdPendingSeek) {
      _seekValue = _playbackSeconds.toDouble();
    }
    if (wasPlaying && !s.playing && !s.buffering) {
      _flushProgress();
    }
    final reallyPlaying =
        s.hasVideo ||
        (s.playing && !s.buffering && s.position > Duration.zero);
    if (reallyPlaying) {
      _candidateProducedVideo = true;
      _videoWatchdog?.cancel();
    }
    if (s.isHdr &&
        _surface is Media3Surface &&
        !(_surface as Media3Surface).hdrSurface &&
        !_hdrUpgradeTried &&
        !_hdrSurfaceBlocked &&
        ref.read(playbackSettingsProvider).localVideoEngine == 'auto') {
      _hdrUpgradeTried = true;
      unawaited(_upgradeMedia3ToHdrSurface());
    }
    if (_checkErrorStall(s)) return;
    if (_checkDurationMismatch(s)) return;
    // 111477's proxy answers 429 `id busy` with Retry-After: 60 when someone
    // else holds the release. Waiting on it burns the 12 s stall window on a
    // stream that cannot start, so treat it as a dead candidate at once.
    final busy =
        s.error != null &&
        (s.error!.contains('429') ||
            s.error!.toLowerCase().contains('too many requests') ||
            s.error!.toLowerCase().contains('concurrency limit'));
    if (busy && !_candidateProducedVideo && !_candidateFailureHandled) {
      log('direct player: candidate is rate-limited (429) — skipping it now');
      // Strike the provider, not just this URL: 111477 answers 429 per release
      // id, so every one of its rows would otherwise be tried first again on
      // the next open (its rows rank top because they are 4K remuxes).
      final tag = _providerFromTitle(
        _candidates[_currentCandidateIndex].stream.title,
      );
      if (tag != null) {
        _providerStrikes[tag] = (_providerStrikes[tag] ?? 0) + 1;
        log(
          'direct player: provider $tag struck '
          '(${_providerStrikes[tag]}) after a 429',
        );
      }
      _candidateFailureHandled = true;
      unawaited(_advanceCandidateOrEmbed('rate limited by the provider', s));
      return;
    }
    final decodeRejected =
        s.error != null &&
        (s.error!.contains('NO_EXCEEDS_CAPABILITIES') ||
            s.error!.contains('MediaCodecVideoRenderer') ||
            s.error!.contains('UnrecognizedInputFormatException') ||
            s.error!.contains('dolby-vision'));
    if (decodeRejected && _surface is Media3Surface && !_mpvFallbackTried) {
      unawaited(_fallbackToSoftware('ExoPlayer error: ${s.error}'));
      return;
    }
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
        unawaited(_advanceCandidateOrEmbed(s.error!, s));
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
    unawaited(_embedSseSub?.cancel());
    _embedSseSub = null;
    _embedUnverifiedTimer?.cancel();
    _embedUnverifiedTimer = null;
    _firstEmbedStream = null;
    _embedPlaying = false;
    _embedSseDone = false;
    _localBackupTriggered = false;
    _lastGoodPositionMs = 0;
    _resignedUrls.clear();
    _verifiedEmbedUrls.clear();
    final sd = await _seasonDetails(season);
    setState(() {
      _dynSeason = season;
      _dynEpisode = episode;
      _episodeTitle = _titleOf(sd, episode);
      _startAtMs = 0;
      _candidates = const [];
      _scrapedPool = {};
      _scrapedByProvider = {};
      _overlaySubtitleCues = const [];
      _selectedSubtitle = null;
      _availableSubtitles = const [];
      _subsLoadedOnce = false;
      _subsRetryCount = 0;
      // A different episode is a different progress context: its strict
      // floor starts at 0 (the upsert below writes the new episode's row).
      _historyProgressMs = 0;
      _historyDurationMs = 0;
      _storedProgressFloorMs = 0;
    });
    _syncActiveSubtitleText();
    _refreshSubtitleOptions();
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

    _startEmbedSse();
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

  /// Loads the subtitle catalogue for the current title/episode, mirroring
  /// the embed player: embed-server catalogue first (pending merges stream
  /// in via onUpdate), auto-pick the saved/preferred language on arrival,
  /// and background-retry an empty result a few times (empty is usually a
  /// transient upstream blip, not "this title has no subtitles").
  Future<void> _loadSubtitles({bool force = false}) async {
    final generation = ++_subsGeneration;
    _subsRetryTimer?.cancel();
    if (force) _subsRetryCount = 0;
    final season = _dynSeason;
    final episode = _dynEpisode;
    if (!mounted) return;
    setState(() {
      _subsLoading = true;
      _subsFailed = false;
    });
    _refreshSubtitleOptions();
    try {
      final settings = ref.read(playbackSettingsProvider);
      final preferred = (_subPrefs.lang != null && _subPrefs.lang!.isNotEmpty)
          ? _subPrefs.lang!
          : settings.subtitleLang;
      final subs = await SubtitleService().fetchSubtitles(
        imdbId: _imdbId ?? '',
        tmdbId: '${widget.itemId}',
        type: widget.itemType,
        season: season,
        episode: episode,
        preferredLanguage: preferred,
        onUpdate: (more) {
          if (!mounted || generation != _subsGeneration) return;
          _adoptSubtitleList(more);
        },
      );
      if (!mounted || generation != _subsGeneration) return;
      setState(() => _subsLoading = false);
      if (subs.isNotEmpty) {
        _subsLoadedOnce = true;
        _subsRetryCount = 0;
        _adoptSubtitleList(subs);
      } else {
        setState(() => _subsFailed = true);
        _refreshSubtitleOptions();
        if (_subsRetryCount < 3) {
          _subsRetryCount++;
          _subsRetryTimer = Timer(const Duration(seconds: 15), () {
            if (mounted && generation == _subsGeneration) {
              unawaited(_loadSubtitles());
            }
          });
        }
      }
    } catch (_) {
      if (!mounted || generation != _subsGeneration) return;
      setState(() {
        _subsLoading = false;
        _subsFailed = true;
      });
      _refreshSubtitleOptions();
    }
  }

  /// Adopts a freshly arrived catalogue list, keeping any stream-attached
  /// rows (they are not part of the catalogue), then auto-picks.
  void _adoptSubtitleList(List<SubtitleItem> subs) {
    final srcRows = [
      for (final t in _availableSubtitles)
        if (t.id.startsWith('src:') && !subs.any((e) => e.url == t.url)) t,
    ];
    setState(() => _availableSubtitles = [...subs, ...srcRows]);
    _refreshSubtitleOptions();
    _autoPickSubtitle();
  }

  /// Embed-style auto-pick: first track in the saved (or settings-preferred)
  /// language. With [applyNow] false it only records the selection (used
  /// right after open, where _play's own apply block runs next).
  void _autoPickSubtitle({bool applyNow = true}) {
    if (_selectedSubtitle != null || _selectedEmbeddedSubtitleId != null) {
      return;
    }
    if (_availableSubtitles.isEmpty) return;
    final settings = ref.read(playbackSettingsProvider);
    final match = pickAutoSubtitle(
      _availableSubtitles,
      savedLang: _subPrefs.lang,
      preferredLang: settings.subtitleLang,
    );
    if (match == null) return;
    log('direct player: auto-picked subtitle ${match.language} (${match.id})');
    if (applyNow && _mediaOpened) {
      unawaited(_applyExternalSubtitle(match));
    } else {
      setState(() => _selectedSubtitle = match);
    }
    _refreshSubtitleOptions();
  }

  /// Merges subtitle files attached to the playing stream into the picker
  /// list (embed parity). Rows survive later catalogue refreshes.
  void _mergeStreamSubtitles(RankedCandidate candidate) {
    final attached = candidate.stream.subtitles;
    if (attached.isEmpty) return;
    final sourceTag = candidate.scraperId.isNotEmpty
        ? candidate.scraperId
        : 'stream';
    final fresh = <SubtitleItem>[];
    for (final sub in attached) {
      if (sub.url.isEmpty) continue;
      if (_availableSubtitles.any((e) => e.url == sub.url)) continue;
      if (fresh.any((e) => e.url == sub.url)) continue;
      fresh.add(
        SubtitleItem(
          id: 'src:$sourceTag:${sub.url}',
          lang: sub.lang,
          language: SubtitleItem.normalizeLang(sub.lang),
          url: sub.url,
          provider: 'Stream',
          source: 'Stream',
        ),
      );
    }
    if (fresh.isEmpty) return;
    setState(() => _availableSubtitles = [..._availableSubtitles, ...fresh]);
    _refreshSubtitleOptions();
    log('direct player: merged ${fresh.length} stream-attached subtitle(s)');
  }

  /// Applies the persisted subtitle style (delay/size) to the surface and
  /// re-syncs the overlay text. Background only affects the overlay widget.
  void _applySubtitleStyle({bool save = true}) {
    _subtitleDelay = Duration(milliseconds: _subPrefs.delayMs);
    unawaited(_surface.setSubtitleDelay(_subtitleDelay));
    unawaited(_surface.setSubtitleScale(_subPrefs.size));
    _syncActiveSubtitleText();
    if (save) unawaited(_subPrefs.save());
  }

  /// Rebuilds the live dialog options/status from current state: embedded
  /// tracks first, then catalogue groups (English first, release labels,
  /// provider notes) — the embed panel's shape.
  void _refreshSubtitleOptions() {
    final options = <TrackOption>[
      for (final t in _surface.subtitleTracks)
        TrackOption(
          id: 'embedded:${t.id}',
          label: t.label.isNotEmpty ? t.label : 'Embedded',
          note: 'Embedded',
        ),
    ];
    for (final group in groupSubtitlesForPicker(_availableSubtitles)) {
      for (var i = 0; i < group.items.length; i++) {
        final item = group.items[i];
        options.add(
          TrackOption(
            id: item.id,
            label: group.names[i],
            note: item.provider.isNotEmpty ? item.provider : item.source,
            section: group.language,
          ),
        );
      }
    }
    _subOptionsNotifier.value = options;
    _subStatusNotifier.value = _availableSubtitles.isEmpty
        ? (_subsLoading
              ? 'loading'
              : _subsFailed
              ? 'failed'
              : (_subsLoadedOnce ? 'empty' : 'loading'))
        : '';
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
            stream: ResolverStream(
              title: s.label,
              url: s.url,
              subtitles: [
                for (final sub in s.subtitles) (lang: sub.lang, url: sub.url),
              ],
            ),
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

  /// The torrent row's label, shared by the popup entry and the server sheet.
  String _torrentMenuLabel() {
    final release = widget.torrentRelease;
    return widget.torrentHash == null
        ? 'Torrent · choose…'
        : 'Torrent · ${release?.qualityLabel ?? 'playing'}'
              '${release == null ? '' : ' · ${release.provider}'}';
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
    // Loop so "Refresh sources" re-searches and reopens the sheet on the
    // fresh pool instead of dropping the user back into playback.
    while (mounted) {
      if (!mounted) return;
      final picked = await showServerPickerSheet(
        context,
        pool: _scrapedPool,
        liveUrls: {
          ..._verifiedEmbedUrls,
          for (final s in _scrapedByProvider.values)
            if (!s.url.contains('/relay/')) s.url,
        },
        currentUrl: _currentUrl,
        probe: ref.read(sourceProbeProvider),
        cityServers: [
          for (final s in PlayTorrioStreamService.availableServers)
            CityServerRow(
              name: s,
              available: _serverAvailability[s] ?? true,
              hint: _serverHints[s],
              isCurrent: _activeAutoServer.toLowerCase() == s.toLowerCase(),
            ),
        ],
        webSources: [
          for (final s in _webSources)
            WebSourceRow(name: s.name, label: s.label),
        ],
        torrentReady: ref.read(playbackSettingsProvider).torrentReady,
        torrentLabel: _torrentMenuLabel(),
        listenable: _serverListVersion,
        poolProvider: () => _scrapedPool,
        verifiedUrlsProvider: () => {
          ..._verifiedEmbedUrls,
          for (final s in _scrapedByProvider.values)
            if (!s.url.contains('/relay/')) s.url,
        },
        isDoneProvider: () => _embedSseDone,
      );
      if (picked == null || !mounted) return;
      switch (picked) {
        case RefreshPick():
          if (!ref.read(sourceSettingsProvider).disabled.contains('embed')) {
            setState(() {
              _scrapedPool = {};
              _scrapedByProvider = {};
              _verifiedEmbedUrls.clear();
            });
            _startEmbedSse();
          } else {
            await _refreshSources();
          }
          continue;
        case ScrapedPick(:final source):
          await _playScrapedSource(source);
        case CityPick(:final server):
          await _switchAutoServer(server);
        case WebPick(:final sourceName):
          await _switchAutoServer('web:$sourceName');
        case TorrentPick():
          await _switchAutoServer(_kTorrentMenuItem);
      }
      return;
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
        mimeType: src.mimeType,
        subtitles: src.subtitles,
      ),
      info: info,
      score: info.height ?? 720,
      headers: src.headers,
      scraperId: src.scraperId,
    );
    setState(() {
      _activeAutoServer = src.provider;
      _loading = true;
    });
    await _play(candidate, startAt: _preservedSwitchPosition());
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
        _refreshSubtitleOptions();
        // Same auto-pick rule as catalogue tracks (saved language wins;
        // '' = the viewer turned subtitles off, so select nothing).
        final match = pickAutoSubtitle(
          items,
          savedLang: _subPrefs.lang,
          preferredLang: settings.subtitleLang,
        );
        if (match != null) {
          setState(() => _selectedSubtitle = match);
          // NOT applied here: this runs before `_play`, and mpv's `sub-add` has
          // no media to attach to yet — it failed silently and the auto-selected
          // local subtitle never appeared. `_play` applies `_selectedSubtitle`
          // right after `open`.
          log(
            'direct player: auto-selected local subtitle ${match.language} (${match.url})',
          );
        }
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

    _refreshSubtitleOptions();
    final result = await PlayerAudioSubtitlesDialog.show(
      context,
      audioOptions: audioTracks,
      initialAudioId: currentAudioId,
      subtitleOptions: _subOptionsNotifier.value,
      initialSubtitleId: _selectedSubtitleForUi()?.id,
      subtitleDelayMs: _subPrefs.delayMs,
      subtitleScale: _subPrefs.size,
      subtitleBg: _subPrefs.bg,
      // Sync applies on libmpv natively and on the Media3 overlay via the
      // cue lookup offset — embed parity, shown for both engines.
      showSubtitleSync: true,
      subtitleOptionsListenable: _subOptionsNotifier,
      subtitleStatusListenable: _subStatusNotifier,
      onRetrySubtitles: () => unawaited(_loadSubtitles(force: true)),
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
      setState(() {
        _subPrefs
          ..delayMs = result.subtitleDelayMs.clamp(-10000, 10000)
          ..size = result.subtitleScale
          ..bg = result.subtitleBg;
      });
      _applySubtitleStyle();

      final subtitleId = result.subtitleId;
      if (subtitleId == null || subtitleId.isEmpty) {
        // Embed parity: an explicit Off is remembered — never auto-pick
        // again until the viewer chooses a track.
        _subPrefs.lang = '';
        unawaited(_subPrefs.save());
        setState(() {
          _selectedSubtitle = null;
          _selectedEmbeddedSubtitleId = null;
          _overlaySubtitleCues = const [];
        });
        _syncActiveSubtitleText();
        unawaited(_surface.setSubtitle(null));
      } else if (subtitleId.startsWith('embedded:')) {
        final trackId = subtitleId.substring('embedded:'.length);
        setState(() {
          _selectedSubtitle = null;
          _selectedEmbeddedSubtitleId = trackId;
          _overlaySubtitleCues = const [];
        });
        _syncActiveSubtitleText();
        unawaited(_surface.setSubtitleTrackById(trackId));
      } else {
        final match = _availableSubtitles
            .where((s) => s.id == subtitleId)
            .firstOrNull;
        if (match != null) {
          unawaited(_applyExternalSubtitle(match));
          if (_surface is! Media3Surface) {
            unawaited(_confirmSubtitleLoaded(match.language));
          }
        }
      }
    }
    _resetHideTimer();
  }

  /// A subtitle that never becomes a track is a silent failure the user blames
  /// on the film. Confirm it landed, and say so when it did not.
  /// Applies an external subtitle, inflating it first when the provider handed
  /// back a compressed file (OpenSubtitles serves `.gz`, which mpv cannot
  /// open — that is why every English entry failed while other languages
  /// worked).
  Future<void> _applyExternalSubtitle(SubtitleItem item) async {
    final running = _subtitleApplyFuture;
    if (running != null) {
      try {
        await running;
      } catch (_) {}
      // The in-flight apply won the race; if it landed this very subtitle,
      // re-applying would only replace the track and confuse the checks.
      if (_selectedSubtitle?.url == item.url && _subtitleApplied) return;
    }
    final future = _applyExternalSubtitleInner(item);
    _subtitleApplyFuture = future;
    try {
      await future;
    } finally {
      if (identical(_subtitleApplyFuture, future)) {
        _subtitleApplyFuture = null;
      }
    }
  }

  Future<void> _applyExternalSubtitleInner(SubtitleItem item) async {
    // One bad file should not mean "no subtitles": walk up to five files of
    // the same language (embed parity) before telling the viewer it failed.
    final pool = <SubtitleItem>[
      item,
      ..._availableSubtitles
          .where((s) => s.language == item.language && s.url != item.url)
          .take(4),
    ];

    // Embed parity bookkeeping: a successful load remembers its language
    // for future auto-picks; a fallback past the first file says so; total
    // failure drops the dead rows so they stop being offered.
    void noteLoaded(SubtitleItem candidate) {
      _subPrefs.lang = candidate.language;
      unawaited(_subPrefs.save());
      _refreshSubtitleOptions();
      if (candidate.url != item.url && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('That file was gone — switched to the next one'),
            duration: Duration(seconds: 3),
          ),
        );
      }
    }

    void noteAllFailed() {
      if (!mounted) return;
      final deadUrls = pool.map((e) => e.url).toSet();
      setState(() {
        _availableSubtitles = [
          for (final s in _availableSubtitles)
            if (!deadUrls.contains(s.url)) s,
        ];
        if (deadUrls.contains(_selectedSubtitle?.url)) {
          _selectedSubtitle = null;
        }
      });
      _refreshSubtitleOptions();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No working ${item.language} subtitles here — try another language',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }

    if (_surface is Media3Surface) {
      // Ensure any native embedded text track is off so overlay never doubles.
      unawaited(_surface.setSubtitle(null));
      for (final candidate in pool) {
        final raw = await loadSubtitleText(candidate.url);
        if (raw == null || raw.trim().isEmpty) continue;
        final cues = parseSubtitles(raw);
        if (cues.isEmpty) continue;
        if (!mounted) return;
        setState(() {
          _overlaySubtitleCues = cues;
          _selectedSubtitle = candidate;
          _selectedEmbeddedSubtitleId = null;
          _subtitleApplied = true;
        });
        _syncActiveSubtitleText();
        log(
          'direct player: overlay subtitle loaded ${candidate.language} '
          '(${cues.length} cues, ${candidate.id})',
        );
        noteLoaded(candidate);
        return;
      }

      noteAllFailed();
      return;
    }

    for (final candidate in pool) {
      var url = candidate.url;
      try {
        url = await localSubtitlePath(url);
      } catch (e) {
        log('direct player: subtitle cache failed: $e');
      }
      final before = _surface.subtitleTracks.length;
      setState(() {
        _selectedSubtitle = candidate;
        _selectedEmbeddedSubtitleId = null;
      });
      try {
        await _surface.setSubtitle(
          url,
          title: candidate.language,
          language: candidate.lang,
        );
        _subtitleApplied = true;
      } catch (e) {
        log('direct player: subtitle apply failed: $e');
        _subtitleApplied = false;
      }
      // A track that never appears is the failure mode this guards: mpv
      // accepts `sub-add` and then shows nothing when the file is malformed.
      for (var i = 0; i < 6; i++) {
        if (_surface.subtitleTracks.length > before) {
          log(
            'direct player: subtitle loaded ${candidate.language} '
            '(${candidate.id})',
          );
          noteLoaded(candidate);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      log('direct player: subtitle ${candidate.id} produced no track');
      _subtitleApplied = false;
    }

    noteAllFailed();
  }

  /// Reads the master playlist of the stream that just opened, so the player can
  /// offer 4K/1080p/720p. Only masters produce more than one row; a media
  /// playlist (most scraped URLs) leaves the selector hidden.
  Future<void> _loadHlsVariants(
    String url,
    Map<String, String>? headers,
  ) async {
    final clean = url.split('?').first.toLowerCase();
    if (!clean.endsWith('.m3u8')) {
      if (_hlsVariants.isNotEmpty) setState(() => _hlsVariants = const []);
      return;
    }
    try {
      final dio = newScraperDio();
      final res = await dio.get<String>(
        url,
        options: Options(
          headers: {...?headers, 'Accept': '*/*'},
          responseType: ResponseType.plain,
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
      final body = res.data ?? '';
      if (!mounted) return;
      final all = parseHlsMaster(body, Uri.parse(url));
      // One row per height, best bitrate wins; heights descending so 4K leads.
      final byHeight = <int, HlsVariant>{};
      for (final v in all) {
        final h = v.height;
        if (h == null) continue;
        final prev = byHeight[h];
        if (prev == null || (v.bandwidth ?? 0) > (prev.bandwidth ?? 0)) {
          byHeight[h] = v;
        }
      }
      final variants = byHeight.values.toList()
        ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
      setState(() => _hlsVariants = variants.length > 1 ? variants : const []);
      if (variants.length > 1) {
        log(
          'hls: ${variants.length} renditions (${variants.map((v) => v.label).join(', ')})',
        );
      }
    } catch (e) {
      log('hls: variant probe failed: $e');
    }
  }

  /// Pins one rendition. mpv is given the variant's own media playlist; the
  /// ExoPlayer surface restricts its track selection instead, so adaptive
  /// switching never climbs back to a height the box cannot hold.
  Future<void> _applyHlsQuality(HlsVariant? variant) async {
    setState(() => _qualityHeight = variant?.height);
    final surface = _surface;
    if (surface is Media3Surface) {
      await surface.setQuality(variant?.height);
      return;
    }
    if (variant == null) return; // Auto on mpv = keep the master
    final candidate = _candidates[_currentCandidateIndex];
    final at = _snap.position > const Duration(seconds: 1)
        ? _snap.position
        : null;
    log('hls: pinning ${variant.label}');
    await _play(
      RankedCandidate(
        stream: ResolverStream(title: candidate.stream.title, url: variant.url),
        info: candidate.info,
        score: candidate.score,
        headers: candidate.headers,
      ),
      startAt: at,
    );
  }

  /// Same source, different engine: ExoPlayer's HLS seek instead of mpv's.
  Future<void> _retryResumeOnMedia3() async {
    if (!Platform.isAndroid) return;
    final candidate = _candidates[_currentCandidateIndex];
    final at = _startAtMs > 0 ? Duration(milliseconds: _startAtMs) : null;
    log(
      'resume: retrying the same source on ExoPlayer at ${at?.inMilliseconds}ms',
    );
    await _swapSurface(Media3Surface());
    if (!mounted) return;
    await _play(candidate, startAt: at, keepResumeRetry: true);
  }

  /// Compatibility path. Some SoCs have no working hardware HDR surface: the
  /// decoder opens, then ExoPlayer (and JustPlayer) never present a frame.
  /// VLC plays those files because it decodes in software and tone-maps to
  /// SDR. This is the same route through libmpv.
  Future<void> _fallbackToSoftware(String reason) async {
    if (_mpvFallbackTried || !mounted) return;
    _mpvFallbackTried = true;
    _hdrSurfaceBlocked = true;
    unawaited(ref.read(settingsServiceProvider).setHdrSurfaceBlocked(true));
    _videoWatchdog?.cancel();
    log('compat: $reason — switching to software decode + tone mapping');
    final at = _snap.position > const Duration(seconds: 1)
        ? _snap.position
        : null;
    final surface = PlayerSurface()
      ..localDecodeMode = 'software'
      ..forceToneMap = true;
    // The frame probe must not put this device back on the HDR surface it just
    // failed to use.
    _hdrUpgradeTried = true;
    await _swapSurface(surface);
    if (!mounted) return;
    final candidate = _candidates[_currentCandidateIndex];
    await _play(candidate, startAt: at);
  }

  Future<void> _confirmSubtitleLoaded(String label) async {
    await Future<void>.delayed(const Duration(seconds: 4));
    if (!mounted) return;
    final loaded =
        _subtitleApplied ||
        _surface.subtitleTracks.isNotEmpty ||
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

  /// Awaits the local engine decision (`_chooseLocalEngine`) if one is pending.
  /// Safe to call from every entry point: it is consumed once and stays
  /// awaitable afterwards.
  Future<void> _awaitEngineReady() async {
    final engine = _engineReady;
    if (engine == null) return;
    try {
      await engine;
    } catch (e) {
      log('direct player: engine choice failed: $e');
    }
  }

  /// Probes a local container and, when it is HDR, swaps the texture surface
  /// for the SurfaceView one.
  ///
  /// Media3 through a texture shows HDR as unmapped SDR; through a SurfaceView
  /// it is correct but the native controller replaces the Flutter OSD. libmpv
  /// tone-maps and keeps the OSD, and its software HEVC path holds 23.976 fps
  /// where Media3's copy-back crawls at ~9. So HDR files get the SurfaceView
  /// and everything else stays on libmpv, unless the setting says otherwise.
  Future<void> _chooseLocalEngine(String path) async {
    if (!Platform.isAndroid) return;
    if (_hdrSurfaceBlocked) {
      log('local engine: software (this device rejected the HDR surface)');
      if (_surface is! PlayerSurface) {
        await _swapSurface(
          PlayerSurface()
            ..localDecodeMode = 'software'
            ..forceToneMap = true,
        );
      }
      return;
    }
    if (ref.read(playbackSettingsProvider).localVideoEngine == 'compat') {
      // The compatibility engine is fixed by the user: no probe, no upgrade.
      log(
        'local engine: compatibility (software + tone map) for '
        '${path.split(RegExp(r'[\\/]')).last}',
      );
      if (_surface is! PlayerSurface) {
        await _swapSurface(
          PlayerSurface()
            ..localDecodeMode = 'software'
            ..forceToneMap = true,
        );
      }
      return;
    }
    final sw = Stopwatch()..start();
    var transfer = await HdrProbe.probeTransfer(path);
    log(
      'local engine: probe ${sw.elapsedMilliseconds}ms for '
      '${path.split(RegExp(r'[\\/]')).last}',
    );
    // The container is authoritative when it answers (MP4 `colr` boxes do).
    // MKV remuxes usually do not: Interstellar's `Video` master is 22 bytes —
    // dimensions only — and the colour lives in the bitstream VUI. A
    // MediaCodec probe was tried for that case and removed: on this device it
    // reports BT.709/SDR for a PQ stream, and takes 4 s to say so. The decoded
    // frames decide instead — see `onFrameTransfer` / `_upgradeToHdrSurface`.
    if (_isTv) {
      // A TV box decodes SDR in hardware perfectly well, and ExoPlayer's
      // zero-copy path is what keeps 1080p smooth there; the mpv swap exists
      // for phone GPUs.
      log('local engine: Media3 on TV (probe=$transfer)');
      if (_surface is! Media3Surface) await _swapSurface(Media3Surface());
      return;
    }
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
      // A TV box has a hardware decoder and a weak CPU; a phone is the other
      // way round for SDR. The SDR decode default follows the device.
      p.preferHardwareSdr = ref.read(isTvProvider);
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
    if (!Platform.isAndroid) return;
    if (ref.read(playbackSettingsProvider).localVideoEngine == 'compat') {
      return; // this device was put on software HDR on purpose
    }
    if (_hdrSurfaceBlocked) {
      return; // already proved it cannot present one
    }
    if (_surface is! PlayerSurface) return;
    if (_currentCandidateIndex >= _candidates.length) return;
    final candidate = _candidates[_currentCandidateIndex];
    final pos = _snap.position;
    log(
      'local engine: frames are $transfer — switching to the Media3 '
      'SurfaceView at ${pos.inMilliseconds}ms',
    );
    await _swapSurface(Media3Surface(hdrSurface: true));
    if (!mounted) return;
    await _play(candidate, startAt: pos > Duration.zero ? pos : null);
  }

  Future<void> _upgradeMedia3ToHdrSurface() async {
    if (!Platform.isAndroid) return;
    if (_hdrSurfaceBlocked || !mounted) return;
    if (_surface is! Media3Surface || (_surface as Media3Surface).hdrSurface) {
      return;
    }
    if (_currentCandidateIndex >= _candidates.length) return;
    final candidate = _candidates[_currentCandidateIndex];
    final pos = _preservedSwitchPosition();
    log(
      'media3: HDR10/HLG stream detected — upgrading to HDR SurfaceView'
      '${pos != null ? ' at ${pos.inMilliseconds}ms' : ''}',
    );
    await _swapSurface(Media3Surface(hdrSurface: true));
    if (!mounted) return;
    await _play(candidate, startAt: pos);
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
    await _play(picked, startAt: _preservedSwitchPosition());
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
          // Explicit Off persists (embed parity): never auto-pick again
          // until a track is chosen.
          _subPrefs.lang = '';
          unawaited(_subPrefs.save());
          setState(() {
            _selectedSubtitle = null;
            _selectedEmbeddedSubtitleId = null;
            _overlaySubtitleCues = const [];
          });
          _syncActiveSubtitleText();
          unawaited(_surface.setSubtitle(null));
          return;
        }
        if (sub.id.startsWith('embedded:')) {
          final trackId = sub.id.substring('embedded:'.length);
          setState(() {
            _selectedSubtitle = null;
            _selectedEmbeddedSubtitleId = trackId;
            _overlaySubtitleCues = const [];
          });
          _syncActiveSubtitleText();
          unawaited(_surface.setSubtitleTrackById(trackId));
          return;
        }
        unawaited(_applyExternalSubtitle(sub));
      },
      onSelectAudio: (audioId) {
        unawaited(_surface.setAudioTrackById(audioId));
      },
      onSubtitleDelayDelta: (deltaMs) {
        setState(() => _subPrefs.shiftDelay(deltaMs));
        _applySubtitleStyle();
      },
      onCycleSubtitleSize: () {
        setState(() => _subPrefs.size = _subPrefs.nextSize());
        _applySubtitleStyle();
      },
      onToggleSubtitleBg: () {
        setState(() => _subPrefs.bg = !_subPrefs.bg);
        _applySubtitleStyle();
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
                        if (_sourceStatusLine != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            _sourceStatusLine!,
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              if (_surface is Media3Surface)
                TvSubtitleOverlay(
                  textListenable: _activeSubtitleText,
                  osdVisible: _uiVisible,
                  scale: _subPrefs.size,
                  background: _subPrefs.bg,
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
                subtitleDelayMs: _subPrefs.delayMs,
                subtitleScale: _subPrefs.size,
                subtitleBg: _subPrefs.bg,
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
    log(
      'tv native seek: ${seconds > 0 ? '+' : ''}$seconds s',
    );
    unawaited(_seekBy(seconds));
    if (_uiVisible) _resetHideTimer();
  }

  /// Source menu as a focusable dialog — P4 converts the sheets, and this is the
  /// native player's share of it.
  ///
  /// **Sources tab parity with the phone [showServerPickerSheet]**: lists the
  /// *full* per-provider scraped pool (every server + rendition Cinemaos /
  /// CineLite / BigBang / … returned, not just best-per-provider), ordered
  /// **English-first** then quality, providers and streams. Falls back to the
  /// ranked `_resolve` output when no pool is loaded. Keeps quality (HLS
  /// renditions), currently-playing marks, external player, city servers,
  /// web sources and torrent-free `_switchAutoServer` routes. City servers +
  /// web sources go through the same `server:` / `web:` switcher the phone
  /// `_showServerSheet` uses.
  Future<void> _showTvSourceDialog() async {
    _hideTimer?.cancel();
    final settings = ref.read(playbackSettingsProvider);

    final choices = <TvChoice<String>>[
      const TvChoice(
        label: 'Refresh sources',
        subtitle: 'Search again for fresh streams',
        value: 'refresh_sources',
      ),
    ];

    int heightOf(ScrapedSource s) =>
        ReleaseParser.parse(s.title).height ??
        ReleaseParser.parse(s.provider).height ??
        0;

    // Quality first: when the stream is an HLS master the rendition matters
    // more than which provider is playing it.
    if (_hlsVariants.isNotEmpty) {
      choices.add(
        TvChoice(
          label: 'Quality: Auto',
          subtitle: 'Adaptive',
          value: 'quality:auto',
          selected: _qualityHeight == null,
        ),
      );
      for (final v in _hlsVariants) {
        choices.add(
          TvChoice(
            label: 'Quality: ${v.label}',
            subtitle: v.height == 2160 ? '4K' : null,
            value: 'quality:${v.height}',
            selected: _qualityHeight == v.height,
          ),
        );
      }
    }

    if (_currentUrl != null && _currentUrl!.isNotEmpty) {
      choices.add(
        const TvChoice(
          label: 'Open in External Player (Just Player / VLC)',
          subtitle: 'Direct hardware decode for stutter-free 1080p',
          value: 'external_player',
        ),
      );
    }

    String formatOf(String url) {
      final lower = url.toLowerCase();
      if (lower.contains('.m3u8') || lower.contains('.txt')) return 'HLS';
      if (lower.contains('.mpd')) return 'DASH';
      if (lower.contains('.mkv')) return 'MKV';
      return 'MP4';
    }

    // ── Full per-provider scraped pool ──────────────────────────────────────
    final poolPicks = <String, ScrapedSource>{};
    var streamPlayable = <RankedCandidate>[];

    if (_scrapedPool.isNotEmpty) {
      final poolSource = _scrapedPool;
      final providers = poolSource.keys.toList();

      int providerEng(String p) {
        final list = poolSource[p] ?? const <ScrapedSource>[];
        if (list.isEmpty) return ScraperRegistry.englishRankOf(p);
        final first = list.first;
        return ScraperRegistry.englishRankOf('$p ${first.title}', first.url);
      }

      int providerHeight(String p) {
        final list = poolSource[p] ?? const <ScrapedSource>[];
        return list.isEmpty ? 0 : heightOf(list.first);
      }

      providers.sort((a, b) {
        // Canonical embed fetch order across scrapers (Cinejoy first);
        // English-then-height only inside one scraper's sections.
        String scraperIdOf(String p) {
          final list = poolSource[p] ?? const <ScrapedSource>[];
          return list.isEmpty ? '' : list.first.scraperId;
        }

        final byOrder = ScraperRegistry.compareCanonical(
          scraperIdOf(a),
          scraperIdOf(b),
          kCanonicalScraperOrder,
        );
        if (byOrder != 0) return byOrder;
        final aEng = providerEng(a);
        final bEng = providerEng(b);
        if (aEng != bEng) return aEng.compareTo(bEng);
        final ah = providerHeight(a);
        final bh = providerHeight(b);
        final byHeight = bh.compareTo(ah);
        return byHeight != 0 ? byHeight : a.compareTo(b);
      });

      final seenUrls = <String>{};
      for (final p in providers) {
        final list = List<ScrapedSource>.of(
          poolSource[p] ?? const <ScrapedSource>[],
        );
        list.sort((a, b) {
          final aEng = ScraperRegistry.englishRankOf('$p ${a.title}', a.url);
          final bEng = ScraperRegistry.englishRankOf('$p ${b.title}', b.url);
          if (aEng != bEng) return aEng.compareTo(bEng);
          return heightOf(b).compareTo(heightOf(a));
        });
        for (final s in list) {
          if (s.url.isEmpty || !seenUrls.add(s.url)) continue;
          final key = 'pool:${poolPicks.length}';
          poolPicks[key] = s;
          final q = splitQuality(s.title);
          final badge = q.badge ?? 'Source';
          final titlePart = q.badge != null
              ? (q.label.isNotEmpty ? q.label : s.title)
              : s.title;
          choices.add(
            TvChoice(
              label: '$badge • $titlePart · $p',
              subtitle: s.url == _currentUrl
                  ? 'Currently playing'
                  : formatOf(s.url),
              value: key,
              selected: s.url == _currentUrl,
            ),
          );
        }
      }
    } else {
      // Fall back to the ranked resolve output (e.g. cached resolve with no
      // scrape pool loaded).
      final ranked = await _resolve(settings);
      if (!mounted) return;
      setState(() => _candidates = ranked);
      streamPlayable = ranked.where((c) => !c.isRejected).toList();

      for (var i = 0; i < streamPlayable.length; i++) {
        final c = streamPlayable[i];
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
    }

    // City servers (resolver path) + web sources + torrent-free extras.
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
      title: 'Sources',
      choices: choices,
    );
    if (mounted) _resetHideTimer();
    if (picked == null || !mounted) return;

    if (picked == 'refresh_sources') {
      await _refreshSources();
      if (mounted) unawaited(_showTvSourceDialog());
      return;
    } else if (picked == 'external_player') {
      await _openInExternalPlayer();
      return;
    } else if (picked.startsWith('quality:')) {
      final raw = picked.substring('quality:'.length);
      final height = int.tryParse(raw);
      final variant = height == null
          ? null
          : _hlsVariants.where((v) => v.height == height).firstOrNull;
      log('tv quality -> ${variant?.label ?? 'auto'}');
      await _applyHlsQuality(variant);
      return;
    } else if (picked.startsWith('pool:')) {
      final source = poolPicks[picked];
      if (source != null) {
        log('tv native source -> ${source.provider} ${source.title}');
        await _playScrapedSource(source);
      }
    } else if (picked.startsWith('stream:')) {
      final idx = int.tryParse(picked.substring('stream:'.length)) ?? 0;
      if (idx >= 0 && idx < streamPlayable.length) {
        log('tv native source -> ${streamPlayable[idx].stream.title}');
        await _play(streamPlayable[idx], startAt: _preservedSwitchPosition());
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

            if (_surface is Media3Surface)
              TvSubtitleOverlay(
                textListenable: _activeSubtitleText,
                osdVisible: _uiVisible && !_locked,
                scale: _subPrefs.size,
                background: _subPrefs.bg,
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
                      if (_sourceStatusLine != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          _sourceStatusLine!,
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

            if (_castService.isConnected)
              Center(
                child: GestureDetector(
                  onTap: () => unawaited(_openCastSheet()),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xCC18181B),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.cast_connected,
                          color: kPrimaryAccent,
                          size: 32,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Casting to ${_castService.state.deviceName}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        const Text(
                          'Tap to control playback',
                          style: TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                      ],
                    ),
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
                castConnected: _castService.isConnected,
                onTapCast: () => unawaited(_openCastSheet()),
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

            // Always visible (not kDebugMode): on a TV box with no adb this
            // line is the only readable evidence of which decode path ran.
            if (_candidates.isNotEmpty &&
                ref.watch(playbackSettingsProvider).showPlayerDebugInfo)
              Positioned(
                bottom: 6,
                right: 10,
                child: Text(
                  'Auto  ${_playbackSeconds}s/${_durationSeconds}s  '
                  'buf:${(_snap.buffer - _snap.position).inSeconds.clamp(0, 999)}s  '
                  'cands:${_candidates.where((c) => !c.isRejected).length}'
                  '/${_candidates.length}  $_engineLabel dec:$_decodeLabel'
                  '${_decoderLabel.isEmpty ? '' : ' $_decoderLabel'}'
                  '${_snap.droppedFrames > 0 ? ' d${_snap.droppedFrames}' : ''}'
                  '${_statsLabel.isEmpty ? '' : '  $_statsLabel'}',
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
        if (_hlsVariants.isNotEmpty) ...[
          PopupMenuButton<int?>(
            color: kBackgroundCard,
            tooltip: 'Quality',
            onSelected: (h) => unawaited(
              _applyHlsQuality(
                h == null
                    ? null
                    : _hlsVariants.firstWhere(
                        (v) => v.height == h,
                        orElse: () => _hlsVariants.first,
                      ),
              ),
            ),
            itemBuilder: (_) => [
              PopupMenuItem<int?>(
                value: null,
                child: Text(
                  'Auto',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: _qualityHeight == null
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ),
              for (final v in _hlsVariants)
                PopupMenuItem<int?>(
                  value: v.height,
                  child: Row(
                    children: [
                      if (_qualityHeight == v.height)
                        const Icon(Icons.check, size: 16, color: Colors.white),
                      if (_qualityHeight == v.height) const SizedBox(width: 8),
                      Text(
                        v.label,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: _qualityHeight == v.height
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.high_quality,
                    color: Colors.white70,
                    size: 18,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _qualityHeight == null ? 'Auto' : '${_qualityHeight}p',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ],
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
        IconButton(
          icon: const Icon(Icons.dns_outlined, color: Colors.white70),
          tooltip: 'Servers',
          onPressed: () {
            Navigator.of(context).pop();
            unawaited(_showServerSheet());
          },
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
    final now = DateTime.now();
    final pendingTarget = _pendingSeekTarget;
    final pendingAt = _pendingSeekAt;
    final usePending =
        pendingTarget != null &&
        pendingAt != null &&
        now.difference(pendingAt) < _kPendingSeekWindow;
    final base = usePending ? pendingTarget : _snap.position;
    final maxDur = _snap.duration > Duration.zero
        ? _snap.duration
        : (_durationSeconds > 0
              ? Duration(seconds: _durationSeconds)
              : Duration.zero);
    var clamped = base + Duration(seconds: seconds);
    if (clamped < Duration.zero) clamped = Duration.zero;
    if (maxDur > Duration.zero && clamped > maxDur) clamped = maxDur;
    _pendingSeekTarget = clamped;
    _pendingSeekAt = now;
    if (mounted && !_scrubbing) {
      setState(() {
        _seekValue = clamped.inMilliseconds / 1000.0;
        _playbackSeconds = clamped.inSeconds;
      });
    }
    return _surface.seek(clamped);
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
    await _play(_autoCandidate() ?? first.first, startedOver: true);
    if (mounted) setState(() => _resumeStarting = false);
  }

  Future<void> _resumeNow() async {
    final first = _candidates.where((c) => !c.isRejected).toList();
    if (first.isEmpty) {
      // The tap beat the resolver. Keep the prompt up with a spinner and retry
      // once candidates land — one tap is enough.
      _resumePending = true;
      if (mounted) setState(() => _resumeStarting = true);
      log('resume tapped before candidates were ready — waiting for them');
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
      await _play(_autoCandidate() ?? first.first, startedOver: true);
      if (mounted) setState(() => _resumeStarting = false);
      return;
    }
    log('resume tapped: continuing at ${target}ms');
    await _play(
      _autoCandidate() ?? first.first,
      startAt: Duration(milliseconds: target),
    );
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
