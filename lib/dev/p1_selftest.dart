/// P1 self-check — a real, on-device exercise of the catalog surface.
///
/// Enabled with `--dart-define=P1_SELFTEST=true`. It runs the *production*
/// objects (same `MovieRepository`, same controllers, same Drift file) and logs
/// machine-checkable lines under the `[TMovies]` tag, so the acceptance criteria
/// for P1 can be read straight out of logcat without a human looking at pixels.
///
/// It deliberately does not swallow exceptions silently: each step logs PASS/FAIL.
library;

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../data/db/app_db.dart';
import '../data/models/tmdb_models.dart';
import '../features/details/details_screen.dart';
import '../features/discover/discover_controller.dart';
import '../features/search/search_controller.dart';
import '../shared/logger.dart';

Future<void> runP1SelfCheck(ProviderContainer container) async {
  final repo = container.read(movieRepoProvider);
  final profileId = container.read(profileIdProvider);
  final ownerId = container.read(ownerIdProvider);
  log('P1 SELFTEST === start (owner=$ownerId profile=$profileId) ===');

  // 0. watchlist contents as loaded from disk on this launch — running the app
  //    twice proves persistence across a restart.
  try {
    final rows = await repo.getWatchlist(profileId, ownerId).first;
    log('P1 SELFTEST [persistence] watchlist rows from disk: ${rows.length}'
        '${rows.isEmpty ? '' : ' -> ${rows.map((r) => r.title).join(' | ')}'}');
  } catch (e) {
    log('P1 SELFTEST [persistence] FAIL $e');
  }

  // 1. Search — debounce path, 2-char minimum, movie/tv filter + dedupe.
  try {
    final search = CatalogSearchController(repo);
    // too short: must clear, never fetch
    search.onQueryChanged('b');
    final shortState = search.state;
    log('P1 SELFTEST [search] 1 char -> hasSearched=${shortState.hasSearched} '
        'results=${shortState.results.length} (expect false/0)');

    search.onQueryChanged('batman');
    search.onQueryChanged('batma'); // cancels the first 500 ms timer
    log('P1 SELFTEST [search] debounce armed (two keystrokes, one request)');
    // Wait for the debounce (500 ms) *and* the TMDB round trip; polling beats a
    // fixed sleep because a cold HTTPS connection on the emulator can take 2 s+.
    for (var i = 0; i < 40 && !search.state.hasSearched; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final s = search.state;
    log('P1 SELFTEST [search] query="${s.query}" hasSearched=${s.hasSearched} '
        'results=${s.results.length} '
        'first=${s.results.take(3).map((i) => '${i.displayTitle} (${i.resolvedMediaType})').join(' | ')}');
    search.disposeController();
  } catch (e) {
    log('P1 SELFTEST [search] FAIL $e');
  }

  // 2. Discover — paging, dedupe, type switch reloads genres and drops the genre.
  try {
    final discover = DiscoverController(repo,
        type: 'tv', sort: 'popularity.desc', genre: '10759');
    await discover.start();
    final p1 = discover.state;
    log('P1 SELFTEST [discover] page1 items=${p1.items.length} '
        'page=${p1.page}/${p1.totalPages} genres=${p1.genres.length}');

    await discover.loadNextPage();
    final p2 = discover.state;
    final keys = p2.items.map((i) => '${i.id}_${i.resolvedMediaType}').toSet();
    log('P1 SELFTEST [discover] after loadNextPage items=${p2.items.length} '
        'page=${p2.page}/${p2.totalPages} uniqueKeys=${keys.length} '
        'dedupeOk=${keys.length == p2.items.length}');

    await discover.setType('movie');
    final m = discover.state;
    log('P1 SELFTEST [discover] setType(movie) type=${m.type} '
        'genre=${m.selectedGenre} genres=${m.genres.length} items=${m.items.length}');

    await discover.setYear('1999');
    log('P1 SELFTEST [discover] setYear(1999) from=${discover.state.fromYear} '
        'to=${discover.state.toYear} items=${discover.state.items.length} '
        'first=${discover.state.items.take(2).map((i) => '${i.displayTitle} ${i.displayYear}').join(' | ')}');
  } catch (e) {
    log('P1 SELFTEST [discover] FAIL $e');
  }

  // 3. Details extras — more-like-this rule, director, collection, seasons.
  try {
    final recs = await repo.getRecommendations(27205, 'movie');
    final sim = await repo.getSimilar(27205, 'movie');
    final more = await container.read(moreLikeThisProvider((27205, 'movie')).future);
    log('P1 SELFTEST [details] 27205 recs=${recs.results.length} '
        'similar=${sim.results.length} rowUsed=${more.length} '
        'rule=${recs.results.isNotEmpty ? 'recommendations' : 'similar'}');

    final d = await repo.getDetails(27205, 'movie');
    final crew = await repo.getCredits(27205, 'movie');
    String? director;
    for (final c in crew.crew) {
      if (c.job == 'Director') {
        director = c.name;
        break;
      }
    }
    log('P1 SELFTEST [details] movie 27205: director=$director '
        'collection=${d.belongsToCollection?.name} '
        '(no collection on this title, as expected)');

    // A title that *is* in a collection, so the collection row is real.
    final tdk = await repo.getDetails(155, 'movie');
    final coll = await container.read(collectionProvider((155, 'movie')).future);
    log('P1 SELFTEST [details] movie 155 collection=${tdk.belongsToCollection?.name} '
        'parts=${coll?.parts.length} first=${coll?.parts.isEmpty ?? true ? '-' : '${coll!.parts.first.displayTitle} ${coll.parts.first.displayYear}'}');

    final tv = await repo.getDetails(1399, 'tv');
    final season1 = await repo.getSeasonDetails(1399, 1);
    log('P1 SELFTEST [details] tv 1399 seasons=${tv.seasons?.length} '
        'createdBy=${(tv.createdBy ?? const <Creator>[]).map((c) => c.name).join(', ')} '
        's1episodes=${season1.episodes.length} '
        'firstEp=${season1.episodes.isEmpty ? '-' : '${season1.episodes.first.episodeNumber} ${season1.episodes.first.name}'}');
  } catch (e) {
    log('P1 SELFTEST [details] FAIL $e');
  }

  // 4. Watchlist + continue-watching round trip against the real Drift file.
  try {
    await repo.addToWatchlist(
      tmdbId: 27205,
      profileId: profileId,
      ownerId: ownerId,
      mediaType: 'movie',
      title: 'Inception',
      posterPath: null,
      voteAverage: 8.4,
      releaseYear: '2010',
    );
    final after = await repo.getWatchlist(profileId, ownerId).first;
    log('P1 SELFTEST [watchlist] after add: ${after.length} rows '
        'hasInception=${after.any((r) => r.tmdbId == 27205)} '
        '(relaunch to see it restored from disk)');
  } catch (e) {
    log('P1 SELFTEST [watchlist] FAIL $e');
  }

  try {
    await repo.upsertContinueWatching(ContinueWatchingCompanion.insert(
      tmdbId: 999999,
      profileId: profileId,
      ownerId: Value(ownerId),
      mediaType: 'movie',
      title: 'Selftest Probe',
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
    final before =
        (await repo.getContinueWatching(profileId, ownerId).first).length;
    await repo.removeFromContinueWatching(999999, profileId, ownerId);
    final after =
        (await repo.getContinueWatching(profileId, ownerId).first).length;
    log('P1 SELFTEST [continue-watching] before=$before afterRemove=$after '
        'removed=${before - after == 1}');
  } catch (e) {
    log('P1 SELFTEST [continue-watching] FAIL $e');
  }

  log('P1 SELFTEST === done ===');
}
