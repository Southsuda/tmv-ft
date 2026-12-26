/// Settings persistence. Mirrors `SettingsManager.kt` — same key names and the
/// same defaults, so a future migration can share / inspect the same values.
///
/// DataStore → shared_preferences (the Flutter equivalent for scalar prefs).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dns/dns_service.dart';
import 'play_sources.dart';

class SettingsService {
  SettingsService(this._prefs);

  final SharedPreferences _prefs;
  SharedPreferences get prefs => _prefs;

  static Future<SettingsService> create() async =>
      SettingsService(await SharedPreferences.getInstance());

  static const _kHdrSurfaceBlocked = 'hdr_surface_blocked';

  /// True once this install proved it cannot present an HDR surface (Dolby
  /// Vision on a Helio P60, for instance). Persisted so every launch opens
  /// straight into software instead of retrying ExoPlayer first.
  bool get hdrSurfaceBlocked => _prefs.getBool(_kHdrSurfaceBlocked) ?? false;

  Future<void> setHdrSurfaceBlocked(bool value) async {
    await _prefs.setBool(_kHdrSurfaceBlocked, value);
  }

  // Key names copied from SettingsManager.Keys
  static const _kAutoplay = 'autoplay_enabled';
  static const _kShowTitle = 'show_title_overlay';
  static const _kSubtitleLang = 'default_subtitle_lang';
  static const _kResumeBehavior = 'resume_behavior';
  static const _kPreferredServer = 'preferred_server';
  static const _kPreferredVidcoreServer = 'preferred_vidcore_server';
  static const _kPreferredSource = 'preferred_source';
  static const _kHideServer = 'hide_server';
  static const _kNextButton = 'next_button';
  static const _kAutoNext = 'auto_next';
  static const _kProfilesEnabled = 'profiles_enabled';
  static const _kCurrentProfileId = 'current_profile_id_v2';
  static const _kUpdateNotifications = 'update_notifications_enabled';
  static const _kCustomDnsProvider = 'custom_dns_provider';
  static const _kVideoResizeMode = 'video_resize_mode';
  static const _kStreamQuality = 'stream_quality';
  static const _kNavHaptics = 'nav_haptics';
  static const _kHighRefreshRate = 'high_refresh_rate';
  static const _kReducedAnimations = 'reduced_animations';
  static const _kShowPlayerDebugInfo = 'show_player_debug_info';
  static const _kLocalDecodeMode = 'local_decode_mode';
  static const _kLocalVideoEngine = 'local_video_engine';
  static const _kScraperOrder = 'scraper_order';
  static const _kScraperEnabledPrefix = 'scraper_enabled_';

  // Direct ("Auto") source. New keys, so existing installs fall through to the
  // defaults here — same reason `preferred_source` changing its default to
  // 'Auto' only affects fresh installs.
  static const _kMaxSizeGb = 'direct_max_size_gb';
  static const _kMaxHeight = 'direct_max_height';
  static const _kResolverSort = 'direct_resolver_sort';

  // Torrent source. Separate keys so that flipping the toggle off does not
  // erase the acknowledgement, and so a fresh install can never inherit a
  // half-enabled state.
  static const _kTorrentEnabled = 'torrent_enabled';
  static const _kTorrentAcknowledged = 'torrent_warning_acknowledged';
  static const _kTorrentMinSeeders = 'torrent_min_seeders';
  static const _kTorrentSort = 'torrent_sort';
  static const _kTorrentScope = 'torrent_scope';

  // TheIntroDB segment skips (4 individual controls)
  static const _kSkipIntro = 'introdb_skip_intro';
  static const _kSkipRecap = 'introdb_skip_recap';
  static const _kSkipCredits = 'introdb_skip_credits';
  static const _kSkipPreview = 'introdb_skip_preview';

  static const List<String> kSkipBehaviorOptions = [
    'Prompt',
    'Auto',
    'Off',
  ];

  static const List<String> _kTorrentSortOptions = [
    'seeders',
    'sizeAsc',
    'sizeDesc',
    'quality',
  ];

  /// Clamps for the user's own overrides, so a corrupt stored value cannot
  /// disable the size gate or ask for a resolution no release will match.
  static const int _minMaxSizeGb = 1;
  static const int _maxMaxSizeGb = 200;
  static const int _minMaxHeight = 240;
  static const int _maxMaxHeight = 4320;

  static const List<String> _kResolverSortOptions = [
    'file-asc',
    'file-desc',
    'seed-desc',
    'none',
  ];

