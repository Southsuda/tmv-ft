/// Live TV controller.
///
/// Ported in substance from PlayTorrio V3's `IptvController`, but rebuilt on
/// Riverpod rather than carried over as a `ChangeNotifier` singleton — this app's
/// state layer is Riverpod, and the upstream shape would have been the only
/// `ChangeNotifier` in the codebase. The state machine survives the translation:
/// the same view enum, the same scan-token cancellation, the same favourites-
/// first ordering, the same EPG and alive-snapshot caches.
///
/// The one behaviour worth calling out is the scan token. Scanning a portal's
/// live catalogue takes tens of seconds, so the user will start, cancel and start
/// again. Every long operation captures a token on entry and checks it after
/// every `await`; a stale token drops its result instead of writing into state
/// the user has already navigated away from.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/iptv/iptv_models.dart';
import '../../models/iptv/m3u_models.dart';
import '../../services/iptv/cloud_vault.dart';
import '../../services/iptv/hardcoded_channels.dart';
import '../../services/iptv/iptv_network.dart';
import '../../services/iptv/iptv_scraper.dart';
import '../../services/iptv/iptv_storage.dart';
import '../../services/iptv/m3u_parser.dart';

/// One scraper for the app. It owns the Cloud Vault cache and the Reddit OAuth
/// token, both of which are only meaningful once per process.
final iptvScraperProvider = Provider<IptvScraper>((ref) => IptvScraper());

final iptvClientProvider = Provider<IptvClient>((ref) => IptvClient());

final iptvAliveCheckerProvider =
    Provider<IptvAliveChecker>((ref) => IptvAliveChecker());

final iptvControllerProvider =
    NotifierProvider<IptvController, IptvState>(IptvController.new);

/// Screens, as a state machine rather than a route stack, so Back is one enum
/// transition and cannot desynchronise from the actual navigation.
enum IptvView {
  home,
  channelsHub,
  channelResults,
  portalList,
  sectionPick,
  browser,
  episodeList,
  m3uPlaylists,
}

class IptvState {
  const IptvState({
    this.view = IptvView.home,
    this.verified = const [],
    this.isScraping = false,
    this.statusText = '',
    this.canGetMore = false,
    this.scrapeSource = IptvCatalogSource.cloudVault,
    this.activePortal,
    this.activeSection,
    this.activeSeries,
    this.isLoading = false,
    this.categories = const [],
    this.streams = const [],
    this.episodes = const [],
    this.error,
    this.selectedCategoryId,
    this.search = '',
    this.activeChannel,
    this.channelResults = const [],
    this.channelIsRunning = false,
    this.channelStatus = '',
    this.aliveStreamIds = const {},
    this.isCheckingAlive = false,
    this.aliveChecked = 0,
    this.aliveTotal = 0,
    this.playlists = const [],
    this.favouritePortalKeys = const {},
    this.favouriteHitUrls = const {},
  });

  final IptvView view;

  final List<VerifiedPortal> verified;
  final bool isScraping;
  final String statusText;
  final bool canGetMore;
  final IptvCatalogSource scrapeSource;

  final VerifiedPortal? activePortal;
  final IptvSection? activeSection;
  final IptvSeriesState? activeSeries;

  final bool isLoading;
  final List<IptvCategory> categories;
  final List<IptvStream> streams;
  final List<IptvEpisode> episodes;
  final String? error;
  final String? selectedCategoryId;
  final String search;

  final HardcodedChannel? activeChannel;
  final List<ChannelHit> channelResults;
  final bool channelIsRunning;
  final String channelStatus;

  /// Stream ids confirmed alive in the active portal's live section.
  final Set<String> aliveStreamIds;
  final bool isCheckingAlive;
  final int aliveChecked;
  final int aliveTotal;

  final List<M3uPlaylist> playlists;
  final Set<String> favouritePortalKeys;

  /// Favourited stream URLs for the active channel.
  final Set<String> favouriteHitUrls;

