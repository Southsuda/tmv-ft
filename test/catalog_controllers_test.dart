import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/data/repo/catalog_source.dart';
import 'package:tmovies_flutter/features/discover/discover_controller.dart';
import 'package:tmovies_flutter/features/search/search_controller.dart';

TmdbItem item(int id, String type, String title) =>
    TmdbItem(id: id, title: type == 'movie' ? title : null, name: type == 'tv' ? title : null, mediaType: type);

TmdbListResponse list(List<TmdbItem> items, {int page = 1, int totalPages = 5}) =>
    TmdbListResponse(page: page, results: items, totalPages: totalPages, totalResults: 100);

/// Standing in for TMDB: counts calls so the debounce can be asserted.
class FakeCatalog implements CatalogSource {
  FakeCatalog({this.totalPages = 5});

  final int totalPages;
  int trendingCalls = 0;
  int searchCalls = 0;
  final List<String> searchedQueries = [];
  final List<String> discoverCalls = [];
  final List<String> genreCalls = [];

  Duration searchDelay = Duration.zero;

  @override
  Future<TmdbListResponse> getTrending() async {
    trendingCalls++;
    return list([
      item(1, 'movie', 'Trending A'),
      item(2, 'person', 'An Actor'), // must be filtered out
      item(3, 'tv', 'Trending Show'),
    ]);
  }

  @override
  Future<TmdbListResponse> searchMulti(String query) async {
    searchCalls++;
    searchedQueries.add(query);
    if (searchDelay > Duration.zero) await Future<void>.delayed(searchDelay);
    return list([
      item(10, 'movie', '$query movie'),
      item(11, 'person', '$query person'),
      item(12, 'tv', '$query show'),
      item(10, 'movie', '$query movie dup'),
    ]);
  }

  @override
  Future<TmdbListResponse> getDiscoverMovies(
          {String? genres,
          String? sortBy,
          String? fromYear,
          String? toYear,
          int page = 1}) async {
    discoverCalls.add('movie|$genres|$sortBy|$fromYear|$toYear|$page');
    return list([
      item(page * 100, 'movie', 'Movie p$page a'),
      item(page * 100 + 1, 'movie', 'Movie p$page b'),
    ], page: page, totalPages: totalPages);
  }

  @override
  Future<TmdbListResponse> getDiscoverTv(
          {String? genres,
          String? sortBy,
          String? fromYear,
          String? toYear,
          int page = 1}) async {
    discoverCalls.add('tv|$genres|$sortBy|$fromYear|$toYear|$page');
    // Deliberately repeats the first item so cross-page dedupe is exercised.
    return list([
      item(1, 'tv', 'Overlap'),
      item(page * 200, 'tv', 'Show p$page'),
    ], page: page, totalPages: totalPages);
  }

  @override
  Future<List<Genre>> getGenres(String type) async {
    genreCalls.add(type);
    return [
      Genre(id: 10759, name: 'Action & Adventure'),
      Genre(id: 18, name: 'Drama'),
    ];
  }
}