  PlaybackSettings get playback => PlaybackSettings(
        autoplay: _prefs.getBool(_kAutoplay) ?? true,
        showTitle: _prefs.getBool(_kShowTitle) ?? true,
        subtitleLang: _prefs.getString(_kSubtitleLang) ?? 'English',
        resumeBehavior: _prefs.getString(_kResumeBehavior) ?? 'Ask',
        preferredServer: _prefs.getString(_kPreferredServer) ?? 'Alpha',
        preferredVidcoreServer:
            _prefs.getString(_kPreferredVidcoreServer) ?? 'Premiere 4K',
        // 'Auto' is the default for *new* installs only: anyone who already
        // chose a source has `preferred_source` stored and keeps it. No
        // migration needed, and none wanted — silently overriding someone's
        // explicit choice is worse than a slightly worse default.
        preferredSource: _prefs.getString(_kPreferredSource) ?? 'Auto',
        hideServer: _prefs.getBool(_kHideServer) ?? true,
        nextButton: _prefs.getBool(_kNextButton) ?? true,
        autoNext: _prefs.getBool(_kAutoNext) ?? true,
        videoResizeMode: _prefs.getString(_kVideoResizeMode) ?? 'Fit',
        streamQuality: _prefs.getString(_kStreamQuality) ?? 'Auto',
        maxSizeGb: _clampInt(_prefs.getInt(_kMaxSizeGb), 12,
            _minMaxSizeGb, _maxMaxSizeGb),
        maxHeight: _clampInt(_prefs.getInt(_kMaxHeight), 1080,
            _minMaxHeight, _maxMaxHeight),
        resolverSort: _kResolverSortOptions
                .contains(_prefs.getString(_kResolverSort))
            ? _prefs.getString(_kResolverSort)!
            : 'file-asc',
        navHaptics: _boolOf(_kNavHaptics, true),
        highRefreshRate: _boolOf(_kHighRefreshRate, false),
        reducedAnimations: _boolOf(_kReducedAnimations, false),
        showPlayerDebugInfo: _boolOf(_kShowPlayerDebugInfo, false),
        localDecodeMode: _prefs.getString(_kLocalDecodeMode) ?? 'auto',
        localVideoEngine: _prefs.getString(_kLocalVideoEngine) ?? 'auto',
        torrentEnabled: _prefs.getBool(_kTorrentEnabled) ?? false,
        torrentAcknowledged:
            _prefs.getBool(_kTorrentAcknowledged) ?? false,
        torrentMinSeeders: _clampInt(_prefs.getInt(_kTorrentMinSeeders), 5, 0, 500),
        torrentSort: _kTorrentSortOptions.contains(_prefs.getString(_kTorrentSort))
            ? _prefs.getString(_kTorrentSort)!
            : 'seeders',
        torrentScope: _prefs.getString(_kTorrentScope) ?? 'both',
        skipIntro: _skipOptionOf(_kSkipIntro),
        skipRecap: _skipOptionOf(_kSkipRecap),
        skipCredits: _skipOptionOf(_kSkipCredits),
        skipPreview: _skipOptionOf(_kSkipPreview),
        customDnsProvider: customDnsProvider,
      );

  String _skipOptionOf(String key) {
    try {
      final v = _prefs.getString(key);
      if (v != null && kSkipBehaviorOptions.contains(v)) return v;
      return 'Prompt';
    } catch (_) {
      return 'Prompt';
    }
  }

  /// `getBool` throws when the stored value has the wrong type (a prefs file
  /// written by an older/other build), and a settings screen must not die for
  /// that. Unknown types fall back to the default.
  bool _boolOf(String key, bool fallback) {
    try {
      final v = _prefs.get(key);
      if (v is bool) return v;
      if (v is String) {
        if (v.toLowerCase() == 'true') return true;
        if (v.toLowerCase() == 'false') return false;
      }
      return fallback;
    } catch (_) {
      return fallback;
    }
  }

  static int _clampInt(int? value, int fallback, int min, int max) {
    final v = value ?? fallback;
    if (v < min) return min;
    if (v > max) return max;
    return v;
  }

  static List<String> get resolverSortOptions => _kResolverSortOptions;

  bool get profilesEnabled => _prefs.getBool(_kProfilesEnabled) ?? false;
  String? get currentProfileId => _prefs.getString(_kCurrentProfileId);
  bool get updateNotifications => _prefs.getBool(_kUpdateNotifications) ?? true;
  String get customDnsProvider =>
      DnsProvider.fromLabel(_prefs.getString(_kCustomDnsProvider)).label;

  Future<void> setCustomDnsProvider(String v) async {
    final normalized = DnsProvider.fromLabel(v).label;
    await _prefs.setString(_kCustomDnsProvider, normalized);
  }

  Future<void> setAutoplay(bool v) => _prefs.setBool(_kAutoplay, v);
  Future<void> setShowTitle(bool v) => _prefs.setBool(_kShowTitle, v);
  Future<void> setSubtitleLang(String v) => _prefs.setString(_kSubtitleLang, v);
  Future<void> setResumeBehavior(String v) =>
      _prefs.setString(_kResumeBehavior, v);
  Future<void> setLocalDecodeMode(String v) =>
      _prefs.setString(_kLocalDecodeMode, v);

