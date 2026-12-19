/// Riverpod wiring — the DI graph that replaces Hilt's `AppModule`.
library;

import '../data/download/hosts/filesdl_resolver.dart';
import '../data/download/hosts/hubcloud_resolver.dart';
import '../data/download/makima_client.dart';
import '../data/download/makima_decryptor.dart';
import '../data/download/mirror_download_source.dart';
import '../data/download/resolver_download_source.dart';
import '../data/download/vidvault_client.dart';
import '../data/models/download_item.dart';
import '../services/download_coordinator.dart';
import '../services/download_service.dart';
import '../services/episode_progress_service.dart';
import '../services/http_download_manager.dart';
import '../features/downloads/mirror_loader_dialog.dart';
import '../services/torrent_download_manager.dart';

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db/app_db.dart';
import '../data/models/tmdb_models.dart';
import '../data/repo/catalog_source.dart';
import '../data/repo/movie_repo.dart';
import '../data/sync/sync_payloads.dart';
import '../data/sync/sync_service.dart';
import '../data/scrapers/hls_expander.dart';
import '../data/source_settings.dart';
import '../data/scrapers/source_probe.dart';
import '../data/scrapers/stream_scraper.dart';
import '../data/tmdb_api.dart';
import '../services/introdb/introdb_client.dart';
import 'auth_service.dart';
import 'debrid/resolver_client.dart';
import 'debrid/resolver_gate.dart';
import 'debrid/source_config.dart';
import 'play_sources.dart';
import 'settings_service.dart';
import 'tv_abi.dart';
import 'tv_platform.dart';

final appDbProvider = Provider<AppDb>((ref) {
  final db = AppDb();
  ref.onDispose(db.close);
  return db;
});

final tmdbApiProvider = Provider<TmdbApi>(
  (ref) => TmdbApi(TmdbApi.createDio()),
);

/// Singleton client for TheIntroDB API v4 (`GET /v4/media`), holding an
/// in-memory session cache of episode/movie skip segments.
final introDbClientProvider = Provider<IntroDbClient>((ref) => IntroDbClient());

/// Phone or TV. Resolved once in `main()` (a single MethodChannel round trip)
/// and overridden into the root scope, so no widget re-probes the platform.
///
/// Defaults to [FormFactor.phone]: a build without the override — a widget
/// test, a desktop run — must behave exactly like the shipping phone app.
final formFactorProvider = Provider<FormFactor>((ref) => FormFactor.phone);

/// The device's primary ABI, resolved once in `main()` from the `tmovies/tv`
/// channel. Empty means "unknown" (tests, desktop); callers must treat that as
/// unsupported rather than assume arm64.
final deviceAbiProvider = Provider<String>((ref) => '');

/// True only when the ABI is *known* and cannot run the vendored TorrServer
/// binary. Unknown (tests, desktop, an older APK without the abi method) is
/// deliberately not treated as blocked, so nothing changes where the answer is
/// simply missing.
final torrentEngineBlockedProvider = Provider<bool>((ref) {
  final abi = ref.watch(deviceAbiProvider);
  return abi.isNotEmpty && !torrentEngineSupported(abi);
});

/// Shorthand for the `isTv` guards: `ref.watch(isTvProvider)`.
final isTvProvider = Provider<bool>(
  (ref) => ref.watch(formFactorProvider) == FormFactor.tv,
);

/// Provider scrapers, the way PlayTorrio runs them: every scraper is its own
/// source, they are fanned out together and their results merged. Built from
/// [SourceSettings] so sources can be disabled/reordered in Settings; adding
/// another scraper is a class plus a [kScraperFactories] entry.
final scraperRegistryProvider = Provider<ScraperRegistry>((ref) {
  final settings = ref.watch(sourceSettingsProvider);
  final ids = settings.enabledIds(kScraperFactories);
  return ScraperRegistry([
    for (final id in ids) kScraperFactories[id]!(),
  ], fetchOrder: kCanonicalScraperOrder);
});

/// Splits HLS masters into one candidate per rendition, the way PlayTorrio
/// lists 1080p/720p/MULTI as separate rows.
final hlsExpanderProvider = Provider<HlsExpander>((ref) => HlsExpander());

/// Checks whether a scraped URL actually answers before it is offered in the
/// server selector.
final sourceProbeProvider = Provider<SourceProbe>((ref) => SourceProbe());