void main() {
  group('CatalogSearchController', () {
    test('under 2 characters never calls the API and clears results', () async {
      final fake = FakeCatalog();
      final c = CatalogSearchController(fake);
      c.onQueryChanged('b');
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(fake.searchCalls, 0);
      expect(c.state.results, isEmpty);
      expect(c.state.hasSearched, isFalse);
      c.disposeController();
    });

    test('debounces 500 ms: rapid keystrokes fire one request for the last query',
        () async {
      final fake = FakeCatalog();
      final c = CatalogSearchController(fake);
      c.onQueryChanged('bat');
      c.onQueryChanged('batm');
      c.onQueryChanged('batman');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(fake.searchCalls, 0, reason: 'still inside the debounce window');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(fake.searchCalls, 1);
      expect(fake.searchedQueries.single, 'batman');
      c.disposeController();
    });

    test('filters people out and dedupes results', () async {
      final fake = FakeCatalog();
      final c = CatalogSearchController(fake);
      await c.submitNow('batman');
      expect(c.state.hasSearched, isTrue);
      expect(c.state.results.map((e) => e.id), [10, 12]);
      c.disposeController();
    });

    test('recommendations come from trending, filtered, loaded once', () async {
      final fake = FakeCatalog();
      final c = CatalogSearchController(fake);
      await c.loadRecommendations();
      await c.loadRecommendations();
      expect(fake.trendingCalls, 1);
      expect(c.state.recommendations.map((e) => e.id), [1, 3]);
      // Empty query shows recommendations; a query switches to results.
      expect(c.state.visible.map((e) => e.id), [1, 3]);
      await c.submitNow('batman');
      expect(c.state.visible.map((e) => e.id), [10, 12]);
      c.disposeController();
    });

    test('a stale in-flight response cannot overwrite a newer query', () async {
      final fake = FakeCatalog()..searchDelay = const Duration(milliseconds: 400);
      final c = CatalogSearchController(fake);
      final slow = c.submitNow('batman');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      fake.searchDelay = Duration.zero;
      await c.submitNow('superman');
      await slow;
      expect(c.state.query, 'superman');
      expect(c.state.results.first.title, 'superman movie');
      c.disposeController();
    });
  });

  group('DiscoverController', () {
    test('start loads genres then page 1', () async {
      final fake = FakeCatalog();
      final c = DiscoverController(fake, type: 'movie');
      await c.start();
      expect(fake.genreCalls, ['movie']);
      expect(c.state.genres.length, 2);
      expect(c.state.items.length, 2);
      expect(c.state.page, 1);
      expect(c.state.totalPages, 5);
      expect(fake.discoverCalls.single, 'movie|null|popularity.desc|null|null|1');
    });

    test('loadNextPage appends page 2, dedupes, and tracks totals', () async {
      final fake = FakeCatalog();
      final c = DiscoverController(fake, type: 'tv');
      await c.start();
      expect(c.state.items.length, 2);
      await c.loadNextPage();
      expect(c.state.page, 2);
      // page 2 repeats "Overlap" from page 1 -> only the new item is added.
      expect(c.state.items.map((e) => e.id), [1, 200, 400]);
      expect(c.state.items.map((e) => '${e.id}_${e.resolvedMediaType}').toSet().length,
          c.state.items.length);
      expect(c.state.isFetchingNextPage, isFalse);
    });

    test('never pages past the end', () async {
      final fake = FakeCatalog(totalPages: 2);
      final c = DiscoverController(fake, type: 'movie');
      await c.start();
      await c.loadNextPage();
      expect(c.state.page, 2);
      final calls = fake.discoverCalls.length;
      await c.loadNextPage();
      expect(fake.discoverCalls.length, calls, reason: 'page 2 is the last page');
    });

    test('changing type drops the genre and reloads the genre list', () async {
      final fake = FakeCatalog();
      final c = DiscoverController(fake, type: 'movie', genre: '10759');
      await c.start();
      await c.setType('tv');
      expect(c.state.type, 'tv');
      expect(c.state.selectedGenre, isNull);
      expect(fake.genreCalls, ['movie', 'tv']);
      expect(fake.discoverCalls.last, 'tv|null|popularity.desc|null|null|1');
    });

    test('setYear sends YYYY-01-01 / YYYY-12-31 and resets to page 1', () async {
      final fake = FakeCatalog();
      final c = DiscoverController(fake, type: 'movie');
      await c.start();
      await c.loadNextPage();
      expect(c.state.page, 2);
      await c.setYear('1999');
      expect(c.state.page, 1);
      expect(fake.discoverCalls.last, 'movie|null|popularity.desc|1999-01-01|1999-12-31|1');
      await c.setYear(null);
      expect(fake.discoverCalls.last, 'movie|null|popularity.desc|null|null|1');
    });

    test('setSortBy is a no-op when unchanged', () async {
      final fake = FakeCatalog();
      final c = DiscoverController(fake, type: 'movie', sort: 'popularity.desc');
      await c.start();
      final calls = fake.discoverCalls.length;
      await c.setSortBy('popularity.desc');
      expect(fake.discoverCalls.length, calls);
      await c.setSortBy('vote_average.desc');
      expect(fake.discoverCalls.length, calls + 1);
      expect(c.state.sortBy, 'vote_average.desc');
    });
  });
}
