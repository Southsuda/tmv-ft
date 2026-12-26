/// Playback source + server model.
///
/// Ported from `PlayerViewModel.kt` (source selection) and `SettingsManager.kt`
/// (defaults). The Android app hardcodes three embed hosts in a `when(source)`
/// block; here the catalog is data so it can later be served from remote config
/// (see plan P4 — `vidsuper.net` is already dead and currently unreachable to fix
/// without shipping a release).
library;

import '../services/introdb/introdb_models.dart';

enum PlaySource {
  vidfast('Vidfast', 'https://vidfast.pro', true),
  vidcore('Vidcore', 'https://vidcore.net', true),
  vidsuper('Vidsuper', 'https://vidsuper.net', false), // NXDOMAIN as of 2026-09 — kept for parity

  /// Web sources. Their playlists are walled to a real browser (VixSrc answers
  /// 403 to anything that is not Chromium), so they cannot be scraped into
  /// direct-stream candidates — but the embed pages themselves are public and
  /// play fine in the WebView. `pathPrefix` is the segment before `/movie/`.
  vixsrc('VixSrc', 'https://vixsrc.to', true),
  vidzee('VidZee', 'https://player.vidzee.wtf', true, pathPrefix: '/embed'),
  vidapi('VidAPI', 'https://vidapi.to', true, pathPrefix: '/embed'),
  hexa('Hexa', 'https://hexa.su', true, pathPrefix: '/watch'),

  /// "Auto": resolve candidates from the debrid resolver (`core/debrid/`) and
  /// play the best-ranked one with the native player.
  ///
  /// Deliberately **not** an embed host. It has no `host`, no servers and no
  /// URL of its own — `PlayerUrlBuilder` throws if asked to build one. That
  /// asymmetry is the point: it keeps the WebView path (which owns resume,
  /// subtitles and auto-advance through the JS bridge) from being pointed at a
  /// raw stream URL that Chromium cannot demux.
  auto('Auto', '', true, kind: SourceKind.direct);

  const PlaySource(
    this.label,
    this.host,
    this.enabled, {
    this.kind = SourceKind.embed,
    this.pathPrefix = '',
  });

  final String label;
  final String host;

  /// Leading path segment for sources whose player lives under one
  /// (`/embed`, `/watch`). Empty for hosts that serve `/movie/{id}` directly.
  final String pathPrefix;

  /// Disabled sources stay in the model (so a remote config can switch them back
  /// on) but are skipped by the UI and by source fallback.
  final bool enabled;

  /// Which player this source needs.
  final SourceKind kind;

  bool get isDirect => kind == SourceKind.direct;
}

/// How a source's stream is played.
///
/// The split is forced by the media, not by preference: a `direct` source hands
/// back a range-served `application/octet-stream` MKV (the resolver returns the
/// actual torrent payload — HEAD shows
/// `Content-Disposition: inline; filename="download.mkv"`, up to ~29 GB), and
/// Chromium has no Matroska demuxer for `<video>`. So `direct` needs libmpv
/// (`core/media/player_surface.dart`) and `embed` needs the WebView.
enum SourceKind { embed, direct }

class PlayServer {
  const PlayServer(this.name, this.source);
  final String name;
  final PlaySource source;

  /// The Android app stores server names with a display suffix, e.g.
  /// "Alpha (1080p)", and strips it before building the URL:
  ///   URLEncoder.encode(currentServer.substringBefore("(").trim())
  String get paramName => name.split('(').first.trim();
}

/// The servers offered per source, mirroring the app's setting dropdowns.
class PlayCatalog {
  static const List<PlayServer> vidfastServers = [
    PlayServer('Alpha', PlaySource.vidfast),
    PlayServer('Beta', PlaySource.vidfast),
    PlayServer('Gamma', PlaySource.vidfast),
    PlayServer('Delta', PlaySource.vidfast),
  ];

  static const List<PlayServer> vidcoreServers = [
    PlayServer('Premiere 4K', PlaySource.vidcore),
    PlayServer('HDHub', PlaySource.vidcore),
  ];