  /// 'auto' | 'media3' | 'mpv' — which engine plays a downloaded file.
  Future<void> setLocalVideoEngine(String v) =>
      _prefs.setString(_kLocalVideoEngine, v);

  /// Scraper registry kill-switches. Unknown ids default to enabled so a
  /// newly added source runs without a settings visit.
  List<String> scraperOrder() =>
      _prefs.getStringList(_kScraperOrder) ?? const [];
  Future<void> setScraperOrder(List<String> v) =>
      _prefs.setStringList(_kScraperOrder, v);
  bool isScraperEnabled(String id) =>
      _prefs.getBool('$_kScraperEnabledPrefix$id') ?? true;
  Future<void> setScraperEnabled(String id, bool v) =>
      _prefs.setBool('$_kScraperEnabledPrefix$id', v);
  Future<void> setPreferredServer(String v) =>
      _prefs.setString(_kPreferredServer, v);
  Future<void> setPreferredVidcoreServer(String v) =>
      _prefs.setString(_kPreferredVidcoreServer, v);
  Future<void> setPreferredSource(String v) =>
      _prefs.setString(_kPreferredSource, v);
  Future<void> setHideServer(bool v) => _prefs.setBool(_kHideServer, v);
  Future<void> setNextButton(bool v) => _prefs.setBool(_kNextButton, v);
  Future<void> setAutoNext(bool v) => _prefs.setBool(_kAutoNext, v);
  Future<void> setVideoResizeMode(String v) =>
      _prefs.setString(_kVideoResizeMode, v);
  Future<void> setStreamQuality(String v) => _prefs.setString(_kStreamQuality, v);
  Future<void> setNavHaptics(bool v) => _prefs.setBool(_kNavHaptics, v);
  Future<void> setHighRefreshRate(bool v) =>
      _prefs.setBool(_kHighRefreshRate, v);
  Future<void> setReducedAnimations(bool v) =>
      _prefs.setBool(_kReducedAnimations, v);
  Future<void> setShowPlayerDebugInfo(bool v) =>
      _prefs.setBool(_kShowPlayerDebugInfo, v);

  Future<void> setMaxSizeGb(int v) => _prefs.setInt(
        _kMaxSizeGb,
        _clampInt(v, 12, _minMaxSizeGb, _maxMaxSizeGb),
      );
  Future<void> setMaxHeight(int v) => _prefs.setInt(
        _kMaxHeight,
        _clampInt(v, 1080, _minMaxHeight, _maxMaxHeight),
      );
  Future<void> setResolverSort(String v) =>
      _prefs.setString(_kResolverSort, v);


  Future<void> setTorrentEnabled(bool v) =>
      _prefs.setBool(_kTorrentEnabled, v);
  Future<void> setTorrentAcknowledged(bool v) =>
      _prefs.setBool(_kTorrentAcknowledged, v);
  Future<void> setTorrentMinSeeders(int v) => _prefs.setInt(
        _kTorrentMinSeeders,
        _clampInt(v, 5, 0, 500),
      );
  Future<void> setTorrentSort(String v) => _prefs.setString(
        _kTorrentSort,
        _kTorrentSortOptions.contains(v) ? v : 'seeders',
      );
  Future<void> setTorrentScope(String v) => _prefs.setString(
        _kTorrentScope,
        ['both', 'player', 'downloads'].contains(v) ? v : 'both',
      );
  Future<void> setProfilesEnabled(bool v) =>
      _prefs.setBool(_kProfilesEnabled, v);
  Future<void> setCurrentProfileId(String v) =>
      _prefs.setString(_kCurrentProfileId, v);

  Future<void> setSkipIntro(String v) => _prefs.setString(
        _kSkipIntro,
        kSkipBehaviorOptions.contains(v) ? v : 'Prompt',
      );
  Future<void> setSkipRecap(String v) => _prefs.setString(
        _kSkipRecap,
        kSkipBehaviorOptions.contains(v) ? v : 'Prompt',
      );
  Future<void> setSkipCredits(String v) => _prefs.setString(
        _kSkipCredits,
        kSkipBehaviorOptions.contains(v) ? v : 'Prompt',
      );
  Future<void> setSkipPreview(String v) => _prefs.setString(
        _kSkipPreview,
        kSkipBehaviorOptions.contains(v) ? v : 'Prompt',
      );

  /// P0 runs local-only as the `guest` owner — identical to the Android app
  /// before Firebase auth resolves (`ownerId = authManager.currentUserId ?: "guest"`).
  String get ownerId => 'guest';

  String get profileId => currentProfileId ?? 'default';
}

/// Overridden in main() with the awaited instance.
final settingsServiceProvider = Provider<SettingsService>(
  (ref) => throw UnimplementedError('settingsServiceProvider must be overridden'),
);
