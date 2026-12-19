/// Per-source enable/order for the scraper registry.
///
/// The registry fans out across every enabled source, so a dead source costs
/// time on every title. These settings are the kill switch: disable a source
/// once and it never runs again until re-enabled. Order decides which sources
/// are tried first when the picker is under time pressure.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/settings_service.dart';
import 'scrapers/bigbang_scraper.dart';
import 'scrapers/braflix_scraper.dart';
import 'scrapers/castle_scraper.dart';
import 'scrapers/cinemaarmy_scraper.dart';
import 'scrapers/cinejoy_scraper.dart';
import 'scrapers/cinebros_scraper.dart';
import 'scrapers/cinemaos_scraper.dart';
import 'scrapers/cinelite_scraper.dart';
import 'scrapers/cno_scraper.dart';
import 'scrapers/embed_resolve_scraper.dart';
import 'scrapers/framex_scraper.dart';
import 'scrapers/fsonline_scraper.dart';
import 'scrapers/hexa_scraper.dart';
import 'scrapers/lmscript_scraper.dart';
import 'scrapers/lookmovie_scraper.dart';
import 'scrapers/meowtv_scraper.dart';
import 'scrapers/moviebox_scraper.dart';
import 'scrapers/movy_scraper.dart';
import 'scrapers/netplayz_scraper.dart';
import 'scrapers/one11477_scraper.dart';
import 'scrapers/purstream_scraper.dart';
import 'scrapers/rivestream_scraper.dart';
import 'scrapers/stream_scraper.dart';
import 'scrapers/threeyedraven_scraper.dart';
import 'scrapers/thugtv_scraper.dart';
import 'scrapers/trendimovies_scraper.dart';
import 'scrapers/vidapi_scraper.dart';
import 'scrapers/vidbolt_scraper.dart';
import 'scrapers/vidcore_family.dart';
import 'scrapers/vidlux_scraper.dart';
import 'scrapers/vidlink_scraper.dart';
import 'scrapers/vidly_scraper.dart';
import 'scrapers/vidqueen_scraper.dart';
import 'scrapers/cinesrc_scraper.dart';
import 'scrapers/mapple_scraper.dart';
import 'scrapers/torrentio_scraper.dart';
import 'scrapers/vidspark_scraper.dart';
import 'scrapers/vidvault_scraper.dart';
import 'scrapers/vidzee_scraper.dart';
import 'scrapers/vixsrc_scraper.dart';
import 'scrapers/watchout_scraper.dart';
import 'scrapers/willow_scraper.dart';
import 'scrapers/yastream_scraper.dart';

/// Canonical id → factory. Every scraper that wants a menu row registers here;
/// the registry builds from [SourceSettings] filtered through this map, so an
/// unknown id in stored prefs can never crash a build.
final Map<String, StreamScraper Function()> kScraperFactories = {
  'embed': EmbedResolveScraper.new,
  'movy': MovyScraper.new,
  'cno': CnoScraper.new,
  'vidup': VidupScraper.new,
  '111477': One11477Scraper.new,
  'vidlink': VidlinkScraper.new,
  'vidbolt': VidboltScraper.new,
  'rivestream': RiveStreamScraper.new,
  'purstream': PurstreamScraper.new,
  'vixsrc': VixsrcScraper.new,
  'castle': CastleScraper.new,
  'netplayz': NetplayzScraper.new,
  'vidcore': VidcoreScraper.new,
  'vidlux': VidluxScraper.new,
  'vidly': VidlyScraper.new,
  'meowtv': MeowtvScraper.new,
  'cinemaarmy': CinemaarmyScraper.new,
  'yastream': YastreamScraper.new,
  'lookmovie': LookmovieScraper.new,
  'cinebros': CinebrosScraper.new,
  'thugtv': ThugtvScraper.new,
  'framex': FramexScraper.new,
  'lmscript': LmscriptScraper.new,
  'vidqueen': VidqueenScraper.new,
  'watchout': WatchoutScraper.new,
  'vidspark': VidsparkScraper.new,
  'willow': WillowScraper.new,
  'trendimovies': TrendimoviesScraper.new,
  'vidvault': VidvaultScraper.new,
  'braflix': BraflixScraper.new,
  'moviebox': MovieboxScraper.new,
  'fsonline': FsonlineScraper.new,
  'threeyedraven': ThreeEyedRavenScraper.new,
  'vidzee': VidzeeScraper.new,
  'hexa': HexaScraper.new,
  'vidapi': VidApiScraper.new,
  'torrentio': TorrentioScraper.new,
  'cinesrc': CinesrcScraper.new,
  'mapple': MappleScraper.new,
  'cinejoy': CinejoyScraper.new,
  'cinemaos': CinemaosScraper.new,
  'cinelite': CineliteScraper.new,
  'bigbang': BigBangScraper.new,
};