  static List<PlayServer> serversFor(PlaySource source) => switch (source) {
        PlaySource.vidfast => vidfastServers,
        PlaySource.vidcore => vidcoreServers,
        // `auto` has no servers: the resolver ranks whole releases rather than
        // picking between named CDNs, and `vidsuper` is dead. The web sources
        // pick their own server inside the embed page.
        PlaySource.auto ||
        PlaySource.vidsuper ||
        PlaySource.vixsrc ||
        PlaySource.vidzee ||
        PlaySource.vidapi ||
        PlaySource.hexa =>
          const [],
      };

  /// The server a source is currently set to (`SettingsManager.kt` keeps one
  /// preference per source, not one global).
  static String serverFor(PlaySource source, PlaybackSettings settings) =>
      switch (source) {
        PlaySource.vidcore => settings.preferredVidcoreServer,
        PlaySource.auto || PlaySource.vidsuper => '',
        _ => settings.preferredServer,
      };
}

/// Fallback order for a failed source — the next *enabled* source after
/// [current], or null when there is nothing left to try.
PlaySource? nextEnabledSource(PlaySource current) {
  final values = PlaySource.values;
  for (var i = values.indexOf(current) + 1; i < values.length; i++) {
    // Only *embed* sources can take over from a failed embed. `auto` plays
    // through a different stack entirely (see [SourceKind]) and is never a
    // silent fallback — the user picks it deliberately.
    if (values[i].enabled && values[i].kind == SourceKind.embed) {
      return values[i];
    }
  }
  return null;
}

/// Subtitle language → embed param code (`PlayerViewModel.kt`).
const Map<String, String> kSubtitleCodes = {
  'English': 'en',
  'Spanish': 'es',
  'Russian': 'ru',
  'Hindi': 'hi',
  'French': 'fr',
  'Portuguese': 'pt',
  'None': '',
};

/// Snapshot of the settings that affect the player URL.
/// Defaults are the shipping app's defaults (`SettingsManager.kt`).
class PlaybackSettings {
  const PlaybackSettings({
    this.autoplay = true,
    this.showTitle = true,
    this.subtitleLang = 'English',
    this.resumeBehavior = 'Ask',
    this.preferredServer = 'Alpha',
    this.preferredVidcoreServer = 'Premiere 4K',
    // 'Auto', matching `SettingsService.playback`. Kept in step deliberately:
    // a `PlaybackSettings()` built directly (tests, previews) must resolve to
    // the same source a fresh install would.
    this.preferredSource = 'Auto',
    this.hideServer = true,
    this.nextButton = true,
    this.autoNext = true,
    this.videoResizeMode = 'Fit',
    this.streamQuality = 'Auto',
    // ── direct (Auto) source ──
    // Shipped defaults mirror `SourceConfig.defaults`; the remote config can
    // move them, and these are the user's own override on top of that.
    this.maxSizeGb = 12,
    this.maxHeight = 1080,
    this.resolverSort = 'file-asc',
    // ── torrent source ──
    // Off until the user acknowledges the P2P/ISP warning; that acknowledgement
    // is stored separately so the sheet cannot be waved through by a stale bool.
    this.torrentEnabled = false,
    this.torrentAcknowledged = false,
    this.torrentMinSeeders = 5,
    this.torrentSort = 'seeders',
    this.torrentScope = 'both',
    // ── P2P playback (sports feeds behind an auth-walled CDN) ──
    // ── interface ──
    // The glass bar clicks on every tab change. Some people want that, some
    // find it jarring, so it is a choice rather than a built-in behaviour.
    this.navHaptics = true,
    // Render at the display's maximum refresh rate (120Hz on capable
    // phones). Opt-in: on 60Hz panels and battery-savers it buys nothing.
    this.highRefreshRate = false,
    this.localDecodeMode = 'auto',
    this.localVideoEngine = 'auto',
    // ── TheIntroDB segment skips (4 individual controls) ──
    this.skipIntro = 'Prompt',
    this.skipRecap = 'Prompt',
    this.skipCredits = 'Prompt',
    this.skipPreview = 'Prompt',
    // ── Network / DNS ──
    this.customDnsProvider = 'System Default',
    this.reducedAnimations = false,
    this.showPlayerDebugInfo = false,
  });

  final bool autoplay;
  final bool showTitle;
  final String subtitleLang;
  final String resumeBehavior; // 'Always' | 'Ask' | anything else = ignore
  final String preferredServer; // vidfast server
  final String preferredVidcoreServer; // vidcore server
  final String preferredSource; // PlaySource.label
  final bool hideServer;
  final bool nextButton;
  final bool autoNext;
  final String videoResizeMode;
  final String streamQuality;