  IptvState copyWith({
    IptvView? view,
    List<VerifiedPortal>? verified,
    bool? isScraping,
    String? statusText,
    bool? canGetMore,
    IptvCatalogSource? scrapeSource,
    VerifiedPortal? activePortal,
    bool clearPortal = false,
    IptvSection? activeSection,
    bool clearSection = false,
    IptvSeriesState? activeSeries,
    bool clearSeries = false,
    bool? isLoading,
    List<IptvCategory>? categories,
    List<IptvStream>? streams,
    List<IptvEpisode>? episodes,
    String? error,
    bool clearError = false,
    String? selectedCategoryId,
    String? search,
    HardcodedChannel? activeChannel,
    bool clearChannel = false,
    List<ChannelHit>? channelResults,
    bool? channelIsRunning,
    String? channelStatus,
    Set<String>? aliveStreamIds,
    bool? isCheckingAlive,
    int? aliveChecked,
    int? aliveTotal,
    List<M3uPlaylist>? playlists,
    Set<String>? favouritePortalKeys,
    Set<String>? favouriteHitUrls,
  }) =>
      IptvState(
        view: view ?? this.view,
        verified: verified ?? this.verified,
        isScraping: isScraping ?? this.isScraping,
        statusText: statusText ?? this.statusText,
        canGetMore: canGetMore ?? this.canGetMore,
        scrapeSource: scrapeSource ?? this.scrapeSource,
        activePortal: clearPortal ? null : (activePortal ?? this.activePortal),
        activeSection:
            clearSection ? null : (activeSection ?? this.activeSection),
        activeSeries: clearSeries ? null : (activeSeries ?? this.activeSeries),
        isLoading: isLoading ?? this.isLoading,
        categories: categories ?? this.categories,
        streams: streams ?? this.streams,
        episodes: episodes ?? this.episodes,
        error: clearError ? null : (error ?? this.error),
        selectedCategoryId: selectedCategoryId ?? this.selectedCategoryId,
        search: search ?? this.search,
        activeChannel:
            clearChannel ? null : (activeChannel ?? this.activeChannel),
        channelResults: channelResults ?? this.channelResults,
        channelIsRunning: channelIsRunning ?? this.channelIsRunning,
        channelStatus: channelStatus ?? this.channelStatus,
        aliveStreamIds: aliveStreamIds ?? this.aliveStreamIds,
        isCheckingAlive: isCheckingAlive ?? this.isCheckingAlive,
        aliveChecked: aliveChecked ?? this.aliveChecked,
        aliveTotal: aliveTotal ?? this.aliveTotal,
        playlists: playlists ?? this.playlists,
        favouritePortalKeys: favouritePortalKeys ?? this.favouritePortalKeys,
        favouriteHitUrls: favouriteHitUrls ?? this.favouriteHitUrls,
      );
}

/// The series being browsed, kept as one value so the browser and episode-list
/// views agree on it.
class IptvSeriesState {
  const IptvSeriesState(this.stream);
  final IptvStream stream;
}

class IptvController extends Notifier<IptvState> {
  /// Live portals to collect per press. The browser tool used 5; this is the
  /// same order of magnitude and the verifier stops the moment it is reached.
  static const int targetAlive = 5;

  /// Page cap per press so one runaway scrape cannot hold the screen.
  static const int maxPagesPerPress = 40;

  IptvStore get _store => ref.read(iptvStoreProvider);
  IptvScraper get _scraper => ref.read(iptvScraperProvider);
  IptvClient get _client => ref.read(iptvClientProvider);
  IptvAliveChecker get _checker => ref.read(iptvAliveCheckerProvider);

  /// Non-state bookkeeping. Kept out of [IptvState] because it is not UI state:
  /// changing any of it must not rebuild a widget.
  final Set<String> _verifiedKeys = {};
  final Set<String> _attemptedKeys = {};
  final List<IptvPortal> _pending = [];
  final Set<String> _pendingKeys = {};
  String? _scrapeAfter;

  final Map<String, Future<List<EpgEntry>>> _epgCache = {};

  /// Bumped on every channel scan; see the class docs.
  int _channelScanToken = 0;
  bool _channelCancel = false;

  /// Loads synchronously in [build] rather than in an async `_init()`.
///
/// The first version kicked off `unawaited(_init())` and returned
/// `const IptvState()`. That is broken: every read in `_init` is synchronous
/// (SharedPreferences is already cached — `IptvStore.create()` awaits
/// `getInstance()` in `main`), so the whole body ran to completion *inside*
/// `build`, assigning the loaded portals to `state`… which the subsequent
/// `return const IptvState()` immediately overwrote. Symptom: portals harvested
/// fine, wrote correctly to disk, and the list came back empty after every cold
/// start. Returning the loaded state directly removes the race entirely.
  @override
  IptvState build() {
    final store = _store;
    final favourites = store.loadFavouritePortals();
    final stored = store.loadPortals();
    IptvScraper.seenPastes
      ..clear()
      ..addAll(store.loadSeenPastes());

    for (final v in stored) {
      _verifiedKeys.add(v.credKey);
    }

    return IptvState(
      verified: _favouritesFirst(stored, favourites),
      favouritePortalKeys: favourites,
      playlists: store.loadPlaylists(),
      scrapeSource: store.loadCatalogSource(),
    );
  }

  List<VerifiedPortal> _favouritesFirst(
      List<VerifiedPortal> list, Set<String> favourites) {
    final favs = <VerifiedPortal>[];
    final rest = <VerifiedPortal>[];
    for (final v in list) {
      (favourites.contains(v.key) ? favs : rest).add(v);
    }
    return [...favs, ...rest];
  }

  List<VerifiedPortal> get manualVerified =>
      state.verified.where((v) => v.portal.source == 'Manual').toList();

  List<HardcodedChannel> get channels => HardcodedChannels.categories;

  // ── navigation ────────────────────────────────────────────────────────────

  void goHome() => state = state.copyWith(
        view: IptvView.home,
        clearPortal: true,
        clearSection: true,
        clearChannel: true,
        channelResults: const [],
        channelStatus: '',
      );

  void openPortalList() =>
      state = state.copyWith(view: IptvView.portalList);