/// Per-title logo art, one lookup per title per session. Landscape cards read
/// this to label the artwork the way Netflix does instead of printing text on
/// top of the still.
final titleLogoProvider =
    FutureProvider.family<String?, ({String type, int id})>(
      (ref, key) => ref.watch(tmdbApiProvider).getTitleLogo(key.type, key.id),
    );

/// Textless vertical poster for the Home Billboard (prevents double titles
/// when overlaid with TitleLogo).
final cleanPosterProvider =
    FutureProvider.family<String?, ({String type, int id})>(
      (ref, key) => ref.watch(tmdbApiProvider).getCleanPoster(key.type, key.id),
    );

/// Null when Firebase could not start (no config / no network) — the app then
/// behaves exactly as it did before P3, as the local `guest`.
final authServiceProvider = Provider<AuthService?>(
  (ref) => AuthService.tryCreate(),
);

final authStateProvider = StreamProvider<AuthState>((ref) {
  final auth = ref.watch(authServiceProvider);
  if (auth == null) return Stream<AuthState>.value(AuthState.signedOut);
  return auth.authStateChanges();
});

/// The real cloud client, created regardless of session. Whether it is *used*
/// is decided by [syncForWritesProvider] and [ownerIdProvider].
final episodeProgressServiceProvider = Provider<EpisodeProgressService>((ref) {
  final settings = ref.watch(settingsServiceProvider);
  final service = EpisodeProgressService(settings.prefs);
  ref.onDispose(service.dispose);
  return service;
});

final episodeProgressMapProvider =
    StreamProvider.family<
      Map<int, double>,
      ({String profileId, int tmdbId, int season})
    >((ref, arg) async* {
      final service = ref.watch(episodeProgressServiceProvider);
      yield service.getSeasonFractions(
        profileId: arg.profileId,
        tmdbId: arg.tmdbId,
        season: arg.season,
      );
      await for (final up in service.updates) {
        if (up.tmdbId == arg.tmdbId && up.season == arg.season) {
          yield service.getSeasonFractions(
            profileId: arg.profileId,
            tmdbId: arg.tmdbId,
            season: arg.season,
          );
        }
      }
    });

final cloudSyncProvider = Provider<SyncService>((ref) {
  if (ref.watch(authServiceProvider) == null) return NoopSyncService();
  return FirebaseSyncService(
    db: ref.watch(appDbProvider),
    api: ref.watch(tmdbApiProvider),
    settings: ref.watch(settingsServiceProvider),
    episodeProgressService: ref.watch(episodeProgressServiceProvider),
  );
});

/// Sync reaches the repository only for a signed-in, non-anonymous session
/// (see the deviation note in `auth_service.dart`).
final syncForWritesProvider = Provider<SyncService?>((ref) {
  final state = ref.watch(authStateProvider).value;
  if (state == null || !state.canSync) return null;
  return ref.watch(cloudSyncProvider);
});

final movieRepoProvider = Provider<MovieRepository>(
  (ref) => MovieRepository(
    ref.watch(tmdbApiProvider),
    ref.watch(appDbProvider),
    ref.watch(syncForWritesProvider),
    ref.watch(episodeProgressServiceProvider),
  ),
);

/// What the catalog screens consume. Same object as [movieRepoProvider] in the
/// app, but overridable in tests so Search/Discover can be pumped against a fake
/// without Dio or Drift.
final catalogSourceProvider = Provider<CatalogSource>(
  (ref) => ref.watch(movieRepoProvider),
);

/// Owner id for local rows: the signed-in uid, else `guest`.
/// Kotlin parity via [ownerIdForUser]: an anonymous session is the shared
/// `admin` bucket, not the raw anonymous uid.
final ownerIdProvider = Provider<String>((ref) {
  final state = ref.watch(authStateProvider).value;
  if (state == null || state.uid == null) return 'guest';
  return ownerIdForUser(uid: state.uid, isAnonymous: state.isAnonymous) ??
      'guest';
});

/// The active profile. A notifier rather than a plain Provider because both the
/// cloud pull and the Profiles screen change it at runtime.
class ProfileIdNotifier extends Notifier<String> {
  @override
  String build() => ref.watch(settingsServiceProvider).profileId;

  void set(String id) => state = id;
}