/// Default source order, aligned to embed-server's fetching list.
///
/// embed-server `mode=all` / `mode=first` walk order is
/// `[...ANIME_LANE (anime titles only), ...FAST_TIER, ...rest]`, where `rest`
/// keeps registry order minus `FAST_TIER` minus `ANIME_LANE`. `FAST_TIER`,
/// `sources`, `ANIME_LANE` come from `embed-server/src/registry.ts`. Snapshot
/// of `GET /api/sources` + `FAST_TIER` (43 embed sources, 2026-12).
///
/// - Embed ids with no Flutter scraper are skipped (`febbox`, `miruro`, ...);
///   `miruro` is embed's anime-only `ANIME_LANE`. `cinejoy` heads `FAST_TIER`.
/// - `cinejoy` is implemented natively (`cinejoy_scraper.dart`) and first.
/// - Name differences kept (no renames; renaming would drop saved prefs):
///   `framex` = embed `framextv`, `threeyedraven` = embed `3eyedraven`.
/// - App-only scrapers not in embed's list are appended at the end in canonical
///   order (`vidapi`, extras); they don't displace embed-ranked ids. Every id
///   needs a `kScraperFactories` entry.
///
/// Existing installs keep a user-saved order (`SourceSettings` merges stored
/// ids first, appends new ids in canonical order); `reset()` restores this.
List<String> get kCanonicalScraperOrder => const [
  // Hosted embed-server resolve (whole server walk, relay URLs). Its rows
  // carry per-provider ids, so this position only matters for unstamped
  // rows; it heads the list because it is the aggregate of the rest.
  'embed',
  'cinejoy',
  'framex',
  'movy',
  'mapple',
  'cinemaarmy',
  'lmscript',
  'vidvault',
  'moviebox',
  'cinebros',
  // Dec-2026 fast four, served by the hosted embed resolve (no local
  // factory — their rows arrive stamped with these ids).
  'vidrock',
  'cyneva',
  'play4u',
  'movenerds',
  'cinemaos',
  'cinelite',
  'bigbang',
  'cno',
  'vidup',
  '111477',
  'vidlink',
  'vidbolt',
  'thugtv',
  'vidqueen',
  'watchout',
  'vidspark',
  'meowtv',
  'rivestream',
  'threeyedraven',
  'vidlux',
  'vidly',
  'purstream',
  'castle',
  'netplayz',
  'fsonline',
  'vidzee',
  'yastream',
  'lookmovie',
  'vidcore',
  'willow',
  'trendimovies',
  'torrentio',
  'braflix',
  'vixsrc',
  'hexa',
  'cinesrc',
  // Anime-lane addition via hosted embed resolve (self-gated server-side).
  'anizone',
  'vidapi',
];

class SourceSettings {
  const SourceSettings({required this.order, required this.disabled});

  /// Full ordering (canonical ids only).
  final List<String> order;

  /// Ids the user switched off.
  final Set<String> disabled;

  /// Ids to actually run, in order, restricted to ids with factories.
  List<String> enabledIds(Map<String, StreamScraper Function()> factories) => [
    for (final id in order)
      if (!disabled.contains(id) && factories.containsKey(id)) id,
  ];

  SourceSettings copyWith({List<String>? order, Set<String>? disabled}) =>
      SourceSettings(
        order: order ?? this.order,
        disabled: disabled ?? this.disabled,
      );
}

class SourceSettingsNotifier extends Notifier<SourceSettings> {
  @override
  SourceSettings build() {
    final service = ref.watch(settingsServiceProvider);
    final stored = service.scraperOrder();
    final canonical = kCanonicalScraperOrder;
    final order = [
      // Stored order first (minus ids that no longer exist),
      for (final id in stored)
        if (canonical.contains(id)) id,
      // then any new ids appended in canonical position.
      for (final id in canonical)
        if (!stored.contains(id)) id,
    ];
    final disabled = {
      for (final id in canonical)
        if (!service.isScraperEnabled(id)) id,
    };
    return SourceSettings(order: order, disabled: disabled);
  }

  Future<void> _persist() async {
    final service = ref.read(settingsServiceProvider);
    await service.setScraperOrder(state.order);
    for (final id in kCanonicalScraperOrder) {
      await service.setScraperEnabled(id, !state.disabled.contains(id));
    }
  }

  Future<void> setEnabled(String id, bool enabled) async {
    final disabled = Set<String>.of(state.disabled);
    if (enabled) {
      disabled.remove(id);
    } else {
      disabled.add(id);
    }
    state = state.copyWith(disabled: disabled);
    await _persist();
  }

  Future<void> move(String id, int delta) async {
    final order = List<String>.of(state.order);
    final i = order.indexOf(id);
    final j = (i + delta).clamp(0, order.length - 1);
    if (i < 0 || i == j) return;
    order.removeAt(i);
    order.insert(j, id);
    state = state.copyWith(order: order);
    await _persist();
  }

  Future<void> reset() async {
    state = SourceSettings(
      order: List<String>.of(kCanonicalScraperOrder),
      disabled: const {},
    );
    await _persist();
  }
}

final sourceSettingsProvider =
    NotifierProvider<SourceSettingsNotifier, SourceSettings>(
      SourceSettingsNotifier.new,
    );