  void openChannelsHub() =>
      state = state.copyWith(view: IptvView.channelsHub);

  void openPlaylists() => state = state.copyWith(view: IptvView.m3uPlaylists);

  void openSectionPicker(VerifiedPortal portal) => state = state.copyWith(
        view: IptvView.sectionPick,
        activePortal: portal,
        clearSection: true,
      );

  /// Back as an explicit state transition, so it cannot disagree with what is
  /// on screen.
  void back() {
    switch (state.view) {
      case IptvView.home:
        break;
      case IptvView.channelsHub:
      case IptvView.portalList:
      case IptvView.m3uPlaylists:
        goHome();
      case IptvView.channelResults:
        stopChannelScan();
        state = state.copyWith(
          view: IptvView.channelsHub,
          clearChannel: true,
          channelResults: const [],
          channelStatus: '',
        );
      case IptvView.sectionPick:
        state = state.copyWith(
          view: IptvView.portalList,
          clearPortal: true,
        );
      case IptvView.browser:
        state = state.copyWith(
          view: IptvView.sectionPick,
          clearSection: true,
          aliveStreamIds: const {},
        );
      case IptvView.episodeList:
        state = state.copyWith(
          view: IptvView.browser,
          clearSeries: true,
          episodes: const [],
        );
    }
  }

  // ── harvester ─────────────────────────────────────────────────────────────

  void setScrapeSource(IptvCatalogSource source) {
    if (source == state.scrapeSource) return;
    // Switching source invalidates the cursor and the queue, since both are
    // expressed in the source's own cursor language.
    _scrapeAfter = null;
    _pending.clear();
    _pendingKeys.clear();
    state = state.copyWith(
      scrapeSource: source,
      canGetMore: false,
      statusText: '',
    );
    unawaited(_store.saveCatalogSource(source));
  }

  Future<void> scrape() async {
    if (state.isScraping) return;
    state = state.copyWith(
        isScraping: true, statusText: 'Finding live portals...', canGetMore: false);
    await _scrapeAndVerify();
  }

  Future<void> getMore() async {
    if (state.isScraping) return;
    state = state.copyWith(isScraping: true, statusText: 'Searching for more...');
    await _scrapeAndVerify();
  }

  Future<void> _scrapeAndVerify() async {
    final startCount = state.verified.length;
    final newAlive = <VerifiedPortal>[];
    ScrapePage? page;
    var pagesTried = 0;
    var exhausted = false;

    try {
      while (newAlive.length < targetAlive && pagesTried < maxPagesPerPress) {
        while (_pending.isEmpty && pagesTried < maxPagesPerPress) {
          pagesTried++;
          page = await _scraper.scrapePage(
            source: state.scrapeSource,
            after: _scrapeAfter,
            maxResults: 50,
          );
          _scrapeAfter = page.nextAfter;

          for (final p in page.portals) {
            if (_verifiedKeys.contains(p.credKey)) continue;
            if (_attemptedKeys.contains(p.key)) continue;
            if (!_pendingKeys.add(p.credKey)) continue;
            _pending.add(p);
          }
          if (_pending.isEmpty && !page.hasMore) {
            exhausted = true;
            break;
          }
        }

        if (_pending.isEmpty) break;

        final remaining = targetAlive - newAlive.length;
        state = state.copyWith(
          statusText:
              'Verifying ${_pending.length} portal(s), need $remaining more',
        );

        final snapshot = List<IptvPortal>.from(_pending);
        final found = await IptvVerifier(client: _client).verifyUntil(
          portals: snapshot,
          target: remaining,
          onAttempted: (p) {
            _attemptedKeys.add(p.key);
            _pendingKeys.remove(p.credKey);
            _pending.removeWhere((x) => x.credKey == p.credKey);
          },
          onAlive: (v) {
            if (_verifiedKeys.add(v.credKey)) {
              newAlive.add(v);
              state = state.copyWith(
                verified:
                    _favouritesFirst([...state.verified, v], state.favouritePortalKeys),
              );
            }
          },
          onProgress: (checked, total, alive) {
            state = state.copyWith(
              statusText: 'Verifying $checked/$total, alive ${startCount + alive}/'
                  '$targetAlive',
            );
          },
        );

        if (newAlive.length < targetAlive &&
            _pending.isEmpty &&
            !(page?.hasMore ?? false)) {
          exhausted = true;
          break;
        }
        if (found.isEmpty && _pending.isEmpty && pagesTried >= maxPagesPerPress) {
          break;
        }
      }

      if (newAlive.isNotEmpty) {
        await _store.savePortals(state.verified);
      }
      await _persistSeenPastes();

      final got = state.verified.length - startCount;
      final untried = _pending.length;
      final more = _pending.isNotEmpty || (page?.hasMore ?? false);

      state = state.copyWith(
        canGetMore: more,
        statusText: got == 0
            ? (exhausted
                ? 'No live portals found in this source.'
                : (more ? 'No new live portals. Try Get More.' : 'No new live portals.'))
            : 'Found $got new live portal(s)'
                '${exhausted ? ' (source exhausted)' : ''}'
                '${untried > 0 ? ' ($untried more queued)' : ''}',
      );
    } catch (e) {
      state = state.copyWith(statusText: 'Scrape failed: $e');
    } finally {
      state = state.copyWith(isScraping: false);
    }
  }