final profileIdProvider = NotifierProvider<ProfileIdNotifier, String>(
  ProfileIdNotifier.new,
);

/// Playback settings as mutable state: changing one rebuilds the player URL.
/// (Riverpod 3 removed `StateProvider`, so this is an explicit notifier.)
class PlaybackSettingsNotifier extends Notifier<PlaybackSettings> {
  @override
  PlaybackSettings build() => ref.watch(settingsServiceProvider).playback;

  void set(PlaybackSettings next) => state = next;
}

final playbackSettingsProvider =
    NotifierProvider<PlaybackSettingsNotifier, PlaybackSettings>(
      PlaybackSettingsNotifier.new,
    );

/// Remote config for the debrid resolver (`playtorrio/source_config`), read
/// once per app run and cached in memory. Degrades to
/// [SourceConfig.defaults] on any failure — this is tuning, not function, so it
/// must never be able to break playback.
final sourceConfigProvider = FutureProvider<SourceConfig>(
  (ref) => SourceConfigService(ref: _sourceConfigRef).load(),
);

/// Null unless Firebase initialised, in which case remote config is skipped
/// entirely and the compiled-in defaults apply.
final DatabaseReference? _sourceConfigRef = _firebaseDbRefOrNull();

DatabaseReference? _firebaseDbRefOrNull() {
  try {
    return FirebaseDatabase.instance.ref();
  } catch (_) {
    // Firebase not initialised (no config, or init failed) — stay on defaults.
    return null;
  }
}

final resolverClientProvider = Provider<ResolverClient>(
  (ref) => ResolverClient(),
);

/// One gate for the whole app: it owns the TTL cache, the single-flight map and
/// the inter-request spacing, all of which only make sense as singletons. Sharing
/// across the player and the source picker is the point — otherwise two screens
/// would each spend their own rate-limit budget.
final resolverGateProvider = Provider<ResolverGate>((ref) {
  final gate = ResolverGate(client: ref.watch(resolverClientProvider));
  ref.onDispose(gate.dispose);
  return gate;
});

final continueWatchingProvider = StreamProvider<List<ContinueWatchingData>>(
  (ref) => ref
      .watch(movieRepoProvider)
      .getContinueWatching(
        ref.watch(profileIdProvider),
        ref.watch(ownerIdProvider),
      ),
);

final watchlistProvider = StreamProvider<List<WatchlistItem>>(
  (ref) => ref
      .watch(movieRepoProvider)
      .getWatchlist(ref.watch(profileIdProvider), ref.watch(ownerIdProvider)),
);

/// Profiles for the current owner (the local mirror of `profiles/{uid}`).
final profilesProvider = StreamProvider<List<Profile>>(
  (ref) => ref.watch(movieRepoProvider).getProfiles(ref.watch(ownerIdProvider)),
);

/// Home content — the four parallel TMDB calls from `HomeViewModel.loadContent()`.
class HomeContent {
  HomeContent({
    required this.heroItems,
    required this.trending,
    required this.topRatedMovies,
    required this.popularTv,
    required this.scifiTv,
  });

  final List<TmdbItem> heroItems;
  final List<TmdbItem> trending;
  final List<TmdbItem> topRatedMovies;
  final List<TmdbItem> popularTv;
  final List<TmdbItem> scifiTv;
}

final homeContentProvider = FutureProvider<HomeContent>((ref) async {
  final repo = ref.watch(movieRepoProvider);
  // Same four calls, issued together (Kotlin: async/awaitAll on Dispatchers.IO).
  final results = await Future.wait([
    repo.getTrending(),
    repo.getTopRatedMovies(),
    repo.getPopularTv(),
    repo.getDiscoverTv(genres: '10759'), // "Sci-Fi & Fantasy" row
  ]);
  final trending = results[0].results;
  return HomeContent(
    heroItems: trending.take(5).toList(),
    trending: trending.take(15).toList(),
    topRatedMovies: results[1].results.take(15).toList(),
    popularTv: results[2].results.take(15).toList(),
    scifiTv: results[3].results.take(15).toList(),
  );
});

final downloadServiceProvider = Provider<DownloadService>((ref) {
  final settings = ref.watch(settingsServiceProvider);
  final service = DownloadService(settings.prefs);
  ref.onDispose(service.dispose);
  return service;
});