  /// Hard size ceiling for `Auto` candidates, in GB. The resolver's own default
  /// ordering is largest-first, so without a ceiling the first result is a 29 GB
  /// Remux.
  final int maxSizeGb;

  /// Hard resolution ceiling for `Auto` candidates. 2160p HEVC/AV1
  /// software-decodes and stutters under libmpv on Android.
  final int maxHeight;

  /// `file-asc` | `file-desc` | `seed-desc` | `none`. Kept as a raw string so
  /// `core` does not have to import `core/debrid/`; the debrid layer parses it
  /// via `ResolverSort.parse`, which degrades an unknown value to `file-asc`.
  final String resolverSort;

  // ── torrent source ──

  /// Whether the torrent picker is offered at all. Off by default: the copy in
  /// Settings explains why (peer-to-peer, IP visible, ISP notices).
  final bool torrentEnabled;

  /// Set only after the warning sheet's checkbox was ticked. Kept apart from
  /// [torrentEnabled] so turning the source off and on again does not silently
  /// re-enable it without the warning.
  final bool torrentAcknowledged;

  /// Releases below this many seeders are filtered out of the picker.
  final int torrentMinSeeders;

  /// `seeders` | `sizeAsc` | `sizeDesc` | `quality` — the picker's sort order,
  /// stored as a string so `core` needs no import from `data/torrent`.
  final String torrentSort;

  /// 'both' | 'player' | 'downloads'
  final String torrentScope;

  /// Torrents are usable only when the toggle is on *and* the warning was seen.
  bool get torrentReady => torrentEnabled && torrentAcknowledged;

  /// Usable in player streaming
  bool get torrentReadyForPlayer => torrentReady && (torrentScope == 'both' || torrentScope == 'player');

  /// Usable for offline downloading
  bool get torrentReadyForDownloads => torrentReady && (torrentScope == 'both' || torrentScope == 'downloads');

  // ── P2P playback ──

  /// Pull segments from the SwarmCloud swarm instead of the CDN. Off by default:
  /// it uploads to other viewers while the player is open.

  /// Set only after the notice was acknowledged, same discipline as torrents.

  /// Join the swarm on Wi-Fi only (default), so mobile data is never uploaded.

  /// Haptic tick when the bottom bar changes tab or opens search.
  final bool navHaptics;

  /// Prefer the display's highest refresh rate (90/120Hz) while the app is
  /// in the foreground. Off by default.
  final bool highRefreshRate;

  /// Local-file libmpv decode: 'software' | 'mediacodec' | 'mediacodec-copy'.
  /// Only used when the Media3 surface is not in use (libmpv path).
  final String localDecodeMode;

  /// 'auto' | 'media3' | 'mpv'. Auto sends HDR files to Media3's SurfaceView
  /// (correct PQ, native chrome) and everything else to libmpv (software
  /// decode at full frame rate with the Flutter OSD).
  final String localVideoEngine;

  /// TheIntroDB skip behavior ('Prompt' | 'Auto' | 'Off') for each segment category.
  final String skipIntro;
  final String skipRecap;
  final String skipCredits;
  final String skipPreview;

  /// Per-app DNS-over-HTTPS provider label ('System Default' | 'AdGuard' |
  /// 'Cloudflare' | 'Google').
  final String customDnsProvider;

  /// Minimizes screen transitions, card scaling, and decorative motion.
  final bool reducedAnimations;

  /// Shows the buffer/decoder/FPS debug line in the bottom-right corner of the player.
  final bool showPlayerDebugInfo;

  SkipBehavior skipBehaviorFor(SegmentType type) => switch (type) {
        SegmentType.intro => SkipBehavior.parse(skipIntro),
        SegmentType.recap => SkipBehavior.parse(skipRecap),
        SegmentType.credits => SkipBehavior.parse(skipCredits),
        SegmentType.preview => SkipBehavior.parse(skipPreview),
      };

  /// P2P may be used only when enabled *and* acknowledged.

  PlaySource get source => PlaySource.values.firstWhere(
        (s) => s.label == preferredSource,
        orElse: () => PlaySource.vidfast,
      );

  String get subCode => kSubtitleCodes[subtitleLang] ?? 'en';