  Future<void> _persistSeenPastes() =>
      _store.saveSeenPastes(IptvScraper.seenPastes);

  /// Re-check manually-added portals, dropping the dead ones.
  Future<void> reVerifyManual() async {
    final manual = manualVerified;
    if (manual.isEmpty) return;
    state = state.copyWith(isScraping: true, statusText: 'Re-checking portals...');

    final manualKeys = manual.map((v) => v.key).toSet();
    final kept =
        state.verified.where((v) => !manualKeys.contains(v.key)).toList();
    final fresh = <VerifiedPortal>[];
    for (final v in manual) {
      final again = await _client.verify(v.portal);
      if (again != null) fresh.add(again);
    }

    _verifiedKeys
      ..clear()
      ..addAll([...fresh, ...kept].map((v) => v.credKey));

    final merged = _favouritesFirst([...fresh, ...kept], state.favouritePortalKeys);
    state = state.copyWith(
      verified: merged,
      isScraping: false,
      statusText: '${fresh.length} of ${manual.length} manual portals still alive.',
    );
    await _store.savePortals(merged);
  }

  // ── portal management ─────────────────────────────────────────────────────

  Future<bool> addManual({
    required String url,
    required String username,
    required String password,
  }) async {
    final clean = normalizePortalUrl(url);
    if (clean.isEmpty || username.trim().isEmpty || password.trim().isEmpty) {
      state = state.copyWith(error: 'All fields are required.');
      return false;
    }
    final portal = IptvPortal(
      url: clean,
      username: username.trim(),
      password: password.trim(),
      source: 'Manual',
    );
    if (_verifiedKeys.contains(portal.credKey)) {
      state = state.copyWith(error: 'That portal is already in the list.');
      return false;
    }

    state = state.copyWith(error: null, isLoading: true);
    final verified = await _client.verify(portal);
    state = state.copyWith(isLoading: false);

    if (verified == null) {
      state = state.copyWith(
          error: 'Login failed - wrong credentials, or the portal is dead.');
      return false;
    }
    _verifiedKeys.add(verified.credKey);
    final merged = _favouritesFirst([verified, ...state.verified], state.favouritePortalKeys);
    state = state.copyWith(verified: merged);
    await _store.savePortals(merged);
    return true;
  }