final downloadsProvider = StreamProvider<List<DownloadedItem>>((ref) {
  return ref.watch(downloadServiceProvider).downloadsStream;
});

final torrentDownloadManagerProvider = Provider<TorrentDownloadManager>((ref) {
  final downloadService = ref.watch(downloadServiceProvider);
  final manager = TorrentDownloadManager(downloadService: downloadService);
  ref.onDispose(manager.dispose);
  return manager;
});

/// Direct-download host. Base URL comes from the same remote config as the
/// resolver so a dead domain is a config change, not a release.
///
/// Deliberately `read` + `listen`, not `watch`: rebuilding this provider when
/// the remote config lands would recreate [HttpDownloadManager] and cancel any
/// transfer that started in the first seconds of the session.
final vidvaultClientProvider = Provider<VidVaultClient>((ref) {
  final initial =
      ref.read(sourceConfigProvider).asData?.value ?? SourceConfig.defaults;
  final client = VidVaultClient(baseUrl: initial.vidvaultBaseUrl);
  ref.listen(sourceConfigProvider, (previous, next) {
    final config = next.asData?.value;
    if (config != null) client.setBaseUrl(config.vidvaultBaseUrl);
  });
  return client;
});

/// Raw resolver releases, for the 111477 tab. Shares the player's rate-limit
/// gate, single-flight and TTL cache, but asks for unranked streams.
final resolverDownloadSourceProvider = Provider<ResolverDownloadSource>((ref) {
  return ResolverDownloadSource(
    gate: ref.watch(resolverGateProvider),
    config: () => ref.read(sourceConfigProvider.future),
  );
});

/// Decrypts the 1shows mirror list with the site's own WASM inside a hidden
/// local WebView. The mirror loader dialog attaches the controller.
final makimaDecryptorProvider = Provider<WebViewMakimaDecryptor>(
  (ref) => WebViewMakimaDecryptor(),
);

final makimaClientProvider = Provider<MakimaClient>((ref) {
  return MakimaClient(decryptor: ref.watch(makimaDecryptorProvider));
});

/// External mirrors limited to hosts with verified resolvers. Unsupported
/// hosts (4KHDHub/greenmotors, FilesDL drive, MoonDL, TakeFile, GoodStream) are
/// omitted entirely.
final mirrorDownloadSourceProvider = Provider<MirrorDownloadSource>((ref) {
  return MirrorDownloadSource(
    client: ref.watch(makimaClientProvider),
    resolvers: [HubCloudResolver(), FilesDlCloudResolver()],
  );
});

/// The WebView dialog that loads the mirror list. Injectable so widget tests do
/// not need a platform WebView.
final mirrorListLoaderProvider = Provider<MirrorListLoader>((ref) {
  return (context, tmdbId, itemType, season, episode) {
    return showMirrorLoaderDialog(
      context: context,
      itemId: tmdbId,
      itemType: itemType,
      season: season,
      episode: episode,
    );
  };
});

final httpDownloadManagerProvider = Provider<HttpDownloadManager>((ref) {
  final downloadService = ref.watch(downloadServiceProvider);
  final vidvault = ref.watch(vidvaultClientProvider);
  final resolverSource = ref.watch(resolverDownloadSourceProvider);
  final manager = HttpDownloadManager(
    downloadService: downloadService,
    client: vidvault,
    reResolve: (item) async {
      if (item.sourceProvider == '111477') {
        return resolverSource.refreshUrl(item);
      }
      if (item.sourceProvider == null || item.sourceProvider == 'vidvault') {
        final uri = await vidvault.resolveDownloadUrl(
          tmdbId: item.tmdbId,
          type: item.mediaType,
          quality: item.quality ?? '1080p',
          season: item.season,
          episode: item.episode,
        );
        return uri.toString();
      }
      // Mirror hosts hand out short-lived signed URLs; re-pick the row instead.
      return null;
    },
  );
  ref.onDispose(manager.dispose);
  return manager;
});

/// One façade for the Downloads UI and the one-copy gate.
final downloadCoordinatorProvider = Provider<DownloadCoordinator>((ref) {
  return DownloadCoordinator(
    downloadService: ref.watch(downloadServiceProvider),
    torrent: ref.watch(torrentDownloadManagerProvider),
    http: ref.watch(httpDownloadManagerProvider),
  );
});