  PlaybackSettings copyWith({
    bool? autoplay,
    bool? navHaptics,
    bool? highRefreshRate,
    String? localDecodeMode,
    String? localVideoEngine,
    bool? showTitle,
    String? subtitleLang,
    String? resumeBehavior,
    String? preferredServer,
    String? preferredVidcoreServer,
    String? preferredSource,
    bool? hideServer,
    bool? nextButton,
    bool? autoNext,
    String? videoResizeMode,
    String? streamQuality,
    int? maxSizeGb,
    int? maxHeight,
    String? resolverSort,
    bool? torrentEnabled,
    bool? torrentAcknowledged,
    int? torrentMinSeeders,
    String? torrentSort,
    String? torrentScope,
    String? skipIntro,
    String? skipRecap,
    String? skipCredits,
    String? skipPreview,
    String? customDnsProvider,
    bool? reducedAnimations,
    bool? showPlayerDebugInfo,
  }) =>
      PlaybackSettings(
        autoplay: autoplay ?? this.autoplay,
        showTitle: showTitle ?? this.showTitle,
        subtitleLang: subtitleLang ?? this.subtitleLang,
        resumeBehavior: resumeBehavior ?? this.resumeBehavior,
        preferredServer: preferredServer ?? this.preferredServer,
        preferredVidcoreServer: preferredVidcoreServer ?? this.preferredVidcoreServer,
        preferredSource: preferredSource ?? this.preferredSource,
        hideServer: hideServer ?? this.hideServer,
        nextButton: nextButton ?? this.nextButton,
        autoNext: autoNext ?? this.autoNext,
        videoResizeMode: videoResizeMode ?? this.videoResizeMode,
        streamQuality: streamQuality ?? this.streamQuality,
        maxSizeGb: maxSizeGb ?? this.maxSizeGb,
        maxHeight: maxHeight ?? this.maxHeight,
        resolverSort: resolverSort ?? this.resolverSort,
        torrentEnabled: torrentEnabled ?? this.torrentEnabled,
        torrentAcknowledged: torrentAcknowledged ?? this.torrentAcknowledged,
        torrentMinSeeders: torrentMinSeeders ?? this.torrentMinSeeders,
        torrentSort: torrentSort ?? this.torrentSort,
        torrentScope: torrentScope ?? this.torrentScope,
        navHaptics: navHaptics ?? this.navHaptics,
        highRefreshRate: highRefreshRate ?? this.highRefreshRate,
        localDecodeMode: localDecodeMode ?? this.localDecodeMode,
        localVideoEngine: localVideoEngine ?? this.localVideoEngine,
        skipIntro: skipIntro ?? this.skipIntro,
        skipRecap: skipRecap ?? this.skipRecap,
        skipCredits: skipCredits ?? this.skipCredits,
        skipPreview: skipPreview ?? this.skipPreview,
        customDnsProvider: customDnsProvider ?? this.customDnsProvider,
        reducedAnimations: reducedAnimations ?? this.reducedAnimations,
        showPlayerDebugInfo: showPlayerDebugInfo ?? this.showPlayerDebugInfo,
      );

  /// The rank gates for the `Auto` source, built from the user's choices.
  ///
  /// Lives here rather than in `core/debrid/` so `play_sources.dart` stays free
  /// of debrid imports; the debrid layer accepts a `RankOptions` and nothing
  /// else from settings.
  RankOptionsView get rankOptions => RankOptionsView(
        maxSizeGb: maxSizeGb,
        maxHeight: maxHeight,
      );

  /// The player's own server picker writes the preference for that source only
  /// (`preferred_server` / `preferred_vidcore_server` are separate keys).
  PlaybackSettings withServer(PlaySource source, String serverName) =>
      source == PlaySource.vidcore
          ? copyWith(preferredVidcoreServer: serverName)
          : copyWith(preferredServer: serverName);

  PlaybackSettings withSubtitleLang(String lang) =>
      copyWith(subtitleLang: lang);
}

/// Mirror of `debrid.RankOptions` for the settings layer. Kept as a tiny value
/// type so `PlaybackSettings` does not need to import the debrid library.
class RankOptionsView {
  const RankOptionsView({required this.maxSizeGb, required this.maxHeight});

  final int maxSizeGb;
  final int maxHeight;
}