  static String normalizePortalUrl(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Future<bool> editPortal({
    required String oldKey,
    required String url,
    required String username,
    required String password,
    String? name,
  }) async {
    final clean = normalizePortalUrl(url);
    if (clean.isEmpty || username.trim().isEmpty || password.trim().isEmpty) {
      state = state.copyWith(error: 'All fields are required.');
      return false;
    }
    final portal = IptvPortal(
      url: clean,
      username: username.trim(),
      password: password.trim(),
      source: 'Manual',
    );

    state = state.copyWith(error: null, isLoading: true);
    final verified = await _client.verify(portal);
    state = state.copyWith(isLoading: false);

    if (verified == null) {
      state = state.copyWith(
          error: 'Login failed - wrong credentials, or the portal is dead.');
      return false;
    }

    final updated = VerifiedPortal(
      portal: verified.portal,
      name: (name != null && name.trim().isNotEmpty)
          ? name.trim()
          : (verified.name.isNotEmpty ? verified.name : clean),
      expiry: verified.expiry,
      maxConnections: verified.maxConnections,
      activeConnections: verified.activeConnections,
      counts: verified.counts,
    );

    final kept = state.verified.where((v) => v.key != oldKey).toList();
    _verifiedKeys
      ..clear()
      ..addAll(kept.map((v) => v.credKey))
      ..add(updated.credKey);

    final favourites = Set<String>.from(state.favouritePortalKeys);
    if (favourites.remove(oldKey)) {
      favourites.add(updated.key);
    }

    final merged = _favouritesFirst([updated, ...kept], favourites);
    state = state.copyWith(verified: merged, favouritePortalKeys: favourites);
    await _store.savePortals(merged);
    await _store.saveFavouritePortals(favourites);
    return true;
  }

  Future<void> deletePortals(Set<String> keys) async {
    final kept = state.verified.where((v) => !keys.contains(v.key)).toList();
    _verifiedKeys
      ..clear()
      ..addAll(kept.map((v) => v.credKey));
    final favourites = state.favouritePortalKeys.difference(keys);
    state = state.copyWith(verified: kept, favouritePortalKeys: favourites);
    await _store.savePortals(kept);
    await _store.saveFavouritePortals(favourites);
  }

  Future<void> deleteAllPortals() async {
    _verifiedKeys.clear();
    _pending.clear();
    _pendingKeys.clear();
    _attemptedKeys.clear();
    state = state.copyWith(verified: const [], canGetMore: false);
    await _store.savePortals(const []);
  }

  Future<void> toggleFavouritePortal(String key) async {
    final favourites = Set<String>.from(state.favouritePortalKeys);
    if (!favourites.remove(key)) favourites.add(key);
    state = state.copyWith(
      favouritePortalKeys: favourites,
      verified: _favouritesFirst(state.verified, favourites),
    );
    await _store.saveFavouritePortals(favourites);
  }

  bool isFavouritePortal(String key) =>
      state.favouritePortalKeys.contains(key);

  /// Import the JSON the standalone browser tool exported.
  ///
  /// That tool's export shape is `{portals: [{url, username, password, expiry,
  /// activeConnections, maxConnections, counts}]}`. Accepting it verbatim is what
  /// retires the side tool instead of orphaning anyone's saved portals.
  Future<({int added, int skipped, int failed, String? error})>
      importFromJson(String contents) async {
    if (state.isScraping) {
      return (added: 0, skipped: 0, failed: 0, error: 'Already importing.');
    }

    List<IptvPortal> candidates;
    try {
      final decoded = jsonDecode(contents);
      final List<dynamic> raw;
      if (decoded is Map<String, dynamic>) {
        final portals = decoded['portals'];
        if (portals is! List) {
          return (added: 0, skipped: 0, failed: 0,
              error: 'JSON has no "portals" array.');
        }
        raw = portals;
      } else if (decoded is List) {
        raw = decoded;
      } else {
        return (added: 0, skipped: 0, failed: 0, error: 'Unsupported JSON shape.');
      }

      candidates = [];
      for (final e in raw) {
        if (e is! Map) continue;
        final url = normalizePortalUrl(e['url']?.toString() ?? '');
        final user = e['username']?.toString() ?? '';
        final pass = e['password']?.toString() ?? '';
        if (url.isEmpty || user.isEmpty || pass.isEmpty) continue;
        candidates.add(IptvPortal(
          url: url,
          username: user,
          password: pass,
          source: 'Manual',
        ));
      }
    } catch (e) {
      return (added: 0, skipped: 0, failed: 0, error: 'Invalid JSON: $e');
    }

    if (candidates.isEmpty) {
      return (added: 0, skipped: 0, failed: 0, error: 'No portal entries found.');
    }

    state = state.copyWith(isScraping: true, statusText: 'Importing 0/${candidates.length}...');

    var added = 0;
    var skipped = 0;
    var failed = 0;
    var done = 0;
    final newAlive = <VerifiedPortal>[];
    final seenInBatch = <String>{};
    var cursor = 0;

    // Eight-wide: these are independent hosts, and the browser tool used the
    // same width without tripping rate limits.
    const workers = 8;
    Future<void> worker() async {
      while (true) {
        if (cursor >= candidates.length) return;
        final portal = candidates[cursor++];
        done++;
        if (_verifiedKeys.contains(portal.credKey) ||
            !seenInBatch.add(portal.credKey)) {
          skipped++;
        } else {
          final verified = await _client.verify(portal);
          if (verified == null) {
            failed++;
          } else {
            _verifiedKeys.add(verified.credKey);
            newAlive.add(verified);
            added++;
          }
        }
        if (done % 5 == 0) {
          state = state.copyWith(statusText: 'Importing $done/${candidates.length}...');
        }
      }
    }

    await Future.wait(List.generate(
        candidates.length < workers ? candidates.length : workers,
        (_) => worker()));

    if (newAlive.isNotEmpty) {
      final merged =
          _favouritesFirst([...newAlive, ...state.verified], state.favouritePortalKeys);
      state = state.copyWith(verified: merged);
      await _store.savePortals(merged);
    }

    state = state.copyWith(
      isScraping: false,
      statusText: 'Imported $added, skipped $skipped, failed $failed',
    );
    return (added: added, skipped: skipped, failed: failed, error: null);
  }

  // ── portal browser ────────────────────────────────────────────────────────

  Future<void> openSection(VerifiedPortal portal, IptvSection section) async {
    state = state.copyWith(
      view: IptvView.browser,
      activePortal: portal,
      activeSection: section,
      isLoading: true,
      error: null,
      clearError: true,
      categories: const [],
      streams: const [],
      selectedCategoryId: null,
      search: '',
      aliveStreamIds: const {},
    );

    try {
      final cats = await _client.categories(portal.portal, section);
      final streams = await _client.streams(portal.portal, section);
      state = state.copyWith(
        categories: [const IptvCategory(id: '', name: 'All'), ...cats],
        streams: streams,
        // Default to "All", not the first real category. Upstream picks
        // `cats.first`, which lands the user on an empty screen whenever the
        // portal happens to list a category first that has nothing in it, and
        // the empty state then looks like a broken fetch rather than a filter.
        selectedCategoryId: '',
        isLoading: false,
      );

      if (section == IptvSection.live) {
        final snap = _store.loadAliveSnapshot(portal.key);
        final ids = snap?['aliveIds'];
        if (ids is List) {
          state = state.copyWith(
              aliveStreamIds: ids.map((e) => e.toString()).toSet());
        }
      }
    } catch (e) {
      state = state.copyWith(error: '$e', isLoading: false);
    }
  }

  void selectCategory(String? id) =>
      state = state.copyWith(selectedCategoryId: id);

  void setSearch(String query) => state = state.copyWith(search: query);

  List<IptvStream> get visibleStreams {
    var out = state.streams;
    final category = state.selectedCategoryId;
    if (category != null && category.isNotEmpty) {
      out = out.where((s) => s.categoryId == category).toList();
    }
    final query = state.search.trim().toLowerCase();
    if (query.isNotEmpty) {
      out = out.where((s) => s.name.toLowerCase().contains(query)).toList();
    }
    return out;
  }

  Future<void> openSeries(IptvStream series) async {
    final portal = state.activePortal;
    if (portal == null) return;
    state = state.copyWith(
      view: IptvView.episodeList,
      activeSeries: IptvSeriesState(series),
      isLoading: true,
      episodes: const [],
    );
    final episodes =
        await _client.seriesEpisodes(portal.portal, series.streamId);
    state = state.copyWith(episodes: episodes, isLoading: false);
  }

  Future<List<EpgEntry>> epgFor(IptvStream stream) {
    final portal = state.activePortal;
    if (portal == null || stream.kind != 'live' || stream.streamId.isEmpty) {
      return Future.value(const []);
    }
    return _epgCache.putIfAbsent(
      '${portal.key}|${stream.streamId}',
      () => _client.shortEpg(portal.portal, stream.streamId, limit: 2),
    );
  }

  // ── live stream health ────────────────────────────────────────────────────

  Future<void> checkAlive({bool force = false}) async {
    final portal = state.activePortal;
    final section = state.activeSection;
    if (portal == null || section != IptvSection.live) return;
    if (state.isCheckingAlive) return;

    final entries = <String, String>{};
    for (final s in state.streams) {
      final url = IptvClient.streamUrl(portal.portal, s);
      if (url != null) entries[s.streamId] = url;
    }
    if (entries.isEmpty) return;

    final alive = <String>{};
    state = state.copyWith(
      isCheckingAlive: true,
      aliveChecked: 0,
      aliveTotal: entries.length,
    );

    await _checker.checkAll(
      urls: entries.values.toList(),
      onResult: (index, url, isAlive) {
        if (!isAlive) return;
        for (final entry in entries.entries) {
          if (entry.value == url) alive.add(entry.key);
        }
      },
      onProgress: (p) => state = state.copyWith(
        aliveChecked: p.checked,
        aliveTotal: p.total,
      ),
      onDone: () async {
        state = state.copyWith(
          aliveStreamIds: alive,
          isCheckingAlive: false,
        );
        await _store.saveAliveSnapshot(portal.key, {
          'checkedAt': DateTime.now().millisecondsSinceEpoch,
          'aliveIds': alive.toList(),
        });
      },
    );
  }

  // ── named-channel scanner ─────────────────────────────────────────────────

  Future<void> openChannel(HardcodedChannel channel) async {
    // Abort any scan in progress and start a new token.
    _channelCancel = true;
    final token = ++_channelScanToken;
    _channelCancel = false;

    state = state.copyWith(
      view: IptvView.channelResults,
      activeChannel: channel,
      channelResults: const [],
      channelStatus: '',
      channelIsRunning: false,
      favouriteHitUrls: _store.loadChannelFavourites(channel.id),
    );

    // Show cached results first, so a repeat visit is instant.
    final stored = _store.loadChannelResults(channel.id);
    final valid = stored
        .where((h) => hardcodedChannelMatches(
            channel, h['streamName']?.toString() ?? ''))
        .toList();
    if (valid.length != stored.length) {
      // Self-heal: a channel renamed out of the catalogue stops matching, and
      // the stale hit is dropped rather than offered again.
      await _store.saveChannelResults(channel.id, valid);
    }
    state = state.copyWith(channelResults: _hitsFromStored(valid));

    if (valid.isEmpty) {
      await runChannelScan(channel);
    } else if (_channelScanToken == token) {
      state = state.copyWith(
          channelStatus: '${valid.length} cached stream(s). Scan for more?');
    }
  }

  List<ChannelHit> _hitsFromStored(List<Map<String, dynamic>> stored) {
    final favourites = state.favouriteHitUrls;
    final hits = stored.map((h) {
      final portal = IptvPortal(
        url: h['portalUrl']?.toString() ?? '',
        username: h['portalUser']?.toString() ?? '',
        password: h['portalPass']?.toString() ?? '',
        source: 'Saved',
      );
      return ChannelHit(
        portal: VerifiedPortal(
          portal: portal,
          name: h['portalName']?.toString() ?? '',
          expiry: '',
          maxConnections: '1',
          activeConnections: '0',
        ),
        stream: IptvStream(
          streamId: h['streamId']?.toString() ?? '',
          name: h['streamName']?.toString() ?? '',
          icon: h['streamIcon']?.toString() ?? '',
          categoryId: h['streamCategoryId']?.toString() ?? '',
          containerExt: h['streamContainerExt']?.toString() ?? 'ts',
          kind: h['streamKind']?.toString() ?? 'live',
        ),
        streamUrl: h['streamUrl']?.toString() ?? '',
      );
    }).toList();
    return _favouriteHitsFirst(hits, favourites);
  }

  List<ChannelHit> _favouriteHitsFirst(
      List<ChannelHit> hits, Set<String> favourites) {
    if (favourites.isEmpty) return hits;
    final favs = <ChannelHit>[];
    final rest = <ChannelHit>[];
    for (final h in hits) {
      (favourites.contains(h.streamUrl) ? favs : rest).add(h);
    }
    return [...favs, ...rest];
  }

  /// Scan verified portals for [channel] and keep only the streams that serve
  /// video.
  Future<void> runChannelScan(HardcodedChannel channel) async {
    _channelCancel = false;
    final token = ++_channelScanToken;
    state = state.copyWith(channelIsRunning: true, channelStatus: 'Scanning...');

    bool stale() =>
        _channelCancel || _channelScanToken != token || state.activeChannel?.id != channel.id;

    // Eight portals per pass: enough breadth to find a match, few enough that
    // the full-catalogue fetch stays responsive.
    final pool = state.verified.take(8).toList();
    if (pool.isEmpty) {
      if (!stale()) {
        state = state.copyWith(
          channelIsRunning: false,
          channelStatus: 'No verified portals. Harvest some first.',
        );
      }
      return;
    }

    state = state.copyWith(
        channelStatus: 'Searching ${pool.length} portal(s) for ${channel.name}...');

    final candidates = <ChannelHit>[];
    for (final vp in pool) {
      if (stale()) return;
      try {
        final streams =
            await _client.streams(vp.portal, IptvSection.live);
        if (stale()) return;
        for (final s in streams) {
          if (!hardcodedChannelMatches(channel, s.name)) continue;
          final url = IptvClient.streamUrl(vp.portal, s);
          if (url == null) continue;
          candidates.add(ChannelHit(portal: vp, stream: s, streamUrl: url));
        }
      } catch (_) {
        // A portal that errors is skipped; the scan is best-effort by design.
      }
    }

    if (stale()) return;

    if (candidates.isEmpty) {
      state = state.copyWith(
        channelIsRunning: false,
        channelStatus: 'No portal is carrying ${channel.name} right now.',
      );
      return;
    }

    state = state.copyWith(
      channelStatus:
          '${candidates.length} candidate(s), checking which actually play...');

    // Probe the candidates: a catalogue entry is not proof of a live stream.
    final verifiedHits = <ChannelHit>[];
    await _checker.checkAll(
      urls: candidates.map((c) => c.streamUrl).toList(),
      onResult: (index, url, isAlive) {
        if (!isAlive || stale()) return;
        final hit = candidates.firstWhere((c) => c.streamUrl == url);
        verifiedHits.add(hit);
        state = state.copyWith(
          channelResults:
              _favouriteHitsFirst([...state.channelResults, hit], state.favouriteHitUrls),
        );
      },
      onProgress: (p) {
        if (stale()) return;
        state = state.copyWith(
          channelStatus: 'Checked ${p.checked}/${p.total}, '
              '${verifiedHits.length} playing',
        );
      },
      onDone: () async {
        if (stale()) return;
        await _saveChannelHits(channel.id, state.channelResults);
        state = state.copyWith(
          channelIsRunning: false,
          channelStatus: verifiedHits.isEmpty
              ? 'None of the candidates are actually playing.'
              : '${verifiedHits.length} live stream(s) ready.',
        );
      },
    );
  }

  void stopChannelScan() {
    _channelCancel = true;
    _channelScanToken++;
    state = state.copyWith(channelIsRunning: false, channelStatus: 'Stopped.');
  }

  Future<void> _saveChannelHits(
      String channelId, List<ChannelHit> hits) =>
      _store.saveChannelResults(channelId, hits
          .map((h) => {
                'portalUrl': h.portal.portal.url,
                'portalUser': h.portal.portal.username,
                'portalPass': h.portal.portal.password,
                'portalName': h.portal.name,
                'streamId': h.stream.streamId,
                'streamName': h.stream.name,
                'streamIcon': h.stream.icon,
                'streamCategoryId': h.stream.categoryId,
                'streamContainerExt': h.stream.containerExt,
                'streamKind': h.stream.kind,
                'streamUrl': h.streamUrl,
              })
          .toList());

  Future<void> toggleFavouriteHit(ChannelHit hit) async {
    final channel = state.activeChannel;
    if (channel == null) return;
    final favourites = Set<String>.from(state.favouriteHitUrls);
    if (!favourites.remove(hit.streamUrl)) favourites.add(hit.streamUrl);
    state = state.copyWith(
      favouriteHitUrls: favourites,
      channelResults: _favouriteHitsFirst(state.channelResults, favourites),
    );
    await _store.saveChannelFavourites(channel.id, favourites);
  }

  Future<void> removeChannelHits(Set<String> streamUrls) async {
    final channel = state.activeChannel;
    if (channel == null) return;
    final kept =
        state.channelResults.where((h) => !streamUrls.contains(h.streamUrl)).toList();
    state = state.copyWith(channelResults: kept);
    await _saveChannelHits(channel.id, kept);
  }

  // ── M3U playlists ─────────────────────────────────────────────────────────

  Future<void> addPlaylistFromUrl(String name, String url) async {
    state = state.copyWith(isLoading: true);
    try {
      final body = await _fetchPlaylist(url);
      if (body == null) {
        state = state.copyWith(error: 'Could not fetch that playlist.');
        return;
      }
      final channels = M3uParser.parse(body);
      if (channels.isEmpty) {
        state = state.copyWith(error: 'That playlist had no channels in it.');
        return;
      }
      await _appendPlaylist(
        M3uPlaylist(
          id: IptvStore.newPlaylistId(),
          name: name.trim().isEmpty ? 'Playlist' : name.trim(),
          sourceUrl: url,
          addedAt: DateTime.now().millisecondsSinceEpoch,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
          channels: channels,
        ),
      );
    } finally {
      state = state.copyWith(isLoading: false);
    }
  }

  Future<void> addPlaylistFromContent(String name, String content) async {
    final channels = M3uParser.parse(content);
    if (channels.isEmpty) {
      state = state.copyWith(error: 'That playlist had no channels in it.');
      return;
    }
    await _appendPlaylist(M3uPlaylist(
      id: IptvStore.newPlaylistId(),
      name: name.trim().isEmpty ? 'Pasted playlist' : name.trim(),
      sourceUrl: null,
      addedAt: DateTime.now().millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      channels: channels,
    ));
  }

  Future<void> _appendPlaylist(M3uPlaylist playlist) async {
    final next = [...state.playlists, playlist];
    state = state.copyWith(playlists: next, error: null);
    await _store.savePlaylists(next);
  }

  Future<String?> _fetchPlaylist(String url) async {
    try {
      // VLC's UA: playlist hosts gate on it far more often than not.
      final res = await _client.fetchText(url);
      return res;
    } catch (_) {
      return null;
    }
  }

  Future<bool> editPlaylist({
    required String id,
    required String name,
    String? newUrl,
  }) async {
    final idx = state.playlists.indexWhere((p) => p.id == id);
    if (idx < 0) return false;
    final current = state.playlists[idx];
    final cleanName = name.trim().isEmpty ? current.name : name.trim();
    final cleanUrl = newUrl?.trim();

    // If URL changed and is non-empty, re-fetch channels
    if (cleanUrl != null && cleanUrl.isNotEmpty && cleanUrl != current.sourceUrl) {
      state = state.copyWith(isLoading: true, error: null);
      try {
        final content = await _fetchPlaylist(cleanUrl);
        if (content == null) {
          state = state.copyWith(error: 'Could not reach that playlist URL.');
          return false;
        }
        final channels = M3uParser.parse(content);
        if (channels.isEmpty) {
          state = state.copyWith(error: 'That playlist had no channels in it.');
          return false;
        }
        final updated = current.copyWith(
          name: cleanName,
          sourceUrl: cleanUrl,
          channels: channels,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
        final list = List<M3uPlaylist>.from(state.playlists);
        list[idx] = updated;
        state = state.copyWith(playlists: list);
        await _store.savePlaylists(list);
        return true;
      } finally {
        state = state.copyWith(isLoading: false);
      }
    } else {
      // Just name update
      final updated = current.copyWith(
        name: cleanName,
        sourceUrl: cleanUrl?.isEmpty == true ? null : (cleanUrl ?? current.sourceUrl),
      );
      final list = List<M3uPlaylist>.from(state.playlists);
      list[idx] = updated;
      state = state.copyWith(playlists: list);
      await _store.savePlaylists(list);
      return true;
    }
  }

  Future<bool> refreshPlaylist(String id) async {
    final idx = state.playlists.indexWhere((p) => p.id == id);
    if (idx < 0) return false;
    final current = state.playlists[idx];
    if (current.sourceUrl == null || current.sourceUrl!.isEmpty) {
      state = state.copyWith(error: 'Pasted playlist cannot be refreshed.');
      return false;
    }
    state = state.copyWith(isLoading: true, error: null);
    try {
      final content = await _fetchPlaylist(current.sourceUrl!);
      if (content == null) {
        state = state.copyWith(error: 'Could not refresh playlist from source.');
        return false;
      }
      final channels = M3uParser.parse(content);
      if (channels.isEmpty) {
        state = state.copyWith(error: 'Playlist returned 0 channels.');
        return false;
      }
      final updated = current.copyWith(
        channels: channels,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      );
      final list = List<M3uPlaylist>.from(state.playlists);
      list[idx] = updated;
      state = state.copyWith(playlists: list);
      await _store.savePlaylists(list);
      return true;
    } finally {
      state = state.copyWith(isLoading: false);
    }
  }

  Future<void> deletePlaylist(String id) async {
    final next = state.playlists.where((p) => p.id != id).toList();
    state = state.copyWith(playlists: next);
    await _store.savePlaylists(next);
  }
}